#!/usr/bin/env bash
# Checks that the generated password opens Grafana, that the dashboard is there,
# and that each of its panels shows data once the app gets traffic.
cd "$(dirname "$0")/.."
source scripts/lib.sh

grafana=http://localhost:3000
dashboard=charts/observability/dashboards/sample-app.json
# Requests to the traffic below are counted under this route.
route='/items/{item_id}'

# curl reads the login from a pipe, so that the password never shows up in a
# process list or in the log.
as_admin() {
  curl --fail --silent --show-error --config <(printf 'user = "admin:%s"\n' "$password") "$@"
}

grafana_has_the_dashboard() {
  local title
  title="$(as_admin "$grafana/api/dashboards/uid/$uid" | jq --raw-output .dashboard.title)" || return 1
  [ "$title" = "$(jq --raw-output .title "$dashboard")" ]
}

# Runs the queries of the dashboard that Grafana returns, the way a browser would.
# Prints the panel, a tab, and the latest value for the route.
panel_values() {
  as_admin "$grafana/api/dashboards/uid/$uid" |
    jq --arg datasource "$datasource" '{
      from: "now-5m",
      to: "now",
      queries: [
        .dashboard.panels[]
        | .title as $title
        | .targets[]
        | {
            refId: $title,
            datasource: {uid: $datasource},
            expr,
            range: true,
            intervalMs: 15000,
            maxDataPoints: 100
          }
      ]
    }' |
    as_admin --header "Content-Type: application/json" --data @- "$grafana/api/ds/query" |
    jq --raw-output --arg route "$route" '
      .results
      | to_entries[]
      | .key as $panel
      | .value.frames[]?
      | select(.schema.fields[1].labels.route == $route)
      | [$panel, (.data.values[1] | map(numbers) | last)]
      | select(.[1] != null)
      | @tsv
    '
}

every_panel_has_data() {
  local values
  values="$(panel_values)" || return 1
  [ "$(cut -f 1 <<<"$values" | sort)" = "$(jq --raw-output '.panels[].title' "$dashboard" | sort)" ]
}

uid="$(jq --raw-output .uid "$dashboard")"
password="$(make --silent grafana-password)"
open_ui grafana-ui "$grafana/api/health"

status="$(curl --silent --output /dev/null --write-out '%{http_code}' "$grafana/api/dashboards/uid/$uid")"
[ "$status" = 401 ] || fail "Grafana answered $status without a login, not 401"
echo "OK: Grafana asks for a login"

wait_for 120 "Grafana returns the dashboard with the generated password" grafana_has_the_dashboard
datasource="$(as_admin "$grafana/api/datasources" | jq --raw-output '.[] | select(.isDefault) | .uid')"

# Real requests, sent from inside one of the app's own pods, like in
# check-autoscaling.sh. The pauses keep the load too low to add pods.
echo "Sending requests for two minutes..."
kubectl exec deployment/sample-app --namespace sample-app -- python -c '
import time
from urllib.request import urlopen

end = time.monotonic() + 120
while time.monotonic() < end:
    urlopen("http://localhost:8000/items/1", timeout=10).read()
    time.sleep(0.1)
' &
traffic=$!

wait_for 120 "every panel shows data for $route" every_panel_has_data
values="$(panel_values)"
echo "$values"

# None of the requests failed. That has to read as 0, because an empty panel looks
# the same as broken monitoring.
error_rate="$(awk -F '\t' '$1 == "Error rate" { print $2 }' <<<"$values")"
[ "$error_rate" = 0 ] || fail "The error rate is '$error_rate' without any errors, not 0"
echo "OK: the error rate is 0 without errors"

wait "$traffic" || fail "Some of the requests failed"
