#!/usr/bin/env bash
# Takes the pictures in docs/screenshots from the running platform, and fails if a page
# doesn't show what it should.
#
# Run it right after check-alerts.sh. The dashboard's picture covers the last 15 minutes,
# so it shows the load, the errors and the slow responses that the checks caused.
cd "$(dirname "$0")/.."
source scripts/lib.sh

wait_for 180 "every Application is Synced and Healthy" all_synced_and_healthy
applications="$(kubectl get applications --namespace argocd --output jsonpath='{.items[*].metadata.name}')"

open_ui grafana-ui http://localhost:3000/api/health
open_ui argocd-ui http://localhost:8080

# Piped, so that the passwords never show up in a process list or in the log.
make --silent grafana-password | python scripts/take-screenshots.py grafana
# Without quotes, so that each name is an argument of its own.
make --silent argocd-password | python scripts/take-screenshots.py argocd $applications
