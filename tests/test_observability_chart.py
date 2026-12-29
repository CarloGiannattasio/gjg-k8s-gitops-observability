"""Render the observability chart and check its dashboards and its alert receiver."""

import json
import re
import subprocess
from pathlib import Path

import yaml

CHART = Path(__file__).parent.parent / "charts" / "observability"


def render() -> list[dict]:
    command = ["helm", "template", "observability", str(CHART)]
    output = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    return [m for m in yaml.safe_load_all(output.stdout) if m]


def dashboards() -> dict[str, dict]:
    """Return the dashboards by file name, from the ConfigMaps Grafana looks for."""
    found = {}
    for manifest in render():
        if manifest["metadata"].get("labels", {}).get("grafana_dashboard") == "1":
            assert manifest["kind"] == "ConfigMap"
            found |= {name: json.loads(text) for name, text in manifest["data"].items()}
    return found


def test_every_dashboard_file_is_deployed():
    files = {path.name for path in (CHART / "dashboards").glob("*.json")}

    assert files
    assert set(dashboards()) == files


def test_dashboards_have_a_fixed_uid_and_no_database_id():
    for name, dashboard in dashboards().items():
        # The UID is part of the URL, so links survive a rebuild. The ID is a row
        # number in one Grafana's database.
        assert dashboard["uid"], name
        assert dashboard.get("id") is None, name


def test_dashboards_work_with_any_prometheus_data_source():
    for name, dashboard in dashboards().items():
        assert [v["type"] for v in dashboard["templating"]["list"]] == ["datasource"], name
        for panel in dashboard["panels"]:
            assert panel["datasource"]["uid"] == "${datasource}", panel["title"]


def test_the_app_dashboard_shows_requests_errors_and_latency():
    panels = dashboards()["sample-app.json"]["panels"]

    assert [panel["title"] for panel in panels] == ["Request rate", "Error rate", "p95 latency"]


def receiver_pod() -> dict:
    (deployment,) = [m for m in render() if m["kind"] == "Deployment"]
    return deployment["spec"]["template"]["spec"]


def test_the_alert_receiver_meets_the_same_security_standard_as_the_app():
    pod = receiver_pod()
    (container,) = pod["containers"]

    assert pod["automountServiceAccountToken"] is False
    assert pod["securityContext"]["runAsNonRoot"] is True
    assert pod["securityContext"]["seccompProfile"] == {"type": "RuntimeDefault"}
    assert container["securityContext"] == {
        "allowPrivilegeEscalation": False,
        "readOnlyRootFilesystem": True,
        "capabilities": {"drop": ["ALL"]},
    }
    assert set(container["resources"]["requests"]) == {"cpu", "memory"}
    assert set(container["resources"]["limits"]) == {"cpu", "memory"}


def test_the_alert_receiver_runs_an_exact_image():
    (container,) = receiver_pod()["containers"]

    assert re.fullmatch(r"python:[^@]+@sha256:[0-9a-f]{64}", container["image"])
