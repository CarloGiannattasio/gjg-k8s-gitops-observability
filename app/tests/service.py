from fastapi.testclient import TestClient
from prometheus_client.parser import text_string_to_metric_families


class Service:
    """The app as its callers and Prometheus see it: over HTTP."""

    def __init__(self, app):
        self.app = app
        # Return a 500 like a real server, instead of raising into the test.
        self.http = TestClient(app, raise_server_exceptions=False)

    def samples(self, name):
        """Read one metric from /metrics as a list of (labels, value)."""
        text = self.http.get("/metrics").text
        return [
            (sample.labels, sample.value)
            for family in text_string_to_metric_families(text)
            for sample in family.samples
            if sample.name == name
        ]

    def latency_buckets(self, route):
        """Map each bucket's upper limit to its request count.

        Buckets are cumulative: each one counts every request up to its limit.
        """
        return {
            labels["le"]: count
            for labels, count in self.samples("http_request_duration_seconds_bucket")
            if labels["route"] == route
        }
