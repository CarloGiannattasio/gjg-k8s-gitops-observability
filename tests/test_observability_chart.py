"""Render the observability chart and check that Grafana can load its dashboards."""

import json
import subprocess
from pathlib import Path

import yaml

CHART = Path(__file__).parent.parent / "charts" / "observability"


def dashboards() -> dict[str, dict]:
    """Return the dashboards by file name, from the ConfigMaps Grafana looks for."""
    command = ["helm", "template", "observability", str(CHART)]
    output = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    manifests = [m for m in yaml.safe_load_all(output.stdout) if m]
    found = {}
    for manifest in manifests:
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
