#!/usr/bin/env bash
# Creates the kind cluster, without anything on it. Run it with "make cluster".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${CLUSTER_NAME:?is not set. Run this script with: make cluster}"

# Keeps an existing cluster, so this is safe to run again.
create_cluster() {
  # Listed on its own line so that an error from kind stops the script. Inside
  # the "if", it would look the same as "no cluster yet".
  local clusters
  clusters="$(kind get clusters)"

  if grep --quiet --line-regexp "$CLUSTER_NAME" <<<"$clusters"; then
    echo "Cluster $CLUSTER_NAME already exists, so it is kept. To start over, run make down first."
    # Restores access if the kubectl settings were lost or changed.
    kind export kubeconfig --name "$CLUSTER_NAME"
  else
    kind create cluster --name "$CLUSTER_NAME" --config cluster/kind.yaml
  fi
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
