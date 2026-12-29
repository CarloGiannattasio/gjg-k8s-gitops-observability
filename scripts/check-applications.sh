#!/usr/bin/env bash
# Checks that Argo CD deployed every Application, from the commit being tested.
cd "$(dirname "$0")/.."
source scripts/lib.sh

# The first run downloads every image, so this can take a while.
wait_for 600 "every Application is Synced and Healthy" all_synced_and_healthy
make status

expected="$(git rev-parse HEAD)"
actual="$(application root .status.sync.revision)"
if [ "$actual" != "$expected" ]; then
  fail "Argo CD deployed commit $actual, but this run tests $expected. Was the branch updated during the run?"
fi
echo "OK: Argo CD deployed commit $expected"
