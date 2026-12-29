#!/usr/bin/env bash
# Checks that running "make up" again changes nothing. Set BRANCH and IMAGE_TAG
# to what the first run used.
cd "$(dirname "$0")/.."
source scripts/lib.sh

snapshot() {
  # Kubernetes gives a new UID to anything that is deleted and created again.
  kubectl get nodes,deployments,statefulsets,applications --all-namespaces --output \
    custom-columns=KIND:.kind,NAME:.metadata.name,UID:.metadata.uid
  # The generation goes up when a spec changes, which would restart Argo CD.
  kubectl get deployments,statefulsets --namespace argocd --output \
    custom-columns=NAME:.metadata.name,GENERATION:.metadata.generation
  echo "Admin password last set: $(kubectl get secret argocd-secret --namespace argocd \
    --output 'go-template={{index .data "admin.passwordMtime" | base64decode}}')"
  # The version goes up with every change, so this notices a new password without
  # printing it.
  echo "Grafana password version: $(kubectl get secret grafana-admin --namespace monitoring \
    --output jsonpath='{.metadata.uid} {.metadata.resourceVersion}')"
  # The second run has no SLACK_WEBHOOK_URL, and has to keep what is there.
  echo "Slack webhook version: $(kubectl get secret slack-webhook --namespace monitoring \
    --output jsonpath='{.metadata.uid} {.metadata.resourceVersion}')"
}

before="$(snapshot)"
make up
after="$(snapshot)"
echo "$after"
diff <(echo "$before") <(echo "$after") || fail "The second make up changed the platform"
wait_for 120 "every Application is still Synced and Healthy" all_synced_and_healthy
