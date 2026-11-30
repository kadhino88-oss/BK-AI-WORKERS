#!/usr/bin/env python3
"""Independent portfolio worker. Local operator config, existing authenticated API."""
import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import threading
import time
import urllib.error
import urllib.request

ROLES = {
    "alex": "Prospection conforme, qualification des pistes et propositions commerciales.",
    "lucas": "Audit technique defensif, tests, anomalies et propositions de corrections reversibles.",
    "maya": "Analyse marketing, SEO, contenus, campagnes organiques et conversion.",
    "noah": "Suivi administratif, demandes, brouillons de devis et rendez-vous.",
    "dario": "Analyse financiere, couts, marges et financements; jamais paiement, trading ou engagement.",
    "yanis": "Priorites, avancement verifiable, dependances, risques et recette.",
}
ID = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
API = "http://app:8787/api/public/v1/missions"
MAX_BODY = 1024 * 1024
STOP = threading.Event()


def utc():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def config_read(root):
    """Fail closed. No live requests without explicit approval and isolated keys."""
    data = json.loads((root / "config.json").read_text(encoding="utf-8"))
    if not isinstance(data, dict) or data.get("mode") not in ("observe", "live"):
        raise ValueError("invalid_mode")
    if type(data.get("interval_seconds")) is not int or not 3600 <= data["interval_seconds"] <= 86400:
        raise ValueError("invalid_interval")
    if type(data.get("max_per_agent_day")) is not int or not 1 <= data["max_per_agent_day"] <= 6:
        raise ValueError("invalid_daily_cap")
    paused = data.get("paused_agents", [])
    if not isinstance(paused, list) or any(x not in ROLES for x in paused):
        raise ValueError("invalid_paused_agents")
    projects = data.get("projects")
    if not isinstance(projects, list) or len(projects) > 100:
        raise ValueError("invalid_projects")
    ids, keys = set(), set()
    live = data["mode"] == "live"
    if live and data.get("budget_and_permissions_verified") is not True:
        raise ValueError("live_not_approved")
    enabled = []
    for p in projects:
        if not isinstance(p, dict) or not isinstance(p.get("id"), str) or not ID.fullmatch(p["id"]) or p["id"] in ids:
            raise ValueError("invalid_project_id")
        ids.add(p["id"])
        if not isinstance(p.get("name"), str) or not 1 <= len(p["name"]) <= 150 or type(p.get("enabled")) is not bool:
            raise ValueError("invalid_project")
        if not p["enabled"]:
            continue
        if live:
            if p.get("isolated_account_verified") is not True:
                raise ValueError("project_account_not_verified")
            key = key_read(root, p["id"])
            digest = hashlib.sha256(key.encode()).hexdigest()
            if digest in keys:
                raise ValueError("reused_project_key")
            keys.add(digest)
        enabled.append(p)
    return data, enabled


def key_read(root, project_id):
    if not ID.fullmatch(project_id):
        raise ValueError("invalid_project_id")
    value = (root / "keys" / (project_id + ".key")).read_text(encoding="utf-8").strip()
    if not 16 <= len(value) <= 512 or any(ord(c) < 33 or ord(c) > 126 for c in value):
        raise ValueError("invalid_key")
    return value


def db_open(path):
    db = sqlite3.connect(path, timeout=10)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=FULL")
    db.execute("""CREATE TABLE IF NOT EXISTS missions (
        id INTEGER PRIMARY KEY, project TEXT NOT NULL, created REAL NOT NULL,
        status TEXT NOT NULL, task_id TEXT, report TEXT)""")
    # A request may have reached the API before a crash. Never resubmit it.
    db.execute("UPDATE missions SET status='unknown_after_restart' WHERE status='dispatching'")
    db.commit()
    return db


def next_project(db, projects, now, interval, cap):
    if db.execute("SELECT COUNT(*) FROM missions WHERE created>?", (now - 86400,)).fetchone()[0] >= cap:
        return None
    last = db.execute("SELECT MAX(created) FROM missions").fetchone()[0]
    if last is not None and now - last < interval:
        return None
    latest = dict(db.execute("SELECT project, MAX(created) FROM missions GROUP BY project"))
    return min(projects, key=lambda p: (latest.get(p["id"], -1), p["id"]), default=None)


def claim(db, project, now):
    with db:
        return db.execute("INSERT INTO missions(project,created,status) VALUES(?,?,'dispatching')",
                          (project, now)).lastrowid


def finish(db, mission, status, task_id=None, report=None):
    with db:
        db.execute("UPDATE missions SET status=?, task_id=?, report=? WHERE id=?",
                   (status, task_id, report, mission))


def objective(role, project):
    return (
        f"Mission recurrente BK, projet unique {project['name']} (id {project['id']}). "
        f"Role: {ROLES[role]} Examine uniquement les sources et connecteurs autorises pour ce projet. "
        "En cas de source manquante, signale le blocage. Aucun transfert interprojet. "
        "Cette mission est une analyse et preparation en lecture seule: aucun envoi, publication, achat, "
        "signature, action de connecteur en ecriture, modification de production ou operation financiere. "
        "Fournis resultats verifies, sources, actions proposees, priorites et blocages; ne fabrique rien."
    )


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def submit(role, project, key):
    request = urllib.request.Request(
        API, data=json.dumps({"worker": role, "request": objective(role, project)}).encode(),
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"}, method="POST")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    try:
        with opener.open(request, timeout=660) as response:
            raw = response.read(MAX_BODY + 1)
        if len(raw) > MAX_BODY:
            return "unknown_oversize_response", None, None
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return "unknown_invalid_response", None, None
        task = payload.get("taskId")
        task = task[:128] if isinstance(task, str) else None
        report = payload.get("answer")
        report = report[:50000] if isinstance(report, str) else None
        status = str(payload.get("status") or "UNKNOWN")[:80]
        # Record server outcome, not a fabricated success. Cost-capped results are partial.
        if payload.get("costCapped"):
            status = "partial_cost_cap"
        elif payload.get("error"):
            status = "api_error"
        return status, task, report
    except urllib.error.HTTPError as exc:
        return "http_" + str(exc.code), None, None
    except (OSError, ValueError):
        return "unknown_request_outcome", None, None


def atomic_json(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def main(role, root, state):
    os.umask(0o077)
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    personal = state / role
    personal.mkdir(exist_ok=True, mode=0o700)
    with (personal / "worker.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        db = db_open(personal / "missions.sqlite3")
        current = {"agent": role, "state": "starting"}
        mutex = threading.Lock()

        def set_status(status, **extra):
            with mutex:
                current.clear()
                current.update(agent=role, state=status, **extra)

        def heartbeat():
            while not STOP.is_set():
                with mutex:
                    atomic_json(personal / "heartbeat.json", dict(current, heartbeat=utc()))
                STOP.wait(15)

        thread = threading.Thread(target=heartbeat, daemon=True)
        thread.start()
        try:
            while not STOP.is_set():
                try:
                    cfg, projects = config_read(root)
                    if (root / "STOP").exists() or role in cfg.get("paused_agents", []):
                        set_status("paused")
                    elif cfg["mode"] == "observe":
                        set_status("observe", projects=len(projects), inference=False)
                    else:
                        p = next_project(db, projects, time.time(), cfg["interval_seconds"], cfg["max_per_agent_day"])
                        if p is None:
                            set_status("idle", projects=len(projects))
                        else:
                            # One dispatch at a time across six services, to respect the shared API.
                            # The role processes and their persistent histories remain independent.
                            with (state / "dispatch.lock").open("a") as gate:
                                try:
                                    fcntl.flock(gate, fcntl.LOCK_EX | fcntl.LOCK_NB)
                                except BlockingIOError:
                                    set_status("waiting_for_capacity")
                                else:
                                    # Re-read control state after taking the gate.
                                    cfg, projects = config_read(root)
                                    p = next_project(db, projects, time.time(), cfg["interval_seconds"], cfg["max_per_agent_day"])
                                    if (p is not None and cfg["mode"] == "live" and not STOP.is_set()
                                            and not (root / "STOP").exists() and role not in cfg.get("paused_agents", [])):
                                        key = key_read(root, p["id"])
                                        mission = claim(db, p["id"], time.time())
                                        set_status("dispatching", project=p["id"], mission=mission)
                                        status, task, report = submit(role, p, key)
                                        finish(db, mission, status, task, report)
                                        set_status("idle", last_status=status, last_task_id=task)
                except (OSError, ValueError, sqlite3.Error) as exc:
                    set_status("blocked", reason=type(exc).__name__)
                STOP.wait(15)
        finally:
            STOP.set()
            thread.join(timeout=2)
            atomic_json(personal / "heartbeat.json", {"agent": role, "state": "stopped", "heartbeat": utc()})
            db.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--role", choices=ROLES, required=True)
    parser.add_argument("--config", type=Path, default=Path("/config"))
    parser.add_argument("--state", type=Path, default=Path("/portfolio-state"))
    args = parser.parse_args()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: STOP.set())
    main(args.role, args.config, args.state)
