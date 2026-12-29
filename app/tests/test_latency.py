import pytest

from sample_app.main import create_app
from tests.service import Service


class FakeClock:
    """Time that moves only when told to, so durations are exact."""

    def __init__(self):
        self.now = 100.0

    def __call__(self):
        return self.now


@pytest.mark.parametrize(
    ("seconds", "bucket", "next_lower_bucket"),
    [
        (0.2, "0.25", "0.1"),
        (0.5, "0.5", "0.25"),
        (0.501, "1.0", "0.5"),
        (60, "+Inf", "10.0"),
    ],
)
def test_latency_lands_in_the_expected_bucket(seconds, bucket, next_lower_bucket):
    clock = FakeClock()
    service = Service(create_app(clock=clock))

    @service.app.get("/timed")
    async def timed():
        clock.now += seconds

    service.http.get("/timed")

    buckets = service.latency_buckets("/timed")
    assert buckets[bucket] == 1
    assert buckets[next_lower_bucket] == 0
