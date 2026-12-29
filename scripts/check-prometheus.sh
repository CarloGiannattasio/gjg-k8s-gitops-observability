#!/usr/bin/env bash
# Checks that Prometheus scrapes every pod of the sample app, that nothing it
# scrapes is down, and that no alert is active except the one that always fires.
#
# Run it before the checks that delete things or add load, because those can
# raise alerts for a good reason.
cd "$(dirname "$0")/.."
source scripts/lib.sh

prometheus=http://localhost:9090
alertmanager=http://localhost:9093

# One line for each target: its health, job, pod and address.
targets() {
  curl --fail --silent --show-error "$prometheus/api/v1/targets?state=active" |
    jq --raw-output '.data.activeTargets[] | [.health, .labels.job, .labels.pod // "-", .labels.instance] | join(" ")' |
    sort
}

# The lists only match if each pod is scraped exactly once.
scrapes_each_app_pod_once() {
  local pods scraped
  pods="$(kubectl get pods --namespace sample-app --selector app.kubernetes.io/name=sample-app \
    --output custom-columns=NAME:.metadata.name --no-headers | sort)" || return 1
  scraped="$(targets | awk '$1 == "up" && $2 == "sample-app" { print $3 }')" || return 1
  [ -n "$pods" ] && [ "$pods" = "$scraped" ]
}

every_target_is_up() {
  local list
  list="$(targets)" || return 1
  [ -n "$list" ] && ! grep --invert-match '^up ' <<<"$list"
}

# Both print each alert name once. Prometheus includes pending alerts, so a
# problem shows up here without waiting for the alert's full delay.
prometheus_alerts() {
  curl --fail --silent --show-error "$prometheus/api/v1/alerts" |
    jq --raw-output '[.data.alerts[].labels.alertname] | unique[]'
}

alertmanager_alerts() {
  curl --fail --silent --show-error "$alertmanager/api/v2/alerts" |
    jq --raw-output '[.[].labels.alertname] | unique[]'
}

# Watchdog always fires, to show that alerts get from Prometheus to Alertmanager.
only_watchdog() {
  local alerts
  alerts="$("$1")" || return 1
  [ "$alerts" = Watchdog ] || { echo "Active in ${1%_alerts}:" $alerts; return 1; }
}

open_ui prometheus-ui "$prometheus/-/ready"
open_ui alertmanager-ui "$alertmanager/-/ready"

wait_for 180 "Prometheus scrapes each sample app pod once" scrapes_each_app_pod_once
wait_for 180 "every target is up" every_target_is_up
targets | column -t

# Alerts about the startup itself clear within a few minutes. One caused by how
# kind works never would.
wait_for 420 "Watchdog is the only active alert in Prometheus" only_watchdog prometheus_alerts
wait_for 60 "Watchdog is the only alert in Alertmanager" only_watchdog alertmanager_alerts
