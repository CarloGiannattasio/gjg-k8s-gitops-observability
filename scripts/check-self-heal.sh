#!/usr/bin/env bash
# Checks that Argo CD restores a Deployment that someone deletes by hand.
cd "$(dirname "$0")/.."
source scripts/lib.sh

deployment_uid() {
  kubectl get deployment sample-app --namespace sample-app --ignore-not-found \
    --output jsonpath='{.metadata.uid}'
}

# A new UID means a new Deployment, not the old one still being deleted.
restored() {
  local uid
  uid="$(deployment_uid)" || return 1
  [ -n "$uid" ] && [ "$uid" != "$before" ]
}

before="$(deployment_uid)"
kubectl delete deployment sample-app --namespace sample-app

wait_for 180 "Argo CD creates the Deployment again" restored
kubectl rollout status deployment/sample-app --namespace sample-app --timeout=3m
wait_for 300 "every Application is Synced and Healthy again" all_synced_and_healthy
