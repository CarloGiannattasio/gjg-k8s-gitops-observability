import pytest



def test_different_path_values_share_one_route_label(service):
    service.http.get("/items/1")
    service.http.get("/items/2")

    assert service.samples("http_requests_total") == [
        ({"method": "GET", "route": "/items/{item_id}", "status": "200"}, 2),
    ]


def test_unknown_paths_share_one_route_label(service):
    service.http.get("/nope")
    service.http.get("/admin.php")

    assert service.samples("http_requests_total") == [
        ({"method": "GET", "route": "unmatched", "status": "404"}, 2),
    ]


def test_health_and_metrics_requests_are_not_counted(service):
    for path in ["/healthz", "/readyz", "/metrics"]:
        service.http.get(path)

    assert service.samples("http_requests_total") == []
    assert service.samples("http_request_errors_total") == []
    assert service.samples("http_request_duration_seconds_count") == []


def test_unhandled_exceptions_are_counted_as_server_errors(service):
    @service.app.get("/broken")
    async def broken():
        raise RuntimeError("bug")

    assert service.http.get("/broken").status_code == 500

    assert service.samples("http_requests_total") == [
        ({"method": "GET", "route": "/broken", "status": "500"}, 1),
    ]
    assert service.samples("http_request_errors_total") == [
        ({"method": "GET", "route": "/broken"}, 1),
    ]


def test_a_route_without_server_errors_reports_zero_errors(service):
    # Zero, not missing: an error rate can't be worked out from a missing series.
    service.http.get("/items/1")
    assert service.http.get("/items/not-a-number").status_code == 422

    assert service.samples("http_request_errors_total") == [
        ({"method": "GET", "route": "/items/{item_id}"}, 0),
    ]


def test_made_up_methods_share_one_method_label(service):
    # A client can send any word as the method, so it can't be a label as it is.
    service.http.request("FOO", "/items/1")
    service.http.request("BAR", "/items/1")

    assert service.samples("http_requests_total") == [
        ({"method": "other", "route": "/items/{item_id}", "status": "405"}, 2),
    ]


@pytest.mark.parametrize("path", ["/docs", "/redoc", "/openapi.json"])
def test_generated_api_pages_are_not_served(service, path):
    # They would be counted as unmatched even though they succeed.
    assert service.http.get(path).status_code == 404
