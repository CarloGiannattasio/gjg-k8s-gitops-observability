#!/usr/bin/env bash
# Checks that the autoscaler reads CPU use, adds pods under load, and that Argo
# CD leaves those pods alone.
cd "$(dirname "$0")/.."
source scripts/lib.sh

autoscaler() {
  kubectl get hpa sample-app --namespace sample-app --output "jsonpath={$1}"
}

replicas() {
  kubectl get deployment sample-app --namespace sample-app --output jsonpath='{.spec.replicas}'
}

reads_cpu() {
  [ -n "$(autoscaler '.status.currentMetrics[0].resource.current.averageUtilization')" ]
}

follows_autoscaler() {
  local count
  count="$(replicas)"
  [ "$count" -gt "$minimum" ] && [ "$count" = "$(autoscaler .status.desiredReplicas)" ]
}

refreshed() {
  # Argo CD removes the annotation once it has compared the app with Git again.
  local requested
  requested="$(application sample-app '.metadata.annotations.argocd\.argoproj\.io/refresh')" || return 1
  [ -z "$requested" ]
}

wait_for 180 "the autoscaler reads CPU use" reads_cpu
kubectl get hpa sample-app --namespace sample-app

minimum="$(autoscaler .spec.minReplicas)"
last_sync="$(application sample-app .status.operationState.finishedAt)"

# Real requests, sent from inside one of the app's own pods. That needs no extra
# pod, and no network access that a policy might later block.
echo "Sending requests for two minutes..."
kubectl exec deployment/sample-app --namespace sample-app -- python -c '
import time
from urllib.request import urlopen

end = time.monotonic() + 120
while time.monotonic() < end:
    urlopen("http://localhost:8000/items/1", timeout=10).read()
' &
load=$!

wait_for 180 "the autoscaler adds pods" follows_autoscaler
kubectl get hpa sample-app --namespace sample-app

# Make Argo CD compare the app with Git now, not at its next regular check.
kubectl annotate application sample-app --namespace argocd argocd.argoproj.io/refresh=hard
wait_for 60 "Argo CD compares the app with Git again" refreshed

# Self-heal acts within seconds of finding a difference, so 30 seconds is enough
# to see it. The autoscaler itself waits five minutes before removing pods.
for _ in 1 2 3 4 5 6; do
  sync="$(application sample-app .status.sync.status)"
  count="$(replicas)"
  echo "Application: $sync, replicas: $count"
  [ "$sync" = Synced ] || fail "Argo CD sees the autoscaler's change as drift"
  [ "$count" -gt "$minimum" ] || fail "The replica count went back to the minimum"
  sleep 5
done

wait_for 60 "the replica count is still the autoscaler's choice" follows_autoscaler
if [ "$(application sample-app .status.operationState.finishedAt)" != "$last_sync" ]; then
  fail "Argo CD synced the app again after it was scaled"
fi
echo "OK: Argo CD didn't sync the app again"

wait "$load" || fail "Some of the requests failed"
wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
