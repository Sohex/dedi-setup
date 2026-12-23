#!/usr/bin/env python3
"""Accept vmalert's Alertmanager v2 push (/api/v2/alerts) and repost to ntfy."""
import json
import os
import threading
import time
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# NTFY_BASE comes from the quadlet (Environment=), NTFY_TOPIC/NTFY_TOKEN from observ.env.
# Assembled here because systemd does NOT expand ${NTFY_TOPIC} inside an Environment= line.
NTFY_URL = os.environ["NTFY_BASE"].rstrip("/") + "/" + os.environ["NTFY_TOPIC"]
NTFY_TOKEN = os.environ["NTFY_TOKEN"]
PORT = int(os.environ.get("PORT", "9099"))
RESEND_TTL = int(os.environ.get("RESEND_TTL", "1800"))

PRIO = {"warning": "high", "critical": "urgent"}
_seen = {}
_lock = threading.Lock()


def _key(alert):
    return json.dumps(sorted(alert.get("labels", {}).items()))


def _resolved(alert):
    ends = alert.get("endsAt", "")
    if not ends:
        return False
    try:
        t = datetime.fromisoformat(ends.replace("Z", "+00:00"))
    except ValueError:
        return False
    return t <= datetime.now(timezone.utc)


def _post(title, body, prio):
    req = urllib.request.Request(
        NTFY_URL,
        data=body.encode(),
        headers={"Authorization": f"Bearer {NTFY_TOKEN}", "Title": title, "Priority": prio},
        method="POST",
    )
    try:
        urllib.request.urlopen(req, timeout=15).read()
    except Exception:
        pass


def handle(alerts):
    now = time.time()
    for a in alerts:
        labels = a.get("labels", {})
        ann = a.get("annotations", {})
        name = labels.get("alertname", "alert")
        host = labels.get("host", "dedi")
        key = _key(a)
        if _resolved(a):
            with _lock:
                _seen.pop(key, None)
            _post(f"{host} {name} resolved", ann.get("summary", name), "low")
            continue
        with _lock:
            last = _seen.get(key, 0)
            if now - last < RESEND_TTL:
                continue
            _seen[key] = now
        prio = PRIO.get(labels.get("severity", ""), "default")
        body = ann.get("summary") or ann.get("description") or name
        _post(f"{host} {name}", body, prio)


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        if self.path != "/api/v2/alerts":
            self.send_response(404)
            self.end_headers()
            return
        n = int(self.headers.get("Content-Length", "0"))
        try:
            alerts = json.loads(self.rfile.read(n) or b"[]")
        except json.JSONDecodeError:
            self.send_response(400)
            self.end_headers()
            return
        handle(alerts if isinstance(alerts, list) else [])
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
