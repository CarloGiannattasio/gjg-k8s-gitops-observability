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
section "Sample app" kubectl describe deployments,replicasets,pods,hpa,networkpolicies --namespace sample-app
section "Sample app namespace" kubectl describe namespace sample-app
section "Network policy logs" kubectl logs --selector app=kindnet --namespace kube-system --prefix --tail 50
section "Monitoring stack" kubectl describe pods,prometheuses,alertmanagers --namespace monitoring
section "Prometheus Operator logs" \
  kubectl logs deployment/kube-prometheus-stack-operator --namespace monitoring --tail 100
section "Prometheus logs" \
  kubectl logs prometheus-kube-prometheus-stack-prometheus-0 --namespace monitoring --tail 100
section "Alertmanager logs" \
  kubectl logs alertmanager-kube-prometheus-stack-alertmanager-0 --namespace monitoring --tail 100
section "Alert receiver logs" kubectl logs deployment/alert-receiver --namespace monitoring --tail 100
section "Grafana logs" \
  kubectl logs deployment/kube-prometheus-stack-grafana --namespace monitoring --all-containers --tail 100
section "Events" kubectl get events --all-namespaces --sort-by=.lastTimestamp
section "Nodes" kubectl describe nodes
section "Disk space" df -h /
section "Memory" free -m
exit 0
