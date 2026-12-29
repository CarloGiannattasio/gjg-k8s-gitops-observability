"""Logs the alerts that Alertmanager sends, one line for each.

Without a Slack webhook, it also stands in for Slack, on the path /slack. Those lines
start with SLACK, because they are about alerts that already have a line of their own.

It shows that notifications are delivered, without an account anywhere. It uses only
Python's standard library, so there is no image to build for it.
"""

import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8080


def describe(alert: dict) -> str:
    labels, notes = alert["labels"], alert["annotations"]
    return (
        f"{alert['status'].upper()} {labels['alertname']}"
        f" severity={labels.get('severity')} namespace={labels.get('namespace')}:"
        f" {notes.get('summary')}. {notes.get('description')}"
    )


def describe_slack(message: dict) -> str:
    """Return the texts that Slack would show. Alertmanager puts them in an attachment."""
    (card,) = message["attachments"]
    fields = [f"{field['title']}: {field['value']}" for field in card["fields"]]
    return "SLACK " + " | ".join([card["title"], *fields, card["text"]])


def log(line: str):
    received = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    # A line break in a text would look like the start of another alert.
    print(received, " ".join(line.split()), flush=True)


class Receiver(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/slack":
            log(describe_slack(body))
        else:
            # A list, because Alertmanager groups alerts that belong together.
            for alert in body["alerts"]:
                log(describe(alert))
        self.answer_ok()

    # For the health checks.
    def do_GET(self):
        self.answer_ok()

    def answer_ok(self):
        # Slack answers "ok", and Alertmanager takes anything else as a failure.
        self.send_response(200)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"ok")

    # By default, every request is logged. The health checks would bury the alerts.
    def log_request(self, *args):
        pass


print(f"Waiting for alerts on port {PORT}", flush=True)
ThreadingHTTPServer(("", PORT), Receiver).serve_forever()
