"""Logs the alerts that Alertmanager sends, one line for each.

It shows that notifications are delivered, without an account anywhere. It uses only
Python's standard library, so there is no image to build for it.
"""

import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8080


def describe(alert: dict) -> str:
    labels, notes = alert["labels"], alert["annotations"]
    received = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    line = (
        f"{received} {alert['status'].upper()} {labels['alertname']}"
        f" severity={labels.get('severity')} namespace={labels.get('namespace')}:"
        f" {notes.get('summary')}. {notes.get('description')}"
    )
    # A line break in a text would look like the start of another alert.
    return " ".join(line.split())


class Receiver(BaseHTTPRequestHandler):
    # Alertmanager sends a list, because it groups alerts that belong together.
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        for alert in json.loads(body)["alerts"]:
            print(describe(alert), flush=True)
        self.answer_ok()

    # For the health checks.
    def do_GET(self):
        self.answer_ok()

    def answer_ok(self):
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    # By default, every request is logged. The health checks would bury the alerts.
    def log_request(self, *args):
        pass


print(f"Waiting for alerts on port {PORT}", flush=True)
ThreadingHTTPServer(("", PORT), Receiver).serve_forever()
