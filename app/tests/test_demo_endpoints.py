import pytest

from sample_app.main import create_app
from tests.service import Service


@pytest.fixture
def demo_service(monkeypatch):
    monkeypatch.setenv("DEMO_ENDPOINTS", "true")
    return Service(create_app())


def test_fail_returns_a_counted_server_error_when_enabled(demo_service):
    assert demo_service.http.get("/fail").status_code == 500

    assert demo_service.samples("http_request_errors_total") == [
        ({"method": "GET", "route": "/fail"}, 1),
    ]


def test_slow_lands_in_the_first_bucket_above_the_alert_threshold_when_enabled(demo_service):
    assert demo_service.http.get("/slow").status_code == 200

    # Any higher, and the alert would report a p95 far above the real time.
    buckets = demo_service.latency_buckets("/slow")
    assert buckets["1.0"] == 1
    assert buckets["0.5"] == 0


@pytest.mark.parametrize("path", ["/fail", "/slow"])
@pytest.mark.parametrize("setting", [None, "", "false", "1"])
def test_demo_endpoints_return_404_unless_set_to_true(monkeypatch, path, setting):
    if setting is None:
        monkeypatch.delenv("DEMO_ENDPOINTS", raising=False)
    else:
        monkeypatch.setenv("DEMO_ENDPOINTS", setting)

    assert Service(create_app()).http.get(path).status_code == 404
