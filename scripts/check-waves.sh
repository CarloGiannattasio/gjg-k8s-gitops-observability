#!/usr/bin/env bash
# Checks that every sync wave waited for the earlier ones to be Healthy.
#
# Run it before anything disturbs the platform, because Argo CD only keeps the
# time of the latest health change.
cd "$(dirname "$0")/.."
source scripts/lib.sh

# The root creates an Application when it reaches that wave, so nothing in it can
# sync before this time.
waves="$(kubectl get applications --namespace argocd --output json | jq --raw-output '
  .items[]
  | select(.metadata.name != "root")
  | [
      .metadata.annotations["argocd.argoproj.io/sync-wave"],
      .metadata.name,
      .metadata.creationTimestamp,
      .status.health.lastTransitionTime // "missing"
    ]
  | join(" ")
' | sort --numeric-sort)"
{ echo "WAVE NAME CREATED HEALTHY"; echo "$waves"; } | column -t

if grep --quiet missing <<<"$waves"; then
  fail "A time is missing, so the order can't be checked"
fi

# The times are all in UTC and in the same format, so they sort as text.
awk '
  NR == 1 { wave = $1 }
  $1 != wave { wave = $1; earlier_healthy = latest_healthy }
  $3 < earlier_healthy { print $2 " started before every earlier wave was Healthy"; early = 1 }
  $4 > latest_healthy { latest_healthy = $4 }
  END { exit early }
' <<<"$waves" || fail "A sync wave didn't wait for the earlier ones"
echo "OK: every wave waited for the earlier ones"
