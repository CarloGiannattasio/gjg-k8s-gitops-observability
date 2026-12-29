#!/usr/bin/env bash
# Triggers each of the sample app's alerts with the make target a user would run.
# Checks that it fires in Prometheus without setting off another one, and that the
# notification reaches the receiver. The first two also have to be resolved again.
#
# Run it after the checks that expect no alerts.
#
# PROMETHEUS_VERSION is the version of promtool that tested the rules.
cd "$(dirname "$0")/.."
source scripts/lib.sh

prometheus=http://localhost:9090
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

only_the_minimum_is_left() {
  local pods
  pods="$(kubectl get pods --namespace sample-app --no-headers)" || return 1
  [ "$(wc -l <<<"$pods")" -eq "$minimum" ]
}

open_ui prometheus-ui "$prometheus/-/ready"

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

echo "--- The receiver's log"
cat "$log"

# Each demo sent its own alert, once, and nothing else reached the receiver.
diff <(awk '$2 == "FIRING" { print $3 }' "$log") - <<'EXPECTED' || fail "The receiver got other alerts than expected"
SampleAppHighErrorRate
SampleAppHighLatency
SampleAppRestarting
EXPECTED
echo "OK: each demo set off only its own alert"

wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
