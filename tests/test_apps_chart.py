"""Render the chart of child Applications and check what Argo CD will be told to do.

Most tests look at every Application, so one added later is checked too.
"""

import re
from pathlib import Path

import yaml

from helm import template

ROOT = Path(__file__).parent.parent
CHART = ROOT / "apps"
REPO_URL = "https://example.com/this-repository.git"
BRANCH = "some/branch"


def render_all(*settings: str) -> list[dict]:
    return template("root", CHART, f"repoURL={REPO_URL}", f"revision={BRANCH}", *settings)


def render(*settings: str) -> dict[str, dict]:
    """Return the Applications by name."""
    manifests = render_all(*settings)
    assert {m["kind"] for m in manifests} <= {"Application", "Namespace"}
    return {m["metadata"]["name"]: m for m in manifests if m["kind"] == "Application"}


def sources(application: dict) -> list[dict]:
    """An Application has either one source or a list of them."""
    spec = application["spec"]
    return spec["sources"] if "sources" in spec else [spec["source"]]


def wave(application: dict) -> int:
    return int(application["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"])


def test_every_application_syncs_prunes_and_heals_itself():
    for name, application in render().items():
        automated = application["spec"]["syncPolicy"]["automated"]
        assert automated == {"prune": True, "selfHeal": True}, name


def test_removing_an_application_from_git_removes_what_it_deployed():
    for name, application in render().items():
        finalizers = application["metadata"].get("finalizers")
        assert finalizers == ["resources-finalizer.argocd.argoproj.io"], name


def test_everything_from_this_repository_uses_the_chosen_branch():
    from_here = [s for a in render().values() for s in sources(a) if s["repoURL"] == REPO_URL]

    assert from_here
    assert {source["targetRevision"] for source in from_here} == {BRANCH}


def test_charts_from_elsewhere_are_pinned_to_an_exact_version():
    for name, application in render().items():
        for source in sources(application):
            if source["repoURL"] != REPO_URL:
                assert re.fullmatch(r"\d+\.\d+\.\d+", source["targetRevision"]), name


def test_the_app_deploys_after_everything_it_relies_on():
    waves = {name: wave(application) for name, application in render().items()}

    # The autoscaler reads metrics-server. The stack defines the ServiceMonitor kind.
    assert waves["metrics-server"] < waves["sample-app"]
    assert waves["kube-prometheus-stack"] < waves["observability"] < waves["sample-app"]


def test_the_monitoring_stack_is_applied_by_the_server():
    options = render()["kube-prometheus-stack"]["spec"]["syncPolicy"]["syncOptions"]

    # Its CRDs are too large for the annotation that a client-side apply adds.
    assert "ServerSideApply=true" in options


def test_the_app_is_monitored():
    (source,) = sources(render()["sample-app"])

    assert source["helm"]["valuesObject"]["monitoring"] == {"enabled": True}


def test_the_platform_turns_on_the_demo_endpoints():
    (source,) = sources(render()["sample-app"])

    # The alert demos need them. The app's own chart leaves them off.
    assert source["helm"]["valuesObject"]["demoEndpoints"] == {"enabled": True}


def test_the_app_runs_its_charts_own_version_unless_a_tag_is_given():
    def tag(applications):
        (source,) = sources(applications["sample-app"])
        return source["helm"]["valuesObject"]["image"]["tag"]

    # The app's chart treats an empty tag as "use appVersion".
    assert tag(render()) == ""
    assert tag(render("sampleApp.imageTag=ci")) == "ci"


def test_the_apps_network_is_locked_down():
    (source,) = sources(render()["sample-app"])

    assert source["helm"]["valuesObject"]["networkPolicy"] == {"enabled": True}


def test_the_apps_namespace_only_accepts_restricted_pods():
    application = render()["sample-app"]
    (namespace,) = [m for m in render_all() if m["kind"] == "Namespace"]
    labels = namespace["metadata"]["labels"]

    assert namespace["metadata"]["name"] == application["spec"]["destination"]["namespace"]
    for mode in ("enforce", "warn", "audit"):
        assert labels[f"pod-security.kubernetes.io/{mode}"] == "restricted", mode
    # Only one of them may define the namespace, or the labels could go missing.
    assert "syncOptions" not in application["spec"]["syncPolicy"]


def test_the_clusters_kubernetes_version_is_the_one_that_is_enforced_and_validated_against():
    (namespace,) = [m for m in render_all() if m["kind"] == "Namespace"]
    workflow = yaml.safe_load((ROOT / ".github" / "workflows" / "platform.yml").read_text())
    images = {node["image"] for node in yaml.safe_load((ROOT / "cluster" / "kind.yaml").read_text())["nodes"]}

    (version,) = {re.search(r":v([\d.]+)@", image).group(1) for image in images}
    minor = version.rpartition(".")[0]
    assert namespace["metadata"]["labels"]["pod-security.kubernetes.io/enforce-version"] == f"v{minor}"
    # The version of the schemas that CI validates the manifests against.
    assert workflow["env"]["KUBERNETES_VERSION"] == version
