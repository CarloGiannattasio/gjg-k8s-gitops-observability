import pytest
from fastapi.testclient import TestClient

from sample_app.main import create_app


@pytest.mark.parametrize("path", ["/healthz", "/readyz"])
def test_health_endpoints_respond_successfully(path):
    response = TestClient(create_app()).get(path)

    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_app_starts_and_stops_cleanly():
    # Entering the client runs startup, and leaving it runs shutdown.
    with TestClient(create_app()) as client:
        assert client.get("/healthz").status_code == 200
