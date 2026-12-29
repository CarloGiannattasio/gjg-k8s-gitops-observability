#!/usr/bin/env bash
# Checks that the make targets open the Argo CD UI and give a working login.
cd "$(dirname "$0")/.."
source scripts/lib.sh

ui=http://localhost:8080

make argocd-ui &
trap 'kill "$!" 2>/dev/null || true' EXIT
wait_for 60 "the UI answers" curl --fail --silent --output /dev/null "$ui"

# Piped, so that the password never shows up in a process list or in the log.
make --silent argocd-password |
  python3 -c '
import json, sys
print(json.dumps({"username": "admin", "password": sys.stdin.read().strip()}))
' |
  curl --fail --silent --show-error --output /dev/null \
    --header "Content-Type: application/json" --data @- "$ui/api/v1/session"
echo "OK: the admin password works"
