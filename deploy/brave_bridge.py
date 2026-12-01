#!/usr/bin/env python3
"""Passerelle de recherche : meme format que SearXNG (GET /search?q=...&format=json), reponses de l'API officielle Brave Search.

Service interne (reseau Compose, aucun port publie). La cle BRAVE_API_KEY n'est jamais journalisee ; les termes de recherche non plus.
Un plafond de requetes par jour UTC (BRAVE_DAILY_LIMIT, 100 par defaut) borne la depense ; il repart a zero si le service redemarre.
"""
import datetime as dt
import json
import os
import threading
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

API = "https://api.search.brave.com/res/v1/web/search"
MAX_BODY = 2 * 1024 * 1024
LOCK = threading.Lock()
USED = {"day": None, "count": 0}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def allow(limit, today=None):
    today = today or dt.datetime.now(dt.timezone.utc).date()
    with LOCK:
        if USED["day"] != today:
            USED.update(day=today, count=0)
        if USED["count"] >= limit:
            return False
        USED["count"] += 1
        return True


def convert(payload):
    items = ((payload.get("web") or {}).get("results") or []) if isinstance(payload, dict) else []
    out = []
    for item in items:
        if not isinstance(item, dict):
            continue
        url = str(item.get("url") or "")
        parts = urllib.parse.urlsplit(url)
        if parts.scheme in ("http", "https") and parts.hostname:
            out.append({"url": url, "title": str(item.get("title") or ""),
                        "content": str(item.get("description") or ""), "engine": "brave"})
    return out


def search(query, key):
    request = urllib.request.Request(API + "?" + urllib.parse.urlencode({"q": query[:400], "count": 10}),
                                     headers={"Accept": "application/json", "X-Subscription-Token": key})
    with urllib.request.build_opener(NoRedirect()).open(request, timeout=20) as response:
        return convert(json.loads(response.read(MAX_BODY)))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # l'URL contient les termes de recherche

    def reply(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        query = (urllib.parse.parse_qs(parsed.query).get("q") or [""])[0].strip()
        if parsed.path != "/search" or not query:
            return self.reply(404, {"error": "not_found"})
        key = os.environ.get("BRAVE_API_KEY", "")
        if not key:
            return self.reply(503, {"error": "brave_key_missing"})
        if not allow(int(os.environ.get("BRAVE_DAILY_LIMIT") or 100)):
            return self.reply(429, {"error": "daily_limit"})
        try:
            self.reply(200, {"query": query, "results": search(query, key)})
        except urllib.error.HTTPError as exc:
            print("brave http", exc.code, flush=True)
            self.reply(502, {"error": "brave_http_" + str(exc.code)})
        except (OSError, ValueError) as exc:
            print("brave", type(exc).__name__, flush=True)
            self.reply(502, {"error": "brave_unavailable"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
