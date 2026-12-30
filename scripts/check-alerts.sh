#!/usr/bin/env bash
# Triggers each of the sample app's alerts with the make target a user would run.
# Checks that it fires in Prometheus without setting off another one, and that the
# notification reaches the receiver. The first two also have to be resolved again.
#
# Each notification also goes to Slack. Without a webhook, those messages reach the
# receiver too, and their text is checked. With one, Alertmanager's own metrics show
# whether Slack accepted them.
#
# Run it after the checks that expect no alerts.
#
# PROMETHEUS_VERSION is the version of promtool that tested the rules.
#
# With SLACK_OPTIONAL=true, a real webhook that doesn't accept the messages is only a
# warning. CI sets it on main, so that a problem at Slack can't hold up a release.
cd "$(dirname "$0")/.."
source scripts/lib.sh

prometheus=http://localhost:9090
alertmanager=http://localhost:9093
log="$(mktemp)"

# The sample app's alerts and their states. That includes pending ones, so an alert
# that is about to fire by mistake shows up too.
app_alerts() {
  curl --fail --silent --show-error "$prometheus/api/v1/alerts" |
    jq --raw-output '.data.alerts[] | select(.labels.app == "sample-app") | "\(.labels.alertname) \(.state)"' |
    sort
}

# Usage: only_firing ALERT
only_firing() {
  local alerts
  alerts="$(app_alerts)" || return 1
  [ "$alerts" = "$1 firing" ] || { echo "Now:" ${alerts:-no alerts}; return 1; }
}

# Usage: logged FIRING|RESOLVED ALERT
logged() {
  grep --quiet "^[^ ]* $1 $2 " "$log"
}

# Usage: check_demo TARGET ALERT
check_demo() {
  local started=$SECONDS demo
  echo "--- make $1"
  make "$1" &
  demo=$!
  wait_for 180 "$2 fires in Prometheus, and no other alert of the app is active" only_firing "$2"
  wait_for 60 "the receiver logs $2" logged FIRING "$2"
  echo "$2 took $((SECONDS - started)) seconds from the command to the receiver"
  wait "$demo" || fail "make $1 failed"
}

# What Slack would show, without the time and the parts that differ in each run.
slack_messages() {
  sed -n -E 's/^[^ ]+ SLACK //p' "$log" |
    sed -E 's/ [0-9.]+(%|ms|s) / N /; s/Pod [^ ]+ /Pod NAME /' |
    LC_ALL=C sort
}

# Usage: slack_accepted NUMBER
slack_accepted() {
  local counts accepted failed
  counts="$(slack_counts)" || return 1
  read -r accepted failed <<<"$counts"
  if [ "$failed" -gt 0 ]; then
    fail "Alertmanager gave up on $failed Slack message(s). The debugging step shows the reason in its log"
  fi
  [ "$accepted" -eq "$1" ] || { echo "Now: $accepted"; return 1; }
}

# Three that fire and two that are resolved.
check_slack_delivery() {
  wait_for 60 "Slack has accepted 5 messages, and Alertmanager gave up on none" slack_accepted 5
}

slack_messages_are_as_expected() {
  diff <(slack_messages) - <<'EXPECTED'
FIRING: SampleAppHighErrorRate | Severity: critical | N of requests to sample-app are failing (firing)
FIRING: SampleAppHighLatency | Severity: warning | The p95 latency of sample-app is N (firing)
FIRING: SampleAppRestarting | Severity: warning | Pod NAME has restarted 2 times in 10m (firing)
RESOLVED: SampleAppHighErrorRate | Severity: critical | N of requests to sample-app are failing (resolved)
RESOLVED: SampleAppHighLatency | Severity: warning | The p95 latency of sample-app is N (resolved)
EXPECTED
}

only_the_minimum_is_left() {
  local pods
  pods="$(kubectl get pods --namespace sample-app --no-headers)" || return 1
  [ "$(wc -l <<<"$pods")" -eq "$minimum" ]
}

open_ui prometheus-ui "$prometheus/-/ready"
open_ui alertmanager-ui "$alertmanager/-/ready"

running="$(curl --fail --silent --show-error "$prometheus/api/v1/status/buildinfo" | jq --raw-output .data.version)"
if [ "$running" != "$PROMETHEUS_VERSION" ]; then
  fail "The platform runs Prometheus $running, but promtool $PROMETHEUS_VERSION tested the rules"
fi

# The same log a user would follow, from its start.
make --silent alert-logs >"$log" &

check_demo demo-errors SampleAppHighErrorRate
check_demo demo-latency SampleAppHighLatency
wait_for 60 "the receiver logs that SampleAppHighErrorRate is resolved" logged RESOLVED SampleAppHighErrorRate

# An earlier check made the autoscaler add pods. It removes them after five minutes,
# and pods that have restarted go first. That would end the last demo early.
minimum="$(kubectl get hpa sample-app --namespace sample-app --output jsonpath='{.spec.minReplicas}')"
wait_for 420 "the autoscaler has removed the pods it added earlier" only_the_minimum_is_left

# This alert stays active for 10 minutes, so it goes last, and nothing waits for it.
check_demo demo-restarts SampleAppRestarting
wait_for 180 "the receiver logs that SampleAppHighLatency is resolved" logged RESOLVED SampleAppHighLatency

if [ "${SLACK_OPTIONAL:-}" = true ] && ! slack_is_local; then
  # In parentheses, a failure ends only the check and not this script. Without its prefix,
  # GitHub doesn't show the message as an error.
  if ! (check_slack_delivery) 2>&1 | sed 's/^::error:://'; then
    echo "::warning::Slack didn't accept every message, but the in-cluster receiver got every alert, so the run goes on. To see why, start this workflow by hand: there it is an error, and the debugging step shows Alertmanager's log."
  fi
else
  check_slack_delivery
fi

echo "--- The receiver's log"
cat "$log"

# Each demo sent its own alert, once, and nothing else reached the receiver.
diff <(awk '$2 == "FIRING" { print $3 }' "$log") - <<'EXPECTED' || fail "The receiver got other alerts than expected"
SampleAppHighErrorRate
SampleAppHighLatency
SampleAppRestarting
EXPECTED
echo "OK: each demo set off only its own alert"

if slack_is_local; then
  wait_for 30 "the receiver has the Slack message for each alert" slack_messages_are_as_expected
else
  [ -z "$(slack_messages)" ] || fail "The receiver got Slack messages, although there is a webhook"
  echo "OK: the Slack messages were sent to the webhook, and not to the receiver"
fi

wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
