#!/usr/bin/env bash
# Runs the kubectl commands in docs/demo-guide.md exactly as they are written there, and
# checks what the guide says about them. Fails if the guide has a command that isn't in
# the lists below, so none of them goes untested.
#
# Run it after check-alerts.sh, because the guide looks at the restarts it causes.
cd "$(dirname "$0")/.."
source scripts/lib.sh

# The other checks run these with the same names, except for "make down", which the
# "cluster" job runs.
make_commands=(
  "make status"
  "make argocd-password"
  "make argocd-ui"
  "make grafana-password"
  "make grafana-ui"
  "make prometheus-ui"
  "make alert-logs"
  "make demo-errors"
  "make demo-latency"
  "make demo-restarts"
  "make down"
)

use_context="kubectl config use-context kind-gitops-platform"
delete_deployment="kubectl delete deployment sample-app --namespace sample-app"
get_deployment="kubectl get deployment sample-app --namespace sample-app"
get_logs="kubectl logs --namespace sample-app --selector app.kubernetes.io/name=sample-app --prefix --tail=20"
get_autoscaler="kubectl get hpa sample-app --namespace sample-app"
get_pods="kubectl get pods --namespace sample-app"
describe_pods="kubectl describe pods --namespace sample-app"
run_insecure="kubectl run insecure --namespace sample-app --image=busybox:1.37.0"
get_policies="kubectl get networkpolicies --namespace sample-app"
# From a pod that is already there, so there is no extra image to download.
request='kubectl exec deployment/alert-receiver --namespace monitoring -- python -c '
connect_to_app="$request"\''from urllib.request import urlopen; print(urlopen("http://sample-app.sample-app.svc/healthz", timeout=3).status)'\'
connect_to_grafana="$request"\''from urllib.request import urlopen; print(urlopen("http://kube-prometheus-stack-grafana/api/health", timeout=3).status)'\'

# Usage: documented COMMAND
# Runs it in a new shell, so that it uses the real kubectl and not the function in lib.sh.
documented() {
  echo "\$ $1" >&2
  bash -c "$1" 2>&1 | tee /dev/stderr
}

# Usage: expect_text TEXT OUTPUT
expect_text() {
  grep --quiet --fixed-strings -- "$1" <<<"$2" || fail "The output doesn't contain: $1"
}

deployment_is_back() {
  local output
  output="$(documented "$get_deployment")" || return 1
  # The autoscaler adds the second pod.
  grep --quiet " 2/2 " <<<"$output"
}

diff <(sed -n '/^```sh$/,/^```$/p' docs/demo-guide.md | grep -v '^```' | sort --unique) \
  <(printf '%s\n' "${make_commands[@]}" "$use_context" "$delete_deployment" "$get_deployment" \
    "$get_logs" "$get_autoscaler" "$get_pods" "$describe_pods" "$run_insecure" "$get_policies" \
    "$connect_to_app" "$connect_to_grafana" | sort --unique) ||
  fail "The commands in the demo guide (<) aren't the ones that are tested (>)"
echo "OK: every command in the guide is tested"

documented "$use_context" >/dev/null

echo "--- Alerts"
# The demo's own requests are too long ago to be in the last lines of the log.
kubectl exec deployment/sample-app --namespace sample-app -- python -c '
from urllib.error import HTTPError
from urllib.request import urlopen

try:
    urlopen("http://localhost:8000/fail", timeout=10)
except HTTPError as error:
    print("Sent a request to /fail:", error.code)
'
output="$(documented "$get_logs")"
expect_text '"GET /fail HTTP/1.1" 500' "$output"

output="$(documented "$get_autoscaler")"
expect_text "/70%" "$output"

# The columns are name, ready, status and restarts.
output="$(documented "$get_pods")"
awk '$4 == 2 { found = 1 } END { exit !found }' <<<"$output" || fail "No pod has restarted twice"

output="$(documented "$describe_pods" 2>/dev/null)"
last_state="$(grep --after-context 2 "Last State:" <<<"$output")" || fail "No container has a last state"
echo "$last_state"
grep --quiet --extended-regexp "Reason: +Completed" <<<"$last_state" || fail "The reason isn't Completed"
grep --quiet --extended-regexp "Exit Code: +0" <<<"$last_state" || fail "The exit code isn't 0"

echo "--- Security"
if output="$(documented "$run_insecure")"; then
  kubectl delete pod insecure --namespace sample-app
  fail "The namespace accepted an insecure pod"
fi
expect_text 'violates PodSecurity "restricted:' "$output"

output="$(documented "$get_policies")"
expect_text "sample-app-deny-all" "$output"

if output="$(documented "$connect_to_app")"; then
  fail "The alert receiver can connect to the app"
fi
expect_text "<urlopen error timed out>" "$output"

output="$(documented "$connect_to_grafana")"
[ "$output" = 200 ] || fail "The alert receiver can't connect to Grafana either"

echo "--- GitOps"
output="$(documented "$delete_deployment")"
expect_text 'deployment.apps "sample-app" deleted' "$output"
wait_for 120 "Argo CD has restored the Deployment, with both pods" deployment_is_back
wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
