#!/usr/bin/env bash
# Builds the platform, one step at a time. Run it with "make up".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${CLUSTER_NAME:?is not set. Run this script with: make up}"

create_cluster() {
  kind create cluster --name "$CLUSTER_NAME" --config cluster/kind.yaml
}

# kind returns before the nodes are Ready, and later steps need somewhere to
# run pods.
wait_for_nodes() {
  echo "Waiting for every node to be Ready..."
  kubectl --context "kind-$CLUSTER_NAME" wait nodes --all --for=condition=Ready --timeout=5m
}

bootstrap/check-tools.sh docker kind kubectl
create_cluster
wait_for_nodes
