# Demo guide

A walkthrough of the running platform. It takes about 15 minutes, once the platform is up.

| Part | Shows | Time |
| --- | --- | --- |
| [1. GitOps](#1-gitops) | Argo CD keeps the cluster the same as Git | 3 minutes |
| [2. Monitoring](#2-monitoring) | Metrics, dashboard and alerts come from Git too | 2 minutes |
| [3. High error rate](#3-high-error-rate) | An alert, from the first failed request to the notification | 3 minutes |
| [4. High latency](#4-high-latency) | An alert on the slowest requests | 3 minutes |
| [5. Restarts](#5-restarts) | Kubernetes repairs a pod, and an alert still reports it | 2 minutes |
| [6. Security](#6-security) | An insecure pod and an unapproved connection are refused | 2 minutes |

The output and the times below come from CI runs on GitHub's Linux runners. Names of pods, times and percentages will differ. CI runs every command on this page.

## Before you start

Start the platform with the [quickstart](../README.md#quickstart). From an empty computer to a running platform takes about three minutes in CI, and longer if your connection is slower. Check it with:

```sh
make status
```

Wait until every Application is `Synced` and `Healthy`:

```text
NAME                    SYNC STATUS   HEALTH STATUS
kube-prometheus-stack   Synced        Healthy
metrics-server          Synced        Healthy
observability           Synced        Healthy
root                    Synced        Healthy
sample-app              Synced        Healthy
```

You need four terminals, all in the repository's folder: one for commands, and three for commands that keep running. The `kubectl` commands below act on the cluster that `kubectl` points at, so select this one:

```sh
kubectl config use-context kind-gitops-platform
```

## 1. GitOps

Print the password for Argo CD:

```sh
make argocd-password
```

Then open its UI in the second terminal. It runs until you press Ctrl+C.

```sh
make argocd-ui
```

Log in at <http://localhost:8080> as `admin`, and open the Application called `root`. It has deployed the other four Applications and the app's namespace:

![Argo CD's tree view. The root Application points to the sample-app namespace and to four Applications: kube-prometheus-stack, metrics-server, observability and sample-app. All are healthy and synced.](screenshots/argocd-root.png)

*From a CI run.*

Now make a change that isn't in Git. Open the `sample-app` Application in the browser, and delete its Deployment in the first terminal:

```sh
kubectl delete deployment sample-app --namespace sample-app
```

The Application turns `OutOfSync` for a moment, and Argo CD creates the Deployment again within a few seconds. Look at its age:

```sh
kubectl get deployment sample-app --namespace sample-app
```

```text
NAME         READY   UP-TO-DATE   AVAILABLE   AGE
sample-app   1/1     1            1           5s
```

It starts with one pod, because the manifest in Git doesn't say how many there should be. That is up to the autoscaler, which adds the second one. In CI, both were running after about 20 seconds.

**What this demonstrates:** Git decides what runs. A change made by hand doesn't last, so the way to change the platform is a commit.

## 2. Monitoring

Print the password for Grafana:

```sh
make grafana-password
```

In the second terminal, stop the Argo CD UI with Ctrl+C and open Grafana instead:

```sh
make grafana-ui
```

Log in as `admin` at <http://localhost:3000/d/sample-app>. The three graphs are empty, because the app has had no requests yet. Health checks and Prometheus's own requests aren't counted. To see the alerts themselves, open Prometheus in the third terminal:

```sh
make prometheus-ui
```

At <http://localhost:9090/alerts>, find the three alerts that start with `SampleApp`. They are inactive. `Watchdog` [always fires](reference.md#alerts-you-can-expect), and in CI it is the only one at this point. Keep both pages open for the next parts.

**What this demonstrates:** nobody set up this dashboard or these alerts by hand. The app's chart brings its own scrape settings and alert rules, so they arrive together with the app.

## 3. High error rate

Follow the notifications in the fourth terminal:

```sh
make alert-logs
```

It starts with `Waiting for alerts on port 8080`. Now send requests that fail, in the first terminal:

```sh
make demo-errors
```

The command takes two and a half minutes. If you press Ctrl+C, the requests carry on inside the pods until that time is up. In the first minute after the platform has started, or after the app got new pods, the alert takes longer, because Prometheus has to find the pods first.

| After about | What happens |
| --- | --- |
| 35 seconds | The alert is pending: the error rate is above 5%, but not yet for a whole minute |
| 1 minute 35 seconds | The alert fires in Prometheus |
| 1 minute 45 seconds | The notification arrives |
| 2 minutes 30 seconds | The requests stop |
| 3 minutes 45 seconds | A second notification says that it is resolved |

**In Grafana:** `/fail` appears in the graphs, with an error rate of 100%.

**In the alert log:** two lines for each notification, in either order. The one with `SLACK` is the message that would go to [Slack](reference.md#send-alerts-to-slack), and is missing if you have set that up. The long line is cut off here:

```text
2026-12-29T23:35:08Z SLACK FIRING: SampleAppHighErrorRate | Severity: critical | 100% of requests to sample-app are failing (firing)
2026-12-29T23:35:08Z FIRING SampleAppHighErrorRate severity=critical namespace=sample-app: 100% of requests to sample-app are failing. ...
```

The same lines with `RESOLVED` follow later. Their percentage is the last one measured while the alert was firing, not the current one. You don't have to wait for them before the next part.

**If it were real,** an engineer would first check on the dashboard which route fails and when that started. If it started with a deployment, reverting that commit in Git is the quickest way back. Otherwise, the app's log is the next place to look:

```sh
kubectl logs --namespace sample-app --selector app.kubernetes.io/name=sample-app --prefix --tail=20
```

While the demo runs, it shows lines like this one:

```text
[pod/sample-app-5978d846f9-djtjq/sample-app] INFO:     127.0.0.1:55784 - "GET /fail HTTP/1.1" 500 Internal Server Error
```

**What this demonstrates:** the whole path of an alert. The app counts its errors, Prometheus compares the rate with a rule from Git, and Alertmanager sends the notification.

## 4. High latency

```sh
make demo-latency
```

This also takes two and a half minutes, and the times are the same as in part 3. Each request to `/slow` takes 0.8 seconds, and the alert fires above 0.5.

**In Grafana:** the p95 latency of `/slow` is just under 1 second, and its error rate is 0%.

**In the alert log:**

```text
2026-12-29T23:37:38Z SLACK FIRING: SampleAppHighLatency | Severity: warning | The p95 latency of sample-app is 975ms (firing)
2026-12-29T23:37:38Z FIRING SampleAppHighLatency severity=warning namespace=sample-app: The p95 latency of sample-app is 975ms. ...
```

It says 975 ms, although the requests take 800. Prometheus only knows that they took between 500 ms and 1 second, the limits of their histogram bucket, and estimates the p95 within that range.

**If it were real,** an engineer would first check whether one route is slow or all of them. One slow route points to its own code or to something it calls. If all of them are slow, the app may be out of CPU, so see whether it has reached its maximum number of pods:

```sh
kubectl get hpa sample-app --namespace sample-app
```

```text
NAME         REFERENCE               TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
sample-app   Deployment/sample-app   cpu: 5%/70%   2         5         2          6m45s
```

Here it runs 2 of at most 5 pods and uses little CPU, so that isn't the cause.

**What this demonstrates:** users can have a problem without a single error. The p95 shows what the slowest 5% of requests are like, which an average can hide.

## 5. Restarts

```sh
make demo-restarts
```

This stops the app in one pod twice, and Kubernetes starts it again each time. It takes about 20 seconds, and the alert arrives within about a minute of starting it. If you run it again soon, it takes longer, because Kubernetes waits longer before each restart.

**In the alert log:**

```text
2026-12-29T23:39:08Z FIRING SampleAppRestarting severity=warning namespace=sample-app: Pod sample-app-5c5f99896f-rbwx6 has restarted 2 times in 10m. ...
2026-12-29T23:39:08Z SLACK FIRING: SampleAppRestarting | Severity: warning | Pod sample-app-5c5f99896f-rbwx6 has restarted 2 times in 10m (firing)
```

The dashboard doesn't show restarts, but `kubectl` does:

```sh
kubectl get pods --namespace sample-app
```

```text
NAME                          READY   STATUS    RESTARTS      AGE
sample-app-5978d846f9-djtjq   1/1     Running   2 (58s ago)   8m7s
sample-app-5978d846f9-lmdbs   1/1     Running   0             8m7s
```

The alert is resolved once the restarts are more than 10 minutes old. More restarts before that don't send another notification.

**If it were real,** an engineer would first check why the container stopped:

```sh
kubectl describe pods --namespace sample-app
```

Look for `Last State` in the pod that restarted:

```text
    Last State:     Terminated
      Reason:       Completed
      Exit Code:    0
```

Here the app stopped cleanly, because the demo asked it to. `OOMKilled` would mean that it ran out of memory, and another exit code usually means that it crashed. The last output before a crash is in the log of the previous container.

**What this demonstrates:** Kubernetes repairs a stopped container by itself, so nobody might notice. The alert is there because a service that keeps restarting still has a problem.

## 6. Security

**An insecure pod.** This pod doesn't say that it runs as non-root or gives up its privileges. Kubernetes rejects it before it downloads the image:

```sh
kubectl run insecure --namespace sample-app --image=busybox:1.37.0
```

```text
Error from server (Forbidden): pods "insecure" is forbidden: violates PodSecurity "restricted:v1.37": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

The parts in brackets say which setting is missing. They are cut off here.

**An unapproved connection.** These are the rules for the app's network:

```sh
kubectl get networkpolicies --namespace sample-app
```

```text
NAME                          POD-SELECTOR                                                              AGE
sample-app-allow-dns          app.kubernetes.io/instance=sample-app,app.kubernetes.io/name=sample-app   8m7s
sample-app-allow-prometheus   app.kubernetes.io/instance=sample-app,app.kubernetes.io/name=sample-app   8m7s
sample-app-deny-all           <none>                                                                    8m7s
```

`sample-app-deny-all` covers every pod in the namespace and allows nothing. The other two add what is allowed.

The first request below goes to Grafana, to show that the alert receiver's pod can connect to other pods. The second one goes to the app:

```sh
kubectl exec deployment/alert-receiver --namespace monitoring -- python -c 'from urllib.request import urlopen; print(urlopen("http://kube-prometheus-stack-grafana/api/health", timeout=3).status)'
```

```sh
kubectl exec deployment/alert-receiver --namespace monitoring -- python -c 'from urllib.request import urlopen; print(urlopen("http://sample-app.sample-app.svc/healthz", timeout=3).status)'
```

The first prints `200`. The second gets no answer, and after 3 seconds it prints a long Python error that ends with:

```text
urllib.error.URLError: <urlopen error timed out>
command terminated with exit code 1
```

The alert receiver runs in the same namespace as Prometheus, but only Prometheus may connect to the app.

**What this demonstrates:** two separate protections. One limits what a pod may do, and the other limits who may talk to it. The [reference](reference.md#what-is-locked-down) lists what is allowed.

## Clean up

Stop the commands in the other terminals with Ctrl+C, then remove the cluster and everything in it:

```sh
make down
```

```text
Deleting cluster "gitops-platform" ...
Deleted nodes: ["gitops-platform-worker" "gitops-platform-control-plane" "gitops-platform-worker2"]
```

## If something doesn't work

- **The app's pods report `ImagePullBackOff`:** that version of the image isn't on the [package page](https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability/pkgs/container/sample-app) yet, for example because it is new on your branch. You can [build it yourself](reference.md#test-a-local-image) instead.
- **A UI doesn't open because its port is in use:** stop the program that uses it. The UIs need ports 8080, 3000, 9090 and 9093.
- **An Application doesn't become healthy:** open it in Argo CD to see which resource is the problem and why.
- **Pods stay `Pending`, or nodes stop being `Ready`:** Docker may be out of memory or disk space. The [quickstart](../README.md#quickstart) says how much the platform uses. Docker Desktop has its own limits, in its settings.
- **You want to start over:** run `make down`, and then `make up`.
