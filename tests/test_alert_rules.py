"""Render the sample app's alert rules and check them with promtool.

The cluster has no webhook that rejects a broken rule, so this is where one is
caught. promtool has to be the version of Prometheus that the platform runs.
"""

import shutil
import subprocess
from pathlib import Path

import pytest
import yaml

TESTS = Path(__file__).parent
CHART = TESTS.parent / "charts" / "sample-app"


def rules(*settings: str) -> dict:
    """Return what Prometheus gets to read: the PrometheusRule's spec."""
    command = ["helm", "template", "sample-app", str(CHART), "--namespace", "sample-app"]
    for setting in ("monitoring.enabled=true", *settings):
        command += ["--set", setting]
    output = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    manifests = [m for m in yaml.safe_load_all(output.stdout) if m]
    (rule,) = [m for m in manifests if m["kind"] == "PrometheusRule"]
    return rule["spec"]


def alerts(*settings: str) -> dict[str, dict]:
    """Return the alerts by name."""
    return {rule["alert"]: rule for group in rules(*settings)["groups"] for rule in group["rules"]}


@pytest.fixture
def rules_file(tmp_path: Path) -> Path:
    path = tmp_path / "rules.yaml"
    path.write_text(yaml.safe_dump(rules()))
    return path


def test_promtool_accepts_the_rules(rules_file: Path):
    subprocess.run(["promtool", "check", "rules", "--lint=all", "--lint-fatal", rules_file], check=True)


def test_the_alerts_fire_only_when_they_should(rules_file: Path):
    # promtool looks for the rules next to the file with the tests.
    tests = shutil.copy(TESTS / "alert_rules.yaml", rules_file.parent)

    subprocess.run(["promtool", "test", "rules", tests], check=True)


def test_the_durations_can_be_changed():
    changed = alerts(
        "monitoring.alerts.errorRateFor=5m",
        "monitoring.alerts.latencyFor=10m",
        "monitoring.alerts.restartWindow=1h",
    )

    assert changed["SampleAppHighErrorRate"]["for"] == "5m"
    assert changed["SampleAppHighLatency"]["for"] == "10m"
    assert "[1h]" in changed["SampleAppRestarting"]["expr"]
