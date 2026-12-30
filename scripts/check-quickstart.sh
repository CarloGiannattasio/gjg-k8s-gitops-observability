#!/usr/bin/env bash
# Checks a platform that was started with the quickstart in README.md, on a computer that
# has never seen the app's image.
cd "$(dirname "$0")/.."
source scripts/lib.sh

scripts/check-applications.sh

# Nothing copied an image to the nodes, so the pods only run if the nodes could download
# the published one without a login.
version="$(sed -n 's/^appVersion: "\(.*\)"$/\1/p' charts/sample-app/Chart.yaml)"
images="$(kubectl get pods --namespace sample-app --output jsonpath='{.items[*].spec.containers[*].image}')"
echo "$images"
[ "$(tr ' ' '\n' <<<"$images" | sort --unique)" = "ghcr.io/carlogiannattasio/sample-app:$version" ] ||
  fail "The pods don't run the published version $version"

trap 'kill $(jobs -p) 2>/dev/null || true; wait' EXIT
kubectl port-forward service/sample-app --namespace sample-app 8000:80 >/dev/null &
wait_for 60 "the app's health endpoint answers" \
  curl --fail --silent --show-error --output /dev/null http://localhost:8000/healthz
answer="$(curl --fail --silent --show-error http://localhost:8000/healthz)"
echo "$answer"
[ "$answer" = '{"status":"ok"}' ] || fail "The app isn't healthy"
