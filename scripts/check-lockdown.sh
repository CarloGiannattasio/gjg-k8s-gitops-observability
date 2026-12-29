#!/usr/bin/env bash
# Checks that the sample app's namespace rejects insecure pods, and that pods without
# permission can't connect to the app.
#
# Argo CD would put a deleted policy back, so this can't show that the connection works
# without one. scripts/check-chart-network.sh does that. That Prometheus gets through is
# checked by scripts/check-prometheus.sh.
cd "$(dirname "$0")/.."
source scripts/lib.sh

app=sample-app.sample-app.svc/healthz
receiver=alert-receiver.monitoring.svc:8080/

security_levels() {
  kubectl get namespace sample-app --output go-template='
    {{- range $name, $value := .metadata.labels}}{{$name}}={{$value}}{{"\n"}}{{end}}' |
    sed -n 's|^pod-security.kubernetes.io/||p'
}

all_levels_are_restricted() {
  local levels mode
  levels="$(security_levels)" || return 1
  for mode in enforce audit warn; do
    grep --quiet --line-regexp "$mode=restricted" <<<"$levels" || return 1
  done
}

namespace_uid() {
  kubectl get namespace sample-app --output jsonpath='{.metadata.uid}'
}

namespace_uid() {
  kubectl get namespace sample-app --output jsonpath='{.metadata.uid}'
}

trap 'delete_clients default sample-app >/dev/null' EXIT

echo "--- Pod Security"
security_levels
all_levels_are_restricted || fail "The namespace doesn't have the restricted level for enforce, audit and warn"

kubectl label namespace sample-app pod-security.kubernetes.io/enforce-
wait_for 180 "Argo CD restores a label that was removed by hand" all_levels_are_restricted

# In clusters from before these labels, Argo CD created the namespace without them and
# without marking it as its own. Go back to that, to show that it takes the namespace over.
uid="$(namespace_uid)"
kubectl annotate namespace sample-app argocd.argoproj.io/tracking-id- \
  kubectl.kubernetes.io/last-applied-configuration-
kubectl label namespace sample-app pod-security.kubernetes.io/enforce- \
  pod-security.kubernetes.io/enforce-version- pod-security.kubernetes.io/warn- \
  pod-security.kubernetes.io/audit-
kubectl annotate application root --namespace argocd argocd.argoproj.io/refresh=hard
wait_for 180 "Argo CD adds the labels to a namespace that it didn't own" all_levels_are_restricted
[ "$(namespace_uid)" = "$uid" ] || fail "The namespace was replaced, which deletes everything in it"

# In clusters from before these labels, Argo CD created the namespace without them and
# without marking it as its own. Go back to that, to show that it takes the namespace over.
uid="$(namespace_uid)"
kubectl annotate namespace sample-app argocd.argoproj.io/tracking-id- \
  kubectl.kubernetes.io/last-applied-configuration-
kubectl label namespace sample-app pod-security.kubernetes.io/enforce- \
  pod-security.kubernetes.io/enforce-version- pod-security.kubernetes.io/warn- \
  pod-security.kubernetes.io/audit-
kubectl annotate application root --namespace argocd argocd.argoproj.io/refresh=hard
wait_for 180 "Argo CD adds the labels to a namespace that it didn't own" all_levels_are_restricted
[ "$(namespace_uid)" = "$uid" ] || fail "The namespace was replaced, which deletes everything in it"

image="$(kubectl get deployment sample-app --namespace sample-app \
  --output jsonpath='{.spec.template.spec.containers[0].image}')"

# An ordinary pod, without any security settings.
if output="$(kubectl run insecure --namespace sample-app --image="$image" 2>&1)"; then
  kubectl delete pod insecure --namespace sample-app
  fail "The namespace accepted a pod without security settings"
fi
echo "$output"
for reason in 'violates PodSecurity "restricted' 'allowPrivilegeEscalation != false' \
  'unrestricted capabilities' 'runAsNonRoot != true' 'seccompProfile'; do
  grep --quiet --fixed-strings "$reason" <<<"$output" || fail "The error doesn't mention: $reason"
done
# It is only the namespace that rejects it.
kubectl run insecure --namespace default --image="$image" --dry-run=server
echo "OK: the namespace rejects an insecure pod, and says why"

echo "--- Network"
kubectl get networkpolicies --namespace sample-app
let_clients_connect_out sample-app
start_client default client "$image"
start_client sample-app client "$image"

for namespace in default sample-app; do
  expect "timed out" "$namespace" client "$app"
  # The same pod reaches something else, so it is the app that is out of reach.
  expect 200 "$namespace" client "$receiver"
done

# The name is looked up first, so "timed out" also shows that DNS works.
expect "timed out" sample-app deployment/sample-app "$receiver"
expect 200 sample-app deployment/sample-app localhost:8000/healthz

wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
