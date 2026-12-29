#!/usr/bin/env bash
# Reports how much memory and disk the platform uses, in Markdown. In CI the report
# goes to the job summary too.
#
# DISK_BEFORE_MB is optional: the disk space that was in use before the platform.
cd "$(dirname "$0")/.."
source scripts/lib.sh

prometheus=http://localhost:9090

# Usage: query PROMQL JQ_FILTER
# The filter gets each result, and returns the cells of a table row.
query() {
  curl --fail --silent --show-error --get "$prometheus/api/v1/query" --data-urlencode "query=$1" |
    jq --raw-output "def mib: tonumber / 1048576 | round; .data.result[] | $2 | \"| \" + (map(tostring) | join(\" | \")) + \" |\""
}

report() {
  local disk_used
  disk_used="$(df -m / | awk 'NR == 2 { print $3 }')"

  echo "## Memory and disk use"
  echo
  echo "| Runner | Used | Total |"
  echo "| --- | --- | --- |"
  free -m | awk '/^Mem:/ { print "| Memory | " $3 " MiB | " $2 " MiB |" }'
  df -m / | awk 'NR == 2 { print "| Disk | " $3 " MiB | " $2 " MiB |" }'
  if [ -n "${DISK_BEFORE_MB:-}" ]; then
    echo "| Disk, added by this job | $((disk_used - DISK_BEFORE_MB)) MiB | |"
  fi

  echo
  echo "| Node | Memory now | CPU now |"
  echo "| --- | --- | --- |"
  docker stats --no-stream --format '| {{.Name}} | {{.MemUsage}} | {{.CPUPerc}} |'

  echo
  echo "| Namespace | Peak memory (MiB) |"
  echo "| --- | --- |"
  query 'sort_desc(max_over_time(sum by (namespace) (container_memory_working_set_bytes{container!="", container!="POD"})[1h:30s]))' \
    '[.metric.namespace, (.value[1] | mib)]'

  echo
  echo "| Monitoring container | Peak memory (MiB) |"
  echo "| --- | --- |"
  query 'sort_desc(max by (container) (max_over_time(container_memory_working_set_bytes{namespace="monitoring", container!="", container!="POD"}[1h])))' \
    '[.metric.container, (.value[1] | mib)]'

  echo
  echo "| Sample app, busiest pod | Peak | Request | Limit |"
  echo "| --- | --- | --- | --- |"
  echo "| Memory (MiB) | $(app_peak "$app_memory / 1048576") | $(app_setting requests memory) | $(app_setting limits memory) |"
  echo "| CPU (millicores) | $(app_peak "$app_cpu * 1000") | $(app_setting requests cpu) | $(app_setting limits cpu) |"

  echo
  echo "| Alert that isn't Watchdog | State |"
  echo "| --- | --- |"
  query 'count by (alertname, alertstate) (ALERTS{alertname!="Watchdog"})' '[.metric.alertname, .metric.alertstate]'
}

app_memory='max(max_over_time(container_memory_working_set_bytes{namespace="sample-app", container="sample-app"}[1h]))'
app_cpu='max(max_over_time(rate(container_cpu_usage_seconds_total{namespace="sample-app", container="sample-app"}[1m])[1h:15s]))'

app_peak() {
  curl --fail --silent --show-error --get "$prometheus/api/v1/query" --data-urlencode "query=round($1)" |
    jq --raw-output '.data.result[0].value[1]'
}

app_setting() {
  kubectl get deployment sample-app --namespace sample-app \
    --output "jsonpath={.spec.template.spec.containers[0].resources.$1.$2}"
}

open_ui prometheus-ui "$prometheus/-/ready"
report | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
