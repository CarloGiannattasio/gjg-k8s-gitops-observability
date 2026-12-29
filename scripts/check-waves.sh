#!/usr/bin/env bash
# Checks that the second sync wave waited for the first one to be Healthy.
#
# Run it before anything disturbs metrics-server, because Argo CD only keeps the
# time of the latest health change.
cd "$(dirname "$0")/.."
source scripts/lib.sh

# The root creates the sample app's Application when it reaches that wave, so
# nothing in the app can sync before this time.
healthy="$(application metrics-server .status.health.lastTransitionTime)"
created="$(application sample-app .metadata.creationTimestamp)"
echo "metrics-server became Healthy at:      $healthy"
echo "sample-app Application was created at: $created"

if [ -z "$healthy" ] || [ -z "$created" ]; then
  fail "A time is missing, so the order can't be checked"
fi

# Both times are in UTC and in the same format, so they sort as text.
if [[ "$created" < "$healthy" ]]; then
  fail "The sample app's wave started before metrics-server was Healthy"
fi
echo "OK: the sample app waited for metrics-server"
