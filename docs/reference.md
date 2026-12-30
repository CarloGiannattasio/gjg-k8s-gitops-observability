# Reference

How each part works and how to change it. To see the platform in action, follow the [demo guide](demo-guide.md) instead.

- [Commands](#commands)
- [Settings](#settings)
- [How it is deployed](#how-it-is-deployed)
- [Monitoring](#monitoring)
- [Send alerts to Slack](#send-alerts-to-slack)
- [What is locked down](#what-is-locked-down)
- [Sample app](#sample-app)
- [Install the app with Helm](#install-the-app-with-helm)
- [Replace the screenshots](#replace-the-screenshots)

## Commands

| Command | What it does |
| --- | --- |
| `make up` | Creates the cluster, installs Argo CD and starts the deployment. It is safe to run again. |
| `make status` | Shows the nodes, and whether each Application is synced and healthy |
| `make down` | Removes everything |
| `make cluster` | Creates only the cluster, without Argo CD |
| `make demo-errors`, `make demo-latency`, `make demo-restarts` | Each sets off [one alert](demo-guide.md#3-high-error-rate) |
| `make alert-logs` | Follows the notifications |

These open the UIs. Each one runs until you press Ctrl+C.

| Command | Address | Login |
| --- | --- | --- |
| `make argocd-ui` | <http://localhost:8080> | `admin`, with the password from `make argocd-password` |
| `make grafana-ui` | <http://localhost:3000/d/sample-app> | `admin`, with the password from `make grafana-password` |
| `make prometheus-ui` | <http://localhost:9090> | None |
| `make alertmanager-ui` | <http://localhost:9093> | None |

Argo CD generates its password when it is installed. The first `make up` generates Grafana's, and later runs keep it. Neither is stored in Git.

## Settings

All are optional. Pass `BRANCH` and `IMAGE_TAG` every time you run `make up`, because leaving one out goes back to its default.

| Setting | Default | Purpose |
| --- | --- | --- |
| `BRANCH` | The branch you have checked out | Which branch to deploy. It has to be on GitHub. |
| `IMAGE_TAG` | `appVersion` in [`Chart.yaml`](../charts/sample-app/Chart.yaml) | Which version of the sample app to run |
| `SLACK_WEBHOOK_URL` | What the last run used, or no Slack | Where to [send alerts in Slack](#send-alerts-to-slack). It is a password, so set it in the environment and not after `make up`. |

```sh
make up BRANCH=main
```

Argo CD reads this repository from GitHub, not from your computer. `make up` stops if the branch isn't there, and warns you if your latest commit differs from the one on GitHub.

### Test a local image

The cluster can't see the images on your computer, so copy yours to it before Argo CD deploys the app:

```sh
docker build --tag ghcr.io/carlogiannattasio/sample-app:dev app
make cluster
kind load docker-image ghcr.io/carlogiannattasio/sample-app:dev --name gitops-platform
make up IMAGE_TAG=dev
```

CI does the same for every pull request.

## How it is deployed

`make up` applies one Argo CD Application, called `root`. It renders the small Helm chart in [`apps/`](../apps/), and each file in [`apps/templates/`](../apps/templates/) is another Application. The sample app's file also defines its namespace.

| Application | Wave | Purpose |
| --- | --- | --- |
| `metrics-server` | 0 | Reports CPU and memory use, which the autoscaler needs |
| `kube-prometheus-stack` | 0 | Prometheus, Alertmanager and Grafana, in the `monitoring` namespace |
| `observability` | 1 | The Grafana dashboard for the sample app, and a receiver that logs its alerts |
| `sample-app` | 2 | The app in this repository and its alerts, in the `sample-app` namespace |

Lower waves go first, and each one has to be healthy before the next starts. Argo CD applies new commits by itself, removes what is no longer in Git, and undoes changes made directly to the cluster.

To add an Application, add a file to `apps/templates/`. The tests in [`tests/test_apps_chart.py`](../tests/test_apps_chart.py) check the settings that every Application needs.

The cluster itself is defined in [`cluster/kind.yaml`](../cluster/kind.yaml).

## Monitoring

Prometheus finds what to scrape through ServiceMonitors, and uses those from every namespace. The sample app's chart brings its own, so its scrape settings and alert rules aren't part of the monitoring stack.

- **Settings:** [`apps/values/kube-prometheus-stack.yaml`](../apps/values/kube-prometheus-stack.yaml)
- **Dashboards:** each JSON file in [`charts/observability/dashboards`](../charts/observability/dashboards) becomes a Grafana dashboard. Grafana doesn't save changes made in the browser, so edit the file instead.
- **Storage:** metrics are kept for 24 hours or up to 1 GB, and are lost when the Prometheus pod is replaced.

The sample app's dashboard shows three things for each route:

| Panel | Meaning |
| --- | --- |
| Request rate | Requests per second |
| Error rate | Share of requests that ended in a 5xx. It reads 0 when there is traffic without errors, and is empty when there is no traffic. |
| p95 latency | 95% of requests were at least this fast |

### Alert rules

The sample app has three alerts, defined in [its chart](../charts/sample-app/templates/prometheusrule.yaml).

| Alert | Fires when | Severity |
| --- | --- | --- |
| `SampleAppHighErrorRate` | More than 5% of requests have failed for 1 minute | critical |
| `SampleAppHighLatency` | p95 latency has been above 500 ms for 1 minute | warning |
| `SampleAppRestarting` | A container has restarted at least twice within 10 minutes | warning |

The error and latency alerts ignore anything below 1 request per second, where a single failure would be a large share of the traffic.

**These timings are for demos.** One minute would report many problems that go away by themselves. [`values.yaml`](../charts/sample-app/values.yaml) suggests durations for production, under `monitoring.alerts`. How long Alertmanager waits before it notifies is set in [`apps/values/kube-prometheus-stack.yaml`](../apps/values/kube-prometheus-stack.yaml).

**How an alert reaches the log:** Prometheus fires it, and Alertmanager sends every alert with the label `app: sample-app` to a small [receiver](../charts/observability/files/alert-receiver.py) in the cluster. No account is needed for this.

CI runs all three demos, and checks both the notification and the Slack message. It also tests the rules with [promtool](https://prometheus.io/docs/prometheus/latest/configuration/unit_testing_rules/), including cases where they have to stay quiet, in [`tests/alert_rules.yaml`](../tests/alert_rules.yaml).

### Alerts you can expect

`Watchdog` always fires, to show that alerts get from Prometheus to Alertmanager. CI checks that nothing else is active once the platform has started, before it runs the demos.

Heavy load on the sample app can add `CPUThrottlingHigh` and `KubeHpaMaxedOut`, because the app reaches its CPU limit and its maximum number of pods. `InfoInhibitor` appears next to low-severity alerts like these, and is only used to silence them.

### Control-plane targets that are turned off

Prometheus doesn't scrape etcd, the scheduler, the controller manager or kube-proxy. kind runs them with their metrics on `127.0.0.1` inside the node, where a pod can't reach them. If they were left on, they would always be reported as down, and those false alarms could hide a real one. The API server, the kubelets and CoreDNS are still scraped.

On a cluster you run yourself, you could make these components listen on the node's address and turn the targets back on. Managed services usually don't give you access to them.

## Send alerts to Slack

Every alert of the sample app also goes to Slack, with its name, severity and summary, and whether it is firing or resolved. This is optional. Without a webhook, those messages go to the in-cluster receiver.

1. [Create a Slack app](https://api.slack.com/apps) from scratch, in your workspace.
2. Under **Incoming Webhooks**, turn them on, choose **Add New Webhook to Workspace** and pick a channel.
3. Copy the webhook URL. Anyone who has it can post to that channel, so treat it like a password.
4. Give it to `make up`. `read` waits for you to paste the URL and press Enter. It doesn't show it, and keeps it out of your shell history.

```sh
read -rs SLACK_WEBHOOK_URL
export SLACK_WEBHOOK_URL
make up
unset SLACK_WEBHOOK_URL
```

What `make up` does with it:

| `SLACK_WEBHOOK_URL` | Result |
| --- | --- |
| A webhook URL | Stores it, and replaces the one from an earlier run |
| Not set, or empty | Keeps what is there. In a new cluster, messages go to the in-cluster receiver. |
| `off` | Removes the webhook. Messages go to the in-cluster receiver again. |
| Anything else | Stops before changing anything, without showing the value |

To remove the webhook, run `SLACK_WEBHOOK_URL=off make up`. This doesn't cancel it in Slack. If it has leaked, delete it in the Slack app's settings.

A change takes effect within two minutes, without a restart. `make up` stores the URL in a Kubernetes Secret, Kubernetes updates the file that Alertmanager sees, and Alertmanager reads that file for each message. The URL isn't in Git, in the logs or in the configuration that the Alertmanager UI shows. It is readable for anyone with access to the cluster's Secrets.

**In CI:** save the webhook as a repository secret. This command asks for the value, so it stays out of your shell history too:

```sh
gh secret set SLACK_WEBHOOK_URL
```

Only the Platform workflow uses it, on `main` and when you start it by hand. Such a run sends five messages: three alerts that fire and two that are resolved. Pull requests, and repositories without the secret, use the in-cluster receiver.

If Slack doesn't accept a message, a run that you start by hand fails. On `main`, it is only a warning, because a problem with Slack shouldn't hold up a release. If the secret doesn't look like a webhook, `main` warns too, and uses the in-cluster receiver.

## What is locked down

Two things protect the `sample-app` namespace:

- **Network:** every connection to or from its pods is blocked, except the ones below. The policies are in [the app's chart](../charts/sample-app/templates/networkpolicy.yaml).
- **Pods:** the namespace has the [restricted](https://kubernetes.io/docs/concepts/security/pod-security-standards/#restricted) Pod Security level. A pod that could run as root, or that keeps privileges it doesn't need, is rejected. The level is set [in Git](../apps/templates/sample-app.yaml), and Argo CD puts it back if someone removes it.

| From | To | Port |
| --- | --- | --- |
| Prometheus, in `monitoring` | The app | 8000 |
| The app | Cluster DNS, in `kube-system` | 53, UDP and TCP |

The app doesn't look up any names yet. DNS is allowed because its first dependency would need it.

Policies don't apply to the health checks, to requests inside a pod, or to `kubectl port-forward`. Anyone who may use `kubectl port-forward` in the namespace can therefore still reach the app.

The [demo guide](demo-guide.md#6-security) shows both. CI also shows that the policies are what blocks a connection: the [same pods get through](../scripts/check-chart-network.sh) when the policies are off.

## Sample app

A small FastAPI service in [`app/`](../app/) that reports its own metrics. It listens on port 8000.

| Path | Purpose |
| --- | --- |
| `/healthz` | Liveness check |
| `/readyz` | Readiness check |
| `/metrics` | Metrics in Prometheus format |
| `/items/{item_id}` | Example endpoint. The ID must be a whole number. |
| `/fail` | Returns a 500. Needs `DEMO_ENDPOINTS=true`, otherwise 404. |
| `/slow` | Takes 0.8 seconds. Needs `DEMO_ENDPOINTS=true`, otherwise 404. |

The last two are off in the chart, and only [this platform](../apps/templates/sample-app.yaml) turns them on, for the alert demos. That is acceptable because the cluster runs on one computer, has no real users, and can't be reached from outside.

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

To change a dependency, edit the `.in` file, then regenerate the pinned lists with [uv](https://docs.astral.sh/uv/). The first line of each list has its command. The tools in the main folder and in `scripts/` work the same way. For the app:

```sh
uv pip compile --universal --python-version 3.14 --generate-hashes requirements.in -o requirements.txt
uv pip compile --universal --python-version 3.14 --generate-hashes requirements-dev.in -o requirements-dev.txt
```

### Release a new version

The version is `appVersion` in [`Chart.yaml`](../charts/sample-app/Chart.yaml), and is set nowhere else. To release one:

1. Raise `appVersion` in a pull request, for example from `0.1.0` to `0.2.0`. CI builds the image and tests publishing, but doesn't publish it.
2. Merge it into `main`. Once every check has passed there, CI publishes `ghcr.io/carlogiannattasio/sample-app:0.2.0` for amd64 and arm64.

A published version is never overwritten. If you change the app without raising `appVersion`, the pull request shows a warning. CI still passes on `main`, but it says that the version already exists and publishes nothing. There is no `latest` tag, so a version always means the same image.

The first release creates the package, and GitHub makes new packages private. The maintainer has to make it public once, in the package's settings. Until then, pulling it without a login is refused.

[`scripts/publish-image.sh`](../scripts/publish-image.sh) does the publishing, and [`scripts/check-publish.sh`](../scripts/check-publish.sh) tests it against a temporary registry.

### Test the quickstart

The [Quickstart workflow](../.github/workflows/quickstart.yml) runs the commands from the [README](../README.md#quickstart) on a new GitHub runner, without a registry login. It shows that the published image is public and that a visitor can start the platform. It only runs when someone starts it:

```sh
gh workflow run quickstart.yml --ref main
```

## Install the app with Helm

The chart in [`charts/sample-app`](../charts/sample-app) installs the app on any Kubernetes cluster. CI tests it with [Helm](https://helm.sh/docs/intro/install/) v4.3.3.

```sh
helm install sample-app charts/sample-app
```

By default, this runs the version in `Chart.yaml`, which has to be [released](#release-a-new-version) first.

| Value | Default | Purpose |
| --- | --- | --- |
| `image.tag` | `appVersion` in `Chart.yaml` | Which version to run |
| `autoscaling.enabled` | `true` | Scales between 2 and 5 pods on CPU use. Needs metrics-server. |
| `replicaCount` | `2` | Number of pods when autoscaling is off |
| `demoEndpoints.enabled` | `false` | Adds `/fail` and `/slow` |
| `monitoring.enabled` | `false` | Adds a ServiceMonitor and the alerts. Needs the Prometheus Operator. |
| `networkPolicy.enabled` | `false` | Blocks everything in the release's namespace except Prometheus and DNS, so the app's users too |

[`values.yaml`](../charts/sample-app/values.yaml) has the rest.

Test the rendered manifests, with Helm and the `promtool` from [Prometheus](https://prometheus.io/download/) v3.17.0 installed:

```sh
python -m pip install --require-hashes -r requirements-dev.txt
python -m pytest tests
```

## Replace the screenshots

CI takes the pictures in [`docs/screenshots`](screenshots) from the running platform, with [`take-screenshots.sh`](../scripts/take-screenshots.sh). To replace them, download `screenshots` from a workflow run and commit the files unchanged.
