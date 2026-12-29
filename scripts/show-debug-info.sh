#!/usr/bin/env bash
# Prints what is needed to find out why a check failed.
cd "$(dirname "$0")/.."
source scripts/lib.sh
# Keep going when a command fails, because the cluster may be broken.
set +e

section() {
  echo "::group::$1"
  shift
  "$@"
  echo "::endgroup::"
}

section "Applications" kubectl get applications --namespace argocd --output wide
section "Application status and conditions" kubectl describe applications --namespace argocd
section "Argo CD controller logs" \
  kubectl logs statefulset/argocd-application-controller --namespace argocd --tail 200
section "Argo CD repo server logs" kubectl logs deployment/argocd-repo-server --namespace argocd --tail 100
section "Pods" kubectl get pods --all-namespaces --output wide
section "Sample app" kubectl describe deployments,replicasets,pods,hpa --namespace sample-app
section "Events" kubectl get events --all-namespaces --sort-by=.lastTimestamp
section "Nodes" kubectl describe nodes
section "Disk space" df -h /
section "Memory" free -m
exit 0
