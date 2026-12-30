#!/usr/bin/env bash
# Checks that the sample app's network policies, and nothing else, are what blocks a
# connection: the same pods try the same connections without them, with them, and
# without them again.
#
# Needs a cluster without Argo CD, which would undo these changes. The chart has to be
# installed twice, without policies: in "restricted", where they are turned on, and in
# "default", where they stay off. The second one shows that the clients still work.
cd "$(dirname "$0")/.."
source scripts/lib.sh

app=sample-app.restricted.svc/healthz
open_app=sample-app.default.svc/healthz

# Usage: set_policies true|false
set_policies() {
  helm upgrade sample-app charts/sample-app --namespace restricted --reuse-values \
    --kube-context "kind-${CLUSTER_NAME:-gitops-platform}" --set "networkPolicy.enabled=$1" >/dev/null
  echo "--- networkPolicy.enabled=$1"
  kubectl get networkpolicies --namespace restricted
}

everyone_gets_in() {
  expect 200 monitoring prometheus "$app"
  expect 200 monitoring other "$app"
  expect 200 default other "$app"
  expect 200 restricted other "$app"
  expect 200 restricted lookalike "$app"
}

restarts() {
  kubectl get pods --namespace restricted --selector app.kubernetes.io/name=sample-app \
    --output jsonpath='{.items[*].status.containerStatuses[*].restartCount}'
}

trap 'kill $(jobs -p) 2>/dev/null || true; delete_clients monitoring default restricted >/dev/null' EXIT

image="$(kubectl get deployment sample-app --namespace restricted \
  --output jsonpath='{.spec.template.spec.containers[0].image}')"
prometheus_label="app.kubernetes.io/name: prometheus"

kubectl create namespace monitoring
let_clients_connect_out restricted
start_client monitoring prometheus "$image" "$prometheus_label"
# Each of these lacks something that Prometheus has.
start_client monitoring other "$image"
start_client default other "$image"
start_client restricted other "$image"
start_client restricted lookalike "$image" "$prometheus_label"

echo "--- Before"
everyone_gets_in

set_policies true
expect "timed out" monitoring other "$app"
expect "timed out" default other "$app"
expect "timed out" restricted other "$app"
expect "timed out" restricted lookalike "$app"
expect 200 monitoring prometheus "$app"

echo "--- The blocked clients still work"
expect 200 monitoring other "$open_app"
expect 200 default other "$open_app"
expect 200 restricted other "$open_app"
expect 200 restricted lookalike "$open_app"

echo "--- What the app itself can reach"
# The name is looked up first, so "timed out" also shows that DNS works.
expect "timed out" restricted deployment/sample-app "$open_app"

echo "--- What the policies don't cover"
# The node checks the pods' health. New pods only become ready if that gets through.
kubectl rollout restart deployment/sample-app --namespace restricted
kubectl rollout status deployment/sample-app --namespace restricted --timeout=3m
expect 200 restricted deployment/sample-app localhost:8000/healthz
kubectl port-forward service/sample-app --namespace restricted 8000:80 >/dev/null &
wait_for 30 "kubectl port-forward reaches the app" \
  curl --fail --silent --show-error --output /dev/null http://localhost:8000/healthz

echo "--- A pod that no other policy selects can't connect out either"
open_app_ip="$(kubectl get service sample-app --namespace default --output jsonpath='{.spec.clusterIP}')"
expect 200 restricted other "$open_app_ip/healthz"
kubectl delete networkpolicy network-check --namespace restricted
expect "timed out" restricted other "$open_app_ip/healthz"
let_clients_connect_out restricted

# Three failed liveness checks restart a container, which takes 30 seconds.
sleep 30
counts="$(restarts)"
[[ "$counts" =~ ^0( 0)*$ ]] || fail "The app was restarted. Restarts per pod: $counts"
echo "OK: the health checks have passed for 30 seconds"

set_policies false
everyone_gets_in
