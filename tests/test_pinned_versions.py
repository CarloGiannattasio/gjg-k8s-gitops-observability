"""Check that a version written down in more than one file is the same everywhere."""

import re
from pathlib import Path

import yaml

from helm import template

ROOT = Path(__file__).parent.parent
WORKFLOWS = ROOT / ".github" / "workflows"
VERSIONS = yaml.safe_load((WORKFLOWS / "platform.yml").read_text())["env"]


def app_base_image() -> str:
    return re.search(r"^FROM (\S+)$", (ROOT / "app" / "Dockerfile").read_text(), re.MULTILINE).group(1)


def test_the_alert_receiver_runs_the_image_that_the_app_is_built_from():
    manifests = template("observability", ROOT / "charts" / "observability")
    (deployment,) = [m for m in manifests if m["kind"] == "Deployment"]
    (container,) = deployment["spec"]["template"]["spec"]["containers"]

    assert container["image"] == app_base_image()


def test_ci_uses_the_python_version_of_the_apps_image():
    assert app_base_image().startswith(f"python:{VERSIONS['PYTHON_VERSION']}-")


def test_the_quickstart_workflow_uses_the_same_tools_as_the_platform_workflow():
    steps = yaml.safe_load((WORKFLOWS / "quickstart.yml").read_text())["jobs"]["quickstart"]["steps"]
    inputs = {step["uses"].split("@")[0]: step["with"] for step in steps if "uses" in step}

    assert inputs["helm/kind-action"]["version"] == VERSIONS["KIND_VERSION"]
    assert inputs["helm/kind-action"]["kubectl_version"] == VERSIONS["KUBECTL_VERSION"]
    assert inputs["azure/setup-helm"]["version"] == VERSIONS["HELM_VERSION"]


def test_make_up_expects_the_tools_that_ci_uses():
    script = (ROOT / "bootstrap" / "check-tools.sh").read_text()
    expected = dict(re.findall(r"check_version (kind|Helm) \S+ (\S+)", script))

    assert VERSIONS["KIND_VERSION"].startswith(f"v{expected['kind']}.")
    assert VERSIONS["HELM_VERSION"].startswith(f"v{expected['Helm']}.")
