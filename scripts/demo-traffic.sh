#!/usr/bin/env bash
# Sends requests to one of the sample app's demo endpoints for long enough to fire an
# alert. Run it with "make demo-errors" or "make demo-latency".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail

: "${CLUSTER_NAME:?is not set. Run this script with: make demo-errors}"
path="$1"

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-$CLUSTER_NAME" "$@"
}

# Leaves out pods that are being removed. They still count as running.
running_pods() {
  kubectl get pods --namespace sample-app --selector app.kubernetes.io/name=sample-app \
    --field-selector status.phase=Running --output go-template='
      {{- range .items}}{{if not .metadata.deletionTimestamp}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}'
}

# Usage: send_requests POD
# The requests come from inside the pod. That needs no extra pod, and no network
# access that a policy might block. The pauses keep the load too low to add pods.
send_requests() {
  kubectl exec "$1" --namespace sample-app -- python -c '
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.error import HTTPError
from urllib.request import urlopen

url = "http://localhost:8000" + sys.argv[1]
# Up to 45 seconds until Prometheus has seen the problem, 60 until the alert fires,
# and 10 until Alertmanager sends it. Right after the platform has started, it took 150
# seconds, because Prometheus has to find the pods first. The rest is margin.
end = time.monotonic() + 180


def request():
    try:
        return urlopen(url, timeout=10).status
    except HTTPError as error:
        return error.code


def keep_sending(_):
    while time.monotonic() < end:
        request()
        time.sleep(1)


if request() == 404:
    raise SystemExit("The demo endpoints are off. Turn on demoEndpoints.enabled in the chart.")
with ThreadPoolExecutor(5) as pool:
    list(pool.map(keep_sending, range(5)))
' "$path"
}

pods="$(running_pods)"
if [ -z "$pods" ]; then
  echo "The sample app has no running pods. Check it with make status." >&2
  exit 1
fi

echo "Sending requests to $path in every pod for three minutes."
echo "The alert should fire within two minutes, or three if the platform has just started. To see it arrive, run this in another terminal: make alert-logs"

# Every pod at once, because the alerts look at the app as a whole.
jobs=""
for pod in $pods; do
  send_requests "$pod" &
  jobs="$jobs $!"
done

# The autoscaler may remove a pod in the meantime, and the requests in it stop too.
# The others are enough, so this only fails if none of them got to the end.
finished=0
for job in $jobs; do
  if wait "$job"; then
    finished=$((finished + 1))
  fi
done
if [ "$finished" -eq 0 ]; then
  echo "The requests stopped early in every pod. The errors are above." >&2
  exit 1
fi
echo "Done. The alert is resolved about a minute and a half from now."
