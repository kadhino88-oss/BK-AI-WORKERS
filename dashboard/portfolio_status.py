"""Lecture seule de l'etat des six agents du portefeuille (deploy/portfolio_agent.py), pour la page /agents.html.

Aucune ecriture, aucun appel reseau. Les rapports des missions ne sont jamais renvoyes (donnees professionnelles).
"""
import datetime as dt
import json
import os
import sqlite3
from pathlib import Path

ROLES = (("alex", "Alex", "Commercial"), ("lucas", "Lucas", "Technique"), ("maya", "Maya", "Marketing"),
         ("noah", "Noah", "Administration"), ("dario", "Dario", "Analyse financière"), ("yanis", "Yanis", "Chef de projet"))
STALE_SECONDS = 60  # le signal de vie est ecrit toutes les 15 secondes


def _heartbeat(path, now):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        at = dt.datetime.fromisoformat(data["heartbeat"])
        age = (now - at).total_seconds()
    except (OSError, ValueError, KeyError, TypeError):
        return {"state": "not_started", "heartbeat": None}
    state = str(data.get("state") or "unknown")[:40]
    if state != "stopped" and age > STALE_SECONDS:
        state = "offline"
    return {"state": state, "heartbeat": data["heartbeat"]}


def _missions(path):
    """(missions sur 24 h, derniere mission) ; (None, None) si l'historique est illisible : jamais un faux zero."""
    if not path.is_file():
        return 0, None
    try:
        db = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=2)
        try:
            since = dt.datetime.now(dt.timezone.utc).timestamp() - 86400
            count = db.execute("SELECT COUNT(*) FROM missions WHERE created>?", (since,)).fetchone()[0]
            row = db.execute("SELECT project, created, status FROM missions ORDER BY id DESC LIMIT 1").fetchone()
        finally:
            db.close()
    except sqlite3.Error:
        return None, None
    last = None
    if row:
        last = {"project": row[0], "status": row[2],
                "at": dt.datetime.fromtimestamp(row[1], dt.timezone.utc).isoformat()}
    return count, last


def read_status(state_dir=None):
    root = Path(state_dir or os.environ.get("BK_PORTFOLIO_STATE") or "/portfolio-state")
    now = dt.datetime.now(dt.timezone.utc)
    agents = []
    for agent_id, name, role in ROLES:
        count, last = _missions(root / agent_id / "missions.sqlite3")
        agents.append(dict(_heartbeat(root / agent_id / "heartbeat.json", now),
                           id=agent_id, name=name, role=role, missions24h=count, lastMission=last))
    return {"installed": root.is_dir(), "generatedAt": now.isoformat(), "agents": agents}
