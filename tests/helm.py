"""Render a chart the way Argo CD does, for the tests."""

import subprocess
from pathlib import Path

import yaml


def template(release: str, chart: Path, *settings: str, namespace: str = "default") -> list[dict]:
    """Return the chart's manifests. Each setting is written as for "helm --set"."""
    command = ["helm", "template", release, str(chart), "--namespace", namespace]
    for setting in settings:
        command += ["--set", setting]
    output = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    return [manifest for manifest in yaml.safe_load_all(output.stdout) if manifest]
