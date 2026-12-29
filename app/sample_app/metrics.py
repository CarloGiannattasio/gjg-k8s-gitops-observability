from prometheus_client import CollectorRegistry, Counter, Histogram

# Probes and scrapes arrive constantly and would drown out real traffic.
EXCLUDED_PATHS = {"/healthz", "/readyz", "/metrics"}

# In seconds. The latency alert's threshold is 0.5, and Prometheus can only tell
# exactly how many requests exceeded a value if that value is a bucket limit.
LATENCY_BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10)

# A client can send any word as the method, and each new label value is a new
# time series. Anything else is counted as "other".
KNOWN_METHODS = {"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"}


class MetricsMiddleware:
    """Counts and times every request except probes and scrapes."""

    def __init__(self, app, registry: CollectorRegistry, clock):
        self.app = app
        self.clock = clock
        self.requests = Counter(
            "http_requests_total",
            "Requests handled.",
            ["method", "route", "status"],
            registry=registry,
        )
        self.errors = Counter(
            "http_request_errors_total",
            "Requests that ended in a server error (5xx).",
            ["method", "route"],
            registry=registry,
        )
        self.latency = Histogram(
            "http_request_duration_seconds",
            "Time taken to handle a request, in seconds.",
            ["method", "route"],
            buckets=LATENCY_BUCKETS,
            registry=registry,
        )

    async def __call__(self, scope, receive, send):
        # Startup and shutdown also pass through here, and have no path.
        if scope["type"] != "http" or scope["path"] in EXCLUDED_PATHS:
            await self.app(scope, receive, send)
            return

        # An unhandled exception skips send, because the framework turns it into
        # a 500 outside this middleware. So assume a 500 until a response starts.
        status = 500

        async def send_and_note_status(message):
            nonlocal status
            if message["type"] == "http.response.start":
                status = message["status"]
            await send(message)

        started = self.clock()
        try:
            await self.app(scope, receive, send_and_note_status)
        finally:
            # The template, such as /items/{item_id}, not the path that was asked
            # for. Otherwise every new ID or mistyped URL would add a time series.
            route = scope["route"].path if "route" in scope else "unmatched"
            method = scope["method"] if scope["method"] in KNOWN_METHODS else "other"
            self.requests.labels(method, route, status).inc()
            self.latency.labels(method, route).observe(self.clock() - started)
            # labels() creates the series at zero, so it exists before any error.
            errors = self.errors.labels(method, route)
            if status >= 500:
                errors.inc()
