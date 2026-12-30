#!/usr/bin/env bash
# Checks that "make up" sets, keeps and removes the Slack webhook, that Alertmanager
# notices each change without a restart, and that the address stays out of the logs.
# Set BRANCH and IMAGE_TAG to what the first run used.
#
# The webhook is made up, so Slack refuses the messages. That also shows that a failed
# delivery is counted, which check-alerts.sh relies on.
cd "$(dirname "$0")/.."
source scripts/lib.sh

alertmanager=http://localhost:9093
made_up=https://hooks.slack.com/services/T000/B000/madeup

# Usage: make_up [SLACK_WEBHOOK_URL]
make_up() {
  local output status=0
  output="$(SLACK_WEBHOOK_URL="${1:-}" make up 2>&1)" || status=$?
  if grep --quiet T000 <<<"$output"; then
    fail "make up printed the webhook"
  elif [ "$status" -ne 0 ]; then
    echo "$output"
    fail "make up failed"
  fi
  grep "Slack" <<<"$output"
}

secret_version() {
  kubectl get secret slack-webhook --namespace monitoring --output jsonpath='{.metadata.resourceVersion}'
}

alertmanager_pod() {
  kubectl get pods --namespace monitoring --selector app.kubernetes.io/name=alertmanager \
    --output jsonpath='{.items[*].metadata.uid} {.items[*].status.containerStatuses[*].restartCount}'
}

# Each alert needs a new name, because Alertmanager doesn't repeat a notification.
send_test_alert() {
  curl --fail --silent --show-error --header "Content-Type: application/json" --data @- \
    "$alertmanager/api/v2/alerts" <<JSON
[{
  "labels": {"alertname": "WebhookTest$SECONDS", "app": "sample-app", "severity": "warning"},
  "annotations": {"summary": "Sent by check-slack-webhook.sh"}
}]
JSON
}

# Alertmanager keeps using the old address until Kubernetes has updated the file.
slack_refuses() {
  local counts
  send_test_alert || return 1
  counts="$(slack_counts)" || return 1
  [ "${counts#* }" -gt 0 ]
}

received() {
  kubectl logs deployment/alert-receiver --namespace monitoring | grep --count " SLACK "
}

received_more_than() {
  [ "$(received)" -gt "$1" ]
}

slack_is_local || fail "There is a real webhook, and this would send test alerts to it"
open_ui alertmanager-ui "$alertmanager/-/ready"
pod="$(alertmanager_pod)"

echo "--- With a webhook"
make_up "$made_up"
started=$SECONDS
wait_for 180 "Alertmanager uses the new webhook, and counts the messages that Slack refuses" slack_refuses
echo "That took $((SECONDS - started)) seconds"

echo "--- Without one"
version="$(secret_version)"
make_up
[ "$(secret_version)" = "$version" ] || fail "make up without SLACK_WEBHOOK_URL changed the webhook"
echo "OK: the webhook is kept"

echo "--- Removing it"
messages="$(received)" ||
  fail "The receiver's log has no Slack messages to compare with. Run scripts/check-alerts.sh first"
make_up off
slack_is_local || fail "The webhook is still there"
started=$SECONDS
# Alertmanager tries refused messages again, so they arrive without another alert.
wait_for 180 "the messages go to the in-cluster receiver again" received_more_than "$messages"
echo "That took $((SECONDS - started)) seconds"

[ "$(alertmanager_pod)" = "$pod" ] || fail "Alertmanager was restarted"
echo "OK: Alertmanager noticed both changes without a restart"

echo "--- Alertmanager's log"
log="$(kubectl logs alertmanager-kube-prometheus-stack-alertmanager-0 --namespace monitoring --container alertmanager)"
config="$(curl --fail --silent --show-error "$alertmanager/api/v2/status")"
if grep --quiet T000 <<<"$log$config"; then
  fail "Alertmanager shows the webhook in its log or its configuration"
fi
# Without these, the check above could pass because there was nothing to find.
grep "slack" <<<"$log" | tail -n 3 || fail "Alertmanager's log doesn't mention the refused messages"
grep --quiet "api_url_file" <<<"$config" || fail "Alertmanager's configuration doesn't mention the file"
echo "OK: neither the log nor the configuration contains the webhook"
