# Shared by the check scripts. Load it with: source scripts/lib.sh
#
# The scripts check the running platform the way an operator would. They expect
# "make up" to have run, and some of them delete things or add load on purpose.
set -euo pipefail

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-${CLUSTER_NAME:-gitops-platform}" "$@"
}

fail() {
  # GitHub shows lines that start like this at the top of the run.
  echo "::error::$*" >&2
  exit 1
}

# Usage: wait_for SECONDS DESCRIPTION COMMAND...
# Repeats the command until it succeeds.
wait_for() {
  local deadline=$((SECONDS + $1)) description="$2"
  shift 2
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      fail "Timed out waiting for this: $description"
    fi
    sleep 5
  done
  echo "OK: $description"
}

# Usage: open_ui TARGET URL
# Runs a make target that opens a UI, waits until it answers, and closes it when
# the script ends.
open_ui() {
  trap 'kill $(jobs -p) 2>/dev/null || true; wait' EXIT
  # Only errors, because kubectl prints a line for every request.
  make "$1" >/dev/null &
  wait_for 120 "$1 answers" curl --fail --silent --output /dev/null "$2"
}

# Usage: application NAME JSONPATH
application() {
  kubectl get application "$1" --namespace argocd --output "jsonpath={$2}"
}

# The root is only Synced when every child it defines exists, so this also
# notices a missing Application. New ones don't have to be listed here.
all_synced_and_healthy() {
  local states
  states="$(kubectl get applications --namespace argocd --no-headers --output \
    custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status)" || return 1
  awk '
    $1 == "root" { root = 1 }
    $2 != "Synced" || $3 != "Healthy" { waiting = 1 }
    END { exit !(root && !waiting) }
  ' <<<"$states"
}

# Where "make up" sends the Slack messages when there is no webhook.
LOCAL_SLACK=http://alert-receiver.monitoring.svc:8080/slack

# Succeeds if the Slack messages go to the in-cluster receiver. Never prints the
# address, because a real one is a password.
slack_is_local() {
  local address
  address="$(kubectl get secret slack-webhook --namespace monitoring \
    --output go-template='{{.data.url | base64decode}}')" || fail "Can't read the Secret slack-webhook"
  [ "$address" = "$LOCAL_SLACK" ]
}

# Prints how many Slack messages were accepted, and how many Alertmanager gave up on.
# A message that got through on a second attempt only counts as accepted. Needs
# "open_ui alertmanager-ui".
slack_counts() {
  curl --fail --silent --show-error http://localhost:9093/metrics | awk '
    !/integration="slack"/ { next }
    /^alertmanager_notification_requests_total/ { accepted += $NF }
    /^alertmanager_notification_requests_failed_total/ { accepted -= $NF }
    /^alertmanager_notifications_failed_total/ { failed += $NF }
    END { print accepted + 0, failed + 0 }
  '
}
