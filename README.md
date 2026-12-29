# gjg-k8s-gitops-observability

Example Kubernetes GitOps and observability setup. Work in progress.

## Prerequisites

`make up` checks that these are installed before it creates anything. The versions are the ones CI tests with.

- [Docker](https://docs.docker.com/get-started/get-docker/), running
- [Git](https://git-scm.com/downloads)
- [Helm](https://helm.sh/docs/intro/install/) v4.3.3
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) v0.33.0
- [kubectl](https://kubernetes.io/docs/tasks/tools/) v1.37.4

You also need `make` and `bash`. The versions that come with macOS are fine.

## Start the platform

```sh
make up      # create the cluster, install Argo CD and deploy the platform
make status  # show the nodes, and whether each application is synced and healthy
make down    # remove everything
```

`make up` returns once Argo CD is running. Argo CD then deploys the rest, which takes a few more minutes. It is safe to run `make up` again.

The sample app's image isn't published yet, so for now its pods can't start unless you [build it yourself](#test-a-local-image).

### Open Argo CD

```sh
make argocd-ui        # serves http://localhost:8080 until you press Ctrl+C
make argocd-password  # prints the password for the user "admin"
```

Argo CD generates the password when it is installed. It isn't stored in Git.

### Settings

Both are optional. Pass them every time you run `make up`, because leaving one out goes back to its default.

| Setting | Default | Purpose |
| --- | --- | --- |
| `BRANCH` | The branch you have checked out | Which branch to deploy. It has to be on GitHub. |
| `IMAGE_TAG` | `appVersion` in [`Chart.yaml`](charts/sample-app/Chart.yaml) | Which version of the sample app to run |

```sh
make up BRANCH=main
```

Argo CD reads this repository from GitHub, not from your computer. `make up` stops if the branch isn't there, and warns you if your latest commit differs from the one on GitHub.

### Test a local image

The cluster can't see the images on your computer, so copy yours to it before Argo CD deploys the app:

```sh
docker build --tag ghcr.io/carlogiannattasio/sample-app:dev app
make cluster  # only the cluster, without Argo CD
kind load docker-image ghcr.io/carlogiannattasio/sample-app:dev --name gitops-platform
make up IMAGE_TAG=dev
```

CI does the same for every pull request.

## How it is deployed

`make up` applies one Argo CD Application, called `root`. It renders the small Helm chart in [`apps/`](apps/), and each file in [`apps/templates/`](apps/templates/) is another Application.

| Application | Wave | Purpose |
| --- | --- | --- |
| `metrics-server` | 0 | Reports CPU and memory use, which the autoscaler needs |
| `sample-app` | 2 | The app in this repository, in the `sample-app` namespace |

Lower waves go first, and each one has to be healthy before the next starts. Argo CD applies new commits by itself, removes what is no longer in Git, and undoes changes made directly to the cluster.

To add an Application, add a file to `apps/templates/`. The tests in [`tests/test_apps_chart.py`](tests/test_apps_chart.py) check the settings that every Application needs.

The cluster itself is defined in [`cluster/kind.yaml`](cluster/kind.yaml).

## Sample app

A small FastAPI service in [`app/`](app/) that reports its own metrics. It listens on port 8000.

| Path | Purpose |
| --- | --- |
| `/healthz` | Liveness check |
| `/readyz` | Readiness check |
| `/metrics` | Metrics in Prometheus format |
| `/items/{item_id}` | Example endpoint. The ID must be a whole number. |
| `/fail` | Returns a 500. Needs `DEMO_ENDPOINTS=true`, otherwise 404. |
| `/slow` | Takes one second. Needs `DEMO_ENDPOINTS=true`, otherwise 404. |

| Metric | Type | Labels |
| --- | --- | --- |
| `http_requests_total` | counter | `method`, `route`, `status` |
| `http_request_errors_total` | counter, 5xx only | `method`, `route` |
| `http_request_duration_seconds` | histogram | `method`, `route` |

Health and metrics requests aren't counted.

Run the tests with Python 3.14, the version the image uses:

```sh
cd app
python -m pip install --require-hashes -r requirements-dev.txt
python -m pytest
```

To change a dependency, edit the `.in` file, then regenerate the pinned lists with [uv](https://docs.astral.sh/uv/):

```sh
uv pip compile --universal --python-version 3.14 --generate-hashes requirements.in -o requirements.txt
uv pip compile --universal --python-version 3.14 --generate-hashes requirements-dev.in -o requirements-dev.txt
```

## Install the app with Helm

The chart in [`charts/sample-app`](charts/sample-app) installs the app on any Kubernetes cluster. CI tests it with [Helm](https://helm.sh/docs/intro/install/) v4.3.3.

```sh
helm install sample-app charts/sample-app
```

The default image isn't published yet, so for now this works only with an image you have built and loaded into the cluster.

| Value | Default | Purpose |
| --- | --- | --- |
| `image.tag` | `appVersion` in `Chart.yaml` | Which version to run |
| `autoscaling.enabled` | `true` | Scales between 2 and 5 pods on CPU use. Needs metrics-server. |
| `replicaCount` | `2` | Number of pods when autoscaling is off |
| `demoEndpoints.enabled` | `false` | Adds `/fail` and `/slow` |
| `monitoring.enabled` | `false` | Adds a ServiceMonitor. Needs the Prometheus Operator. |

[`values.yaml`](charts/sample-app/values.yaml) has the rest.

Test the rendered manifests, with Helm installed:

```sh
python -m pip install -r requirements-dev.txt
python -m pytest tests
```
