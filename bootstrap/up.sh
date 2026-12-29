#!/usr/bin/env bash
# Builds the platform, one step at a time. Run it with "make up".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${CLUSTER_NAME:?is not set. Run this script with: make up}"

ARGOCD_CHART_VERSION=10.20.14

# Argo CD reads this repository from GitHub, not from this directory.
REPO_URL=https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability.git

# Optional settings, described in README.md.
BRANCH="${BRANCH:-}"
IMAGE_TAG="${IMAGE_TAG:-}"

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-$CLUSTER_NAME" "$@"
}

# Runs before anything is created. Otherwise a missing branch would only show up
# later, as a sync error inside Argo CD.
check_branch() {
  if [ -z "$BRANCH" ] && ! BRANCH="$(git symbolic-ref --short HEAD)"; then
    echo "Can't tell which branch to deploy. Name one: make up BRANCH=main" >&2
    exit 1
  fi

  local remote_ref status=0
  remote_ref="$(git ls-remote --exit-code "$REPO_URL" "refs/heads/$BRANCH")" || status=$?
  # Git uses exit code 2 for "no such branch", and others for real errors.
  if [ "$status" -eq 2 ]; then
    echo "Branch $BRANCH isn't on $REPO_URL, and Argo CD can only deploy from there." >&2
    echo "Push it, then try again." >&2
    exit 1
  elif [ "$status" -ne 0 ]; then
    echo "Can't read $REPO_URL. The error from git is above." >&2
    exit 1
  fi

  local remote_commit local_commit
  remote_commit="$(cut -f 1 <<<"$remote_ref")"
  local_commit="$(git rev-parse HEAD)"
  echo "Deploying branch $BRANCH at commit $remote_commit"
  if [ "$local_commit" != "$remote_commit" ]; then
    echo "Warning: Your local commit is $local_commit, which is not what will be deployed." >&2
    echo "Push your changes if you want them included." >&2
  fi
}

# "upgrade --install" installs it the first time, and changes nothing after that
# unless the version or the values have changed.
install_argocd() {
  helm upgrade argocd argo-cd --install --wait --timeout 10m \
    --repo https://argoproj.github.io/argo-helm --version "$ARGOCD_CHART_VERSION" \
    --kube-context "kind-$CLUSTER_NAME" --namespace argocd --create-namespace \
    --values bootstrap/argocd-values.yaml
}

# Grafana reads its admin password from this Secret when it first starts. An existing
# one is kept, because Grafana wouldn't notice a new password.
create_grafana_password() {
  # Applying it, unlike creating it, also works when it already exists.
  kubectl create namespace monitoring --dry-run=client --output yaml | kubectl apply --filename -

  # Read on its own line so that an error from kubectl stops the script, instead of
  # looking like a missing Secret.
  local existing
  existing="$(kubectl get secret grafana-admin --namespace monitoring --ignore-not-found --output name)"
  if [ -n "$existing" ]; then
    echo "Grafana already has a password, so it is kept."
    return
  fi

  # Piped, so that the password never shows up in a process list or in the output.
  head -c 24 /dev/urandom | base64 | tr -d '\n' |
    kubectl create secret generic grafana-admin --namespace monitoring \
      --from-literal=admin-user=admin --from-file=admin-password=/dev/stdin
}

# The only Application applied by hand. It renders the chart in apps/, which
# holds all the others, so adding one means adding a file there.
apply_root_application() {
  kubectl apply --filename - <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: "$REPO_URL"
    path: apps
    targetRevision: "$BRANCH"
    helm:
      valuesObject:
        repoURL: "$REPO_URL"
        revision: "$BRANCH"
        sampleApp:
          imageTag: "$IMAGE_TAG"
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    # Argo CD doesn't try the same commit again after a failed sync. Without
    # this, one short failure in an early wave would stop the later ones.
    retry:
      limit: 5
YAML
}

bootstrap/check-tools.sh docker git helm kind kubectl
check_branch
bootstrap/create-cluster.sh
install_argocd
create_grafana_password
apply_root_application

echo
echo "Argo CD is now deploying the platform, which takes a few minutes."
echo "Follow it with make status, or open the UI with make argocd-ui."
echo "When it has finished, make grafana-ui opens the dashboards."
