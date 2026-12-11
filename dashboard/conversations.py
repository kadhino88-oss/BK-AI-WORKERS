"""Private, per-client conversation channels for each Worker."""
import datetime
import json
import os
import re
import secrets
import uuid

_CLIENT_RE = re.compile(r"^[A-Za-z0-9_-]{1,80}$")
_WORKER_RE = re.compile(r"^[a-z][a-z0-9_-]{0,39}$")
_CONVERSATION_RE = re.compile(r"^CONV-[A-F0-9]{32}$")


def _now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")


def _valid(root, client_id, worker_id):
    return bool(root and _CLIENT_RE.fullmatch(str(client_id or "")) and _WORKER_RE.fullmatch(str(worker_id or "").lower()))


def _meta_dir(root, client_id, worker_id):
    if not _valid(root, client_id, worker_id):
        return None
    return os.path.join(root, "runtime", "conversations", client_id, worker_id.lower())


def _thread_path(root, client_id, worker_id, conversation_id):
    if not _valid(root, client_id, worker_id):
        return None
    wid = worker_id.upper()
    if conversation_id == "legacy":
        return os.path.join(root, "runtime", "threads", client_id, wid + ".jsonl")
    if not _CONVERSATION_RE.fullmatch(str(conversation_id or "")):
        return None
    return os.path.join(root, "runtime", "threads", client_id, f"{wid}--{conversation_id}.jsonl")


def _meta_path(root, client_id, worker_id, conversation_id):
    directory = _meta_dir(root, client_id, worker_id)
    if not directory or not _CONVERSATION_RE.fullmatch(str(conversation_id or "")):
        return None
    return os.path.join(directory, conversation_id + ".json")


def _read_json(path):
    try:
        with open(path, encoding="utf-8") as stream:
            value = json.load(stream)
        return value if isinstance(value, dict) else None
    except (OSError, ValueError):
        return None


def _write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp-" + secrets.token_hex(6)
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as stream:
            json.dump(value, stream, ensure_ascii=False)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def create_conversation(root, client_id, worker_id, title=""):
    directory = _meta_dir(root, client_id, worker_id)
    if not directory:
        return None
    now = _now()
    conversation_id = "CONV-" + uuid.uuid4().hex.upper()
    clean_title = " ".join(str(title or "Nouvelle discussion").split())[:100] or "Nouvelle discussion"
    item = {"conversationId": conversation_id, "workerId": worker_id.lower(), "title": clean_title,
            "createdAtUtc": now, "updatedAtUtc": now}
    _write_json(os.path.join(directory, conversation_id + ".json"), item)
    return item


def list_conversations(root, client_id, worker_id):
    directory = _meta_dir(root, client_id, worker_id)
    if not directory:
        return []
    items = []
    if os.path.isdir(directory):
        for name in os.listdir(directory):
            if not name.endswith(".json") or not _CONVERSATION_RE.fullmatch(name[:-5]):
                continue
            item = _read_json(os.path.join(directory, name))
            if item and item.get("workerId") == worker_id.lower():
                items.append(item)
    legacy = _thread_path(root, client_id, worker_id, "legacy")
    if legacy and os.path.isfile(legacy):
        try:
            updated = datetime.datetime.fromtimestamp(os.path.getmtime(legacy), datetime.timezone.utc).isoformat().replace("+00:00", "Z")
        except OSError:
            updated = ""
        items.append({"conversationId": "legacy", "workerId": worker_id.lower(), "title": "Historique précédent",
                      "createdAtUtc": updated, "updatedAtUtc": updated, "legacy": True})
    return sorted(items, key=lambda x: str(x.get("updatedAtUtc") or x.get("createdAtUtc") or ""), reverse=True)


def conversation_exists(root, client_id, worker_id, conversation_id):
    if conversation_id == "legacy":
        path = _thread_path(root, client_id, worker_id, conversation_id)
        return bool(path and os.path.isfile(path))
    path = _meta_path(root, client_id, worker_id, conversation_id)
    item = _read_json(path) if path else None
    return bool(item and item.get("workerId") == worker_id.lower())


def read_messages(root, client_id, worker_id, conversation_id):
    if not conversation_exists(root, client_id, worker_id, conversation_id):
        return None
    path = _thread_path(root, client_id, worker_id, conversation_id)
    messages = []
    directory = os.path.dirname(path)
    prefix = os.path.basename(path)[:-6] + ".archive-"
    paths = sorted(os.path.join(directory, name) for name in os.listdir(directory)
                   if name.startswith(prefix) and name.endswith(".jsonl")) if os.path.isdir(directory) else []
    paths.append(path)
    for source in paths:
        try:
            with open(source, encoding="utf-8") as stream:
                for line in stream:
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(entry, dict) or not entry.get("request") or not entry.get("answer"):
                        continue
                    messages.append({"taskId": entry.get("taskId"), "createdAtUtc": entry.get("ts"),
                                     "request": entry.get("request"), "answer": entry.get("answer"),
                                     "files": [{"filename": name} for name in (entry.get("files") or []) if isinstance(name, str)],
                                     "actions": entry.get("actions") or [],
                                     "delegations": entry.get("delegations") or []})
        except FileNotFoundError:
            continue
    messages.sort(key=lambda item: str(item.get("createdAtUtc") or ""))
    return messages


def rename_conversation(root, client_id, worker_id, conversation_id, title):
    path = _meta_path(root, client_id, worker_id, conversation_id)
    item = _read_json(path) if path else None
    clean_title = " ".join(str(title or "").split())[:100]
    if not item or item.get("workerId") != worker_id.lower() or not clean_title:
        return None
    item["title"] = clean_title
    item["updatedAtUtc"] = _now()
    _write_json(path, item)
    return item


def delete_conversation(root, client_id, worker_id, conversation_id):
    if conversation_id == "legacy":
        return False
    meta = _meta_path(root, client_id, worker_id, conversation_id)
    thread = _thread_path(root, client_id, worker_id, conversation_id)
    item = _read_json(meta) if meta else None
    if not item or item.get("workerId") != worker_id.lower():
        return False
    for path in (meta, thread):
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
    directory = os.path.dirname(thread)
    prefix = os.path.basename(thread)[:-6] + ".archive-"
    if os.path.isdir(directory):
        for name in os.listdir(directory):
            if name.startswith(prefix) and name.endswith(".jsonl"):
                try:
                    os.remove(os.path.join(directory, name))
                except FileNotFoundError:
                    pass
    return True
