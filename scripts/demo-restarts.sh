#!/usr/bin/env bash
# Stops the container of one sample app pod twice, so that Kubernetes restarts it
# twice and an alert fires. Run it with "make demo-restarts".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail

: "${CLUSTER_NAME:?is not set. Run this script with: make demo-restarts}"

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-$CLUSTER_NAME" --namespace sample-app "$@"
}

# The first pod that isn't being removed.
pod="$(kubectl get pods --selector app.kubernetes.io/name=sample-app \
  --field-selector status.phase=Running --output go-template='
    {{- range .items}}{{if not .metadata.deletionTimestamp}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' |
  awk 'NR == 1')"
if [ -z "$pod" ]; then
  echo "The sample app has no running pods. Check it with make status." >&2
  exit 1
fi

restarts="$(kubectl get pod "$pod" --output jsonpath='{.status.containerStatuses[0].restartCount}')"

for time in first second; do
  kubectl wait "pod/$pod" --for=condition=Ready --timeout=1m >/dev/null
  echo "Stopping the container in $pod for the $time time"
  # The app is process 1, and stops cleanly when it is asked to. This command can be
  # cut off when the container stops, so the restart count shows whether it worked.
  kubectl exec "$pod" -- sh -c 'kill -TERM 1' || true

  # Kubernetes waits longer before each restart, up to five minutes. The pod looks
  # Ready until the container has stopped, so wait for the count before anything else.
  restarts=$((restarts + 1))
  kubectl wait "pod/$pod" --timeout=6m \
    --for=jsonpath='{.status.containerStatuses[0].restartCount}'="$restarts" >/dev/null
  echo "Kubernetes has restarted it"
done
kubectl wait "pod/$pod" --for=condition=Ready --timeout=1m >/dev/null

echo "Done. The alert should fire within a minute, and stays active for 10 minutes."
echo "To see it arrive, run: make alert-logs"
