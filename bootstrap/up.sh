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

# Optional settings, described in docs/reference.md.
BRANCH="${BRANCH:-}"
IMAGE_TAG="${IMAGE_TAG:-}"
# This one is a password. Unsetting it keeps it out of the environment of every command
# below, so only the function that stores it passes it on.
slack_webhook="${SLACK_WEBHOOK_URL:-}"
unset SLACK_WEBHOOK_URL

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-$CLUSTER_NAME" "$@"
}

# Runs before anything is created. Never shows the value, which may be a real webhook
# with a typing error.
check_slack_webhook() {
  # Pasting can add a space or a line break at the end.
  slack_webhook="$(printf '%s' "$slack_webhook" | tr -d '[:space:]')"

  local pattern='^https://hooks\.slack\.com/services/[A-Za-z0-9]+/[A-Za-z0-9]+/[A-Za-z0-9]+$'
  case "$slack_webhook" in
    "" | off) ;;
    *)
      if [[ "$slack_webhook" =~ $pattern ]]; then
        return
      elif [ "${SLACK_OPTIONAL:-}" = true ]; then
        # Only CI on main sets this, because a problem with Slack must not hold up a release.
        echo "::warning::SLACK_WEBHOOK_URL doesn't look like a Slack webhook, so the messages go to the in-cluster receiver. Save it again with: gh secret set SLACK_WEBHOOK_URL" >&2
        slack_webhook=off
      else
        echo "SLACK_WEBHOOK_URL doesn't look like https://hooks.slack.com/services/.../.../..." >&2
        echo "Copy it again, without quotes, or unset it. It isn't shown here because it is a password." >&2
        exit 1
      fi
      ;;
  esac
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

# For the two Secrets below, which have to exist before the monitoring stack starts.
create_monitoring_namespace() {
  # Applying it, unlike creating it, also works when it already exists.
  kubectl create namespace monitoring --dry-run=client --output yaml | kubectl apply --filename -
}

# Grafana reads its admin password from this Secret when it first starts. An existing
# one is kept, because Grafana wouldn't notice a new password.
create_grafana_password() {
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

# Alertmanager reads the address for its Slack messages from this Secret. Without a
# webhook, that is the in-cluster receiver, so Alertmanager's configuration in Git is
# the same either way.
store_slack_webhook() {
  local address="$slack_webhook" existing
  if [ -z "$address" ]; then
    # Leaving the variable out must not replace a real webhook by accident.
    existing="$(kubectl get secret slack-webhook --namespace monitoring --ignore-not-found --output name)"
    if [ -n "$existing" ]; then
      echo "SLACK_WEBHOOK_URL isn't set, so Slack messages go to the same place as before."
      return
    fi
  fi

  if [ -z "$address" ] || [ "$address" = off ]; then
    # The path is handled by charts/observability/files/alert-receiver.py.
    address=http://alert-receiver.monitoring.svc:8080/slack
    echo "Slack messages go to the in-cluster receiver."
  else
    echo "Slack messages go to the webhook in SLACK_WEBHOOK_URL."
  fi

  # Piped, like the password above. A server-side apply also replaces an existing
  # Secret, and doesn't keep a second copy of it in an annotation.
  printf '%s' "$address" |
    kubectl create secret generic slack-webhook --namespace monitoring \
      --from-file=url=/dev/stdin --dry-run=client --output yaml |
    kubectl apply --server-side --filename -
  echo "If Alertmanager is already running, it uses this address within two minutes."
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
check_slack_webhook
check_branch
bootstrap/create-cluster.sh
install_argocd
create_monitoring_namespace
create_grafana_password
store_slack_webhook
apply_root_application

echo
echo "Argo CD is now deploying the platform, which takes a few minutes."
echo "Follow it with make status, or open the UI with make argocd-ui."
echo "When it has finished, make grafana-ui opens the dashboards."
