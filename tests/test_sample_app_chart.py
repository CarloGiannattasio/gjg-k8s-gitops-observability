"""Render the sample app's chart with Helm and check the manifests it produces.

CI also validates the manifests against schemas. These tests cover what a schema
can't: a manifest can be valid and still be unsafe or missing something.
"""

import re
import subprocess
from pathlib import Path

import yaml

CHART = Path(__file__).parent.parent / "charts" / "sample-app"


def render_all(*settings: str) -> list[dict]:
    command = ["helm", "template", "sample-app", str(CHART)]
    for setting in settings:
        command += ["--set", setting]
    output = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
    return [m for m in yaml.safe_load_all(output.stdout) if m]


def render(*settings: str) -> dict[str, dict]:
    """Return the manifests by kind. Without network policies, there is one of each."""
    manifests = render_all(*settings)
    by_kind = {manifest["kind"]: manifest for manifest in manifests}
    assert len(by_kind) == len(manifests), "two manifests share a kind"
    return by_kind


def pod_spec(manifests: dict[str, dict]) -> dict:
    return manifests["Deployment"]["spec"]["template"]["spec"]


def container(manifests: dict[str, dict]) -> dict:
    (only_container,) = pod_spec(manifests)["containers"]
    return only_container


def test_defaults_need_nothing_beyond_plain_kubernetes():
    assert set(render()) == {"Deployment", "Service", "HorizontalPodAutoscaler"}


def test_default_image_is_the_exact_version_in_chart_yaml():
    version = yaml.safe_load((CHART / "Chart.yaml").read_text())["appVersion"]

    assert re.fullmatch(r"\d+\.\d+\.\d+", version)
    assert container(render())["image"] == f"ghcr.io/carlogiannattasio/sample-app:{version}"


def test_probes_use_the_health_endpoints():
    app = container(render())

    assert app["livenessProbe"]["httpGet"]["path"] == "/healthz"
    assert app["readinessProbe"]["httpGet"]["path"] == "/readyz"


def test_cpu_and_memory_have_requests_and_limits():
    resources = container(render())["resources"]

    assert set(resources["requests"]) == {"cpu", "memory"}
    assert set(resources["limits"]) == {"cpu", "memory"}


def test_the_pod_is_locked_down():
    manifests = render()

    assert pod_spec(manifests)["automountServiceAccountToken"] is False
    assert pod_spec(manifests)["securityContext"] == {
        "runAsNonRoot": True,
        "seccompProfile": {"type": "RuntimeDefault"},
    }
    assert container(manifests)["securityContext"] == {
        "allowPrivilegeEscalation": False,
        "readOnlyRootFilesystem": True,
        "capabilities": {"drop": ["ALL"]},
    }


def test_demo_endpoints_are_off_unless_enabled():
    def setting(manifests):
        return {e["name"]: e["value"] for e in container(manifests)["env"]}["DEMO_ENDPOINTS"]

    assert setting(render()) == "false"
    assert setting(render("demoEndpoints.enabled=true")) == "true"


def test_autoscaling_on_leaves_the_replica_count_to_the_autoscaler():
    manifests = render("autoscaling.enabled=true")
    autoscaler = manifests["HorizontalPodAutoscaler"]["spec"]

    assert "replicas" not in manifests["Deployment"]["spec"]
    assert autoscaler["scaleTargetRef"] == {
        "apiVersion": "apps/v1",
        "kind": "Deployment",
        "name": manifests["Deployment"]["metadata"]["name"],
    }
    assert [m["resource"]["name"] for m in autoscaler["metrics"]] == ["cpu"]


def test_autoscaling_off_uses_the_fixed_replica_count():
    manifests = render("autoscaling.enabled=false", "replicaCount=3")

    assert "HorizontalPodAutoscaler" not in manifests
    assert manifests["Deployment"]["spec"]["replicas"] == 3


def test_monitoring_on_scrapes_the_service():
    manifests = render("monitoring.enabled=true")
    monitor = manifests["ServiceMonitor"]["spec"]
    service = manifests["Service"]
    (endpoint,) = monitor["endpoints"]

    # A monitor whose labels or port name don't match is valid, but Prometheus
    # would silently find nothing to scrape.
    assert monitor["selector"]["matchLabels"].items() <= service["metadata"]["labels"].items()
    assert endpoint["port"] in [port["name"] for port in service["spec"]["ports"]]
    assert endpoint["path"] == "/metrics"


def network_policies(*settings: str) -> dict[str, dict]:
    """Return what each network policy says, by name."""
    manifests = render_all("networkPolicy.enabled=true", *settings)
    return {m["metadata"]["name"]: m["spec"] for m in manifests if m["kind"] == "NetworkPolicy"}


def app_labels() -> dict[str, str]:
    return render()["Deployment"]["spec"]["selector"]["matchLabels"]


def test_network_policies_block_every_pod_in_both_directions_by_default():
    # An empty selector means every pod in the namespace. A direction that is listed
    # without any rules allows nothing.
    assert network_policies()["sample-app-deny-all"] == {
        "podSelector": {},
        "policyTypes": ["Ingress", "Egress"],
    }


def test_only_prometheus_may_connect_to_the_app():
    policies = network_policies()
    (name,) = [name for name, policy in policies.items() if "ingress" in policy]

    assert policies[name] == {
        "podSelector": {"matchLabels": app_labels()},
        "policyTypes": ["Ingress"],
        "ingress": [
            {
                # One entry with two selectors, so a pod has to match both. Two entries
                # would let in every pod of the monitoring namespace.
                "from": [
                    {
                        "namespaceSelector": {
                            "matchLabels": {"kubernetes.io/metadata.name": "monitoring"}
                        },
                        "podSelector": {"matchLabels": {"app.kubernetes.io/name": "prometheus"}},
                    }
                ],
                "ports": [{"protocol": "TCP", "port": "http"}],
            }
        ],
    }
    # A policy with an unknown port name is valid, but would block Prometheus.
    assert "http" in [port["name"] for port in container(render())["ports"]]


def test_the_app_may_only_connect_to_cluster_dns():
    policies = network_policies()
    (name,) = [name for name, policy in policies.items() if "egress" in policy]

    assert policies[name] == {
        "podSelector": {"matchLabels": app_labels()},
        "policyTypes": ["Egress"],
        "egress": [
            {
                "to": [
                    {
                        "namespaceSelector": {
                            "matchLabels": {"kubernetes.io/metadata.name": "kube-system"}
                        },
                        "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}},
                    }
                ],
                "ports": [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}],
            }
        ],
    }
