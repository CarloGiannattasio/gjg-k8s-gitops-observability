# Kubernetes platform with GitOps and observability

[![Platform workflow on main](https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability/actions/workflows/platform.yml/badge.svg?branch=main)](https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability/actions/workflows/platform.yml?query=branch%3Amain)

A small Kubernetes platform that starts with one command and runs on your computer for free. Argo CD deploys everything from this repository, and Prometheus and Grafana monitor it. Three commands each cause a problem on purpose, so you can watch its alert arrive.

This is a learning project, not a production setup. The [known limits](#known-limits) say what is missing.

![Grafana dashboard of the sample app with three graphs. The request rate peaks near 400 per second, the error rate of /fail is 100%, and the p95 latency of /slow is just under 1 second.](docs/screenshots/grafana-dashboard.png)

*The app's dashboard during a CI run, after a load test and the demos for errors and slow responses.*

![List of five Applications in Argo CD: kube-prometheus-stack, metrics-server, observability, root and sample-app. All are Healthy and Synced.](docs/screenshots/argocd-applications.png)

*Argo CD during a CI run. It shows the branch `ticket/12-screenshots`, because CI deploys each pull request from its own branch.*

## What it shows

- **GitOps:** one root Application manages all the others and deploys them in a fixed order. Argo CD applies what is in Git, and undoes changes made by hand.
- **Monitoring as code:** the scrape settings, the dashboard and the alert rules are all in Git.
- **Tested alerts:** CI causes each problem and checks that the notification arrives.
- **A locked-down app:** it runs as non-root, only Prometheus can connect to it over the network, and its namespace rejects insecure pods.

## Quickstart

You need these tools. `make up` checks for them before it creates anything, and warns if a version could be a problem. The versions here are the ones CI tests with.

- [Docker](https://docs.docker.com/get-started/get-docker/), running
- [Git](https://git-scm.com/downloads)
- [Helm](https://helm.sh/docs/intro/install/) v4.3.3
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) v0.33.0
- [kubectl](https://kubernetes.io/docs/tasks/tools/) v1.37.4
- `make` and `bash`. The scripts are written to work with the old versions that come with macOS.

In CI, the cluster uses about 3.3 GiB of memory, and the platform takes about 8 GiB of disk space.

```sh
git clone https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability.git
cd gjg-k8s-gitops-observability
make up
```

`make up` creates the cluster and installs Argo CD, which then deploys the rest. In CI, all of it takes about three minutes. `make status` shows how far it is, and it is done when every Application is `Synced` and `Healthy`. The sample app's image is public, so you don't have to build it or log in anywhere.

Then follow the [demo guide](docs/demo-guide.md), which takes about 15 minutes. `make down` removes the cluster.

## Architecture

```mermaid
flowchart TB
    ci[GitHub Actions tests each pull request]
    ci -->|merge if checks pass| git[main branch]
    ci -->|publishes from main| ghcr[Container registry]

    subgraph cluster [kind cluster]
        argocd[Argo CD]
        metrics[metrics-server]
        subgraph monitoring [monitoring namespace]
            prom[Prometheus] -->|metrics| graf[Grafana]
            prom -->|alerts| am[Alertmanager]
            am --> receiver[Alert receiver]
        end
        subgraph app [sample-app namespace]
            api[Sample app]
        end
        argocd -->|deploys| metrics
        argocd -->|deploys| monitoring
        argocd -->|deploys| app
        prom -->|scrapes| api
    end

    git -->|read by| argocd
    ghcr -->|image| api
    am -.->|optional| slack[Slack]
```

`make up` installs Argo CD and gives it one Application, called `root`. Everything else comes from Git. The [reference](docs/reference.md#how-it-is-deployed) explains the order.

## Components

| Component | What it does here | Why it was chosen |
| --- | --- | --- |
| [kind](cluster/kind.yaml) | Runs a cluster in Docker, with one control-plane node and two workers | Free, works the same in CI, and the cluster is a file in Git |
| [Argo CD](bootstrap/argocd-values.yaml) | Keeps the cluster the same as Git | Shows how each application differs from Git, and undoes manual changes |
| [Root Application](apps/templates) | Deploys the other Applications in order | Adding a component means adding a file |
| [metrics-server](apps/templates/metrics-server.yaml) | Reports CPU and memory use | The autoscaler needs it to scale the app on CPU |
| [kube-prometheus-stack](apps/values/kube-prometheus-stack.yaml) | Installs Prometheus, Alertmanager and Grafana | One maintained chart, and each app can bring its own scrape settings and alerts |
| [Alert receiver](charts/observability/files/alert-receiver.py) | Logs each notification | Shows that alerts are delivered, without an account anywhere |
| [Sample app](app) | A FastAPI service with metrics and health checks | Small enough to read, and can fail on demand |
| [GitHub Actions](.github/workflows/platform.yml) | Tests each change, and publishes the app's image | Starts the real platform before a change is merged |

## Trigger an alert

| Command | What it causes | Alert | Arrives after |
| --- | --- | --- | --- |
| `make demo-errors` | Requests that all fail | `SampleAppHighErrorRate` | Less than 2 minutes |
| `make demo-latency` | Requests that take 0.8 seconds | `SampleAppHighLatency` | Less than 2 minutes |
| `make demo-restarts` | Two restarts of one container | `SampleAppRestarting` | About 1 minute |

`make alert-logs` shows the notifications. The [demo guide](docs/demo-guide.md#3-high-error-rate) says what to expect from each one, and what to check first if it were real. Alerts can also go to [Slack](docs/reference.md#send-alerts-to-slack).

## Security

- **Network:** every connection to or from the app's namespace is blocked, except Prometheus reading metrics and the app looking up names.
- **Pods:** the namespace enforces the `restricted` Pod Security level, so it rejects pods that could run as root or that keep privileges they don't need.
- **No secrets in Git:** the passwords for Argo CD and Grafana are generated during setup. The optional Slack webhook comes from an environment variable, or from a GitHub secret in CI.
- **Pinned versions:** charts and tools have exact versions, and GitHub Actions and the base images are pinned by hash.

The [reference](docs/reference.md#what-is-locked-down) has the details.

## How it is tested

For every pull request from a branch in this repository, CI starts the whole platform with the same `make up`. It then checks, among other things, that:

- every Application is Synced and Healthy, and a deleted Deployment comes back
- Prometheus scrapes the app, and Grafana shows its traffic
- the autoscaler adds pods under load, and Argo CD leaves them alone
- each demo sets off only its own alert, and the notification arrives
- unapproved connections and insecure pods are refused
- the `kubectl` commands in the demo guide work as written

The app, the charts and the alert rules also have tests that need no cluster. `main` only accepts pull requests that passed.

## Known limits

This platform is for learning and demos.

**It runs on one computer**

- All three nodes are containers on the same machine, so there is no high availability. Prometheus, Alertmanager, Grafana and Argo CD each run as a single copy.
- Metrics are kept for at most 24 hours, and are lost when the Prometheus pod is replaced.
- The full platform is only tested on Linux with an amd64 processor. On arm64, CI tests the cluster and the app's image, but not the rest. macOS isn't tested.

**Some settings are only for demos**

- The error and latency alerts fire after one minute. In production, that would report many problems that go away by themselves.
- The app's `/fail` and `/slow` endpoints are on. They are off by default in its chart.
- Only the sample app's alerts send notifications. Others are only visible in Alertmanager.

**Some things are less secure than they should be in production**

- There is no ingress and no TLS for the UIs. They are opened with `kubectl port-forward`, and Prometheus and Alertmanager have no login.
- Secrets aren't encrypted in the cluster's database, and there is no external secrets manager.
- metrics-server doesn't verify the nodes' certificates, because kind's nodes sign their own.
- Only the app's namespace enforces a Pod Security level. The monitoring stack has no network policies, so pods in other namespaces can connect to it.

**Some things aren't covered**

- Prometheus doesn't monitor etcd, the scheduler, the controller manager or kube-proxy. kind [doesn't expose their metrics](docs/reference.md#control-plane-targets-that-are-turned-off).
- Argo CD doesn't manage itself. `make up` installs and upgrades it.
- There are no central logs and no tracing.
- Pull requests from forks don't get the full platform test.

## What I learned

- **Setting up Argo CD myself.** I already use Argo CD in production at work, but there it was already in place. Here I ran it on a cluster on my own laptop, from the command line, and it deployed the rest of the platform from Git.
- **How Prometheus and Grafana work together.** Prometheus collects metrics from the app and stores them, and Grafana reads them to draw the dashboards. I had used the Grafana UI before, but this was my first time seeing the Prometheus one.
- **How much runs behind a small app.** Even a demo platform needs many pods for deployment, monitoring and alerting, besides the app itself.
- **Reading an error before changing anything.** My first `make up` failed with `unauthorized` on a public image. The cause was an old Docker login saved on my laptop, not the project. Signing out fixed it.

## More documentation

- [Demo guide](docs/demo-guide.md): a walkthrough of about 15 minutes, with the expected output
- [Reference](docs/reference.md): settings, Slack, the sample app, releases and installing the app with Helm
