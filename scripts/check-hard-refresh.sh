#!/usr/bin/env bash
# Checks that every Application stays Synced and Healthy when Argo CD renders it
# again without its cache. Some charts only look Synced until that happens.
cd "$(dirname "$0")/.."
source scripts/lib.sh

last_syncs() {
  kubectl get applications --namespace argocd --output \
    custom-columns=NAME:.metadata.name,SYNCED:.status.operationState.finishedAt
}

refreshed() {
  # Argo CD removes the annotation once it has compared the app with Git again.
  local requested
  requested="$(kubectl get applications --namespace argocd --output \
    jsonpath='{.items[*].metadata.annotations.argocd\.argoproj\.io/refresh}')" || return 1
  [ -z "$requested" ]
}

before="$(last_syncs)"
kubectl annotate applications --all --namespace argocd argocd.argoproj.io/refresh=hard
wait_for 180 "Argo CD compares every Application with Git again" refreshed

# Self-heal acts within seconds of finding a difference, so 30 seconds is enough
# to see it.
for _ in 1 2 3 4 5 6; do
  all_synced_and_healthy || { make status; fail "An Application changed after a hard refresh"; }
  sleep 5
done

# A difference that self-heal hides would still show up as another sync.
after="$(last_syncs)"
echo "$after"
diff <(echo "$before") <(echo "$after") || fail "Argo CD synced again without a change in Git"
echo "OK: every Application stays Synced and Healthy"
