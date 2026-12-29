# gjg-k8s-gitops-observability

Example Kubernetes GitOps and observability setup. Work in progress.

## Prerequisites

`make up` checks that these are installed before it creates anything. The versions are the ones CI tests with.

- [Docker](https://docs.docker.com/get-started/get-docker/), running
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) v0.33.0
- [kubectl](https://kubernetes.io/docs/tasks/tools/) v1.37.4

You also need `make` and `bash`. The versions that come with macOS are fine.

## Local cluster

```sh
make up      # create a cluster with one control-plane node and two workers
make status  # show its nodes
make down    # remove it
```

The cluster is defined in [`cluster/kind.yaml`](cluster/kind.yaml).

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
