"""A small service that reports its own request metrics to Prometheus."""

import asyncio
import os
import time

from fastapi import FastAPI, HTTPException, Response
from prometheus_client import CONTENT_TYPE_LATEST, CollectorRegistry, generate_latest

from sample_app.metrics import MetricsMiddleware

# Well above the latency alert's threshold of 0.5 seconds, and in the bucket that ends
# at 1. Prometheus only knows which bucket a request fell into and estimates the p95
# within its limits, so this reads as 0.975. In the next bucket, it would read as 2.4.
SLOW_SECONDS = 0.8


def create_app(clock=time.perf_counter) -> FastAPI:
    """Build the app. Tests pass their own clock to get exact durations."""
    # Without a schema URL, FastAPI doesn't serve its API pages either. They have
    # no route template, so the metrics would count them as unknown paths.
    app = FastAPI(title="sample-app", openapi_url=None)
    # One registry per app, so that each test starts with empty metrics.
    registry = CollectorRegistry()
    app.add_middleware(MetricsMiddleware, registry=registry, clock=clock)

    # Kubernetes restarts the container when this fails.
    @app.get("/healthz")
    async def liveness() -> dict[str, str]:
        return {"status": "ok"}

    # Kubernetes stops sending traffic when this fails. The service has no
    # dependencies to wait for, so it is ready as soon as it can answer.
    @app.get("/readyz")
    async def readiness() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/metrics")
    async def metrics() -> Response:
        return Response(generate_latest(registry), media_type=CONTENT_TYPE_LATEST)

    @app.get("/items/{item_id}")
    async def get_item(item_id: int) -> dict[str, int]:
        return {"item_id": item_id}

    # Off by default, so nobody can make the service fail unless its operator
    # chose to allow it. Without these routes, the paths return an ordinary 404.
    if os.environ.get("DEMO_ENDPOINTS") == "true":
        add_demo_endpoints(app)

    return app


def add_demo_endpoints(app: FastAPI) -> None:
    @app.get("/fail")
    async def fail() -> None:
        raise HTTPException(status_code=500, detail="Failed on purpose")

    @app.get("/slow")
    async def slow() -> dict[str, str]:
        await asyncio.sleep(SLOW_SECONDS)
        return {"status": "slow on purpose"}
