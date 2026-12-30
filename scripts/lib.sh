# Shared by the check scripts. Load it with: source scripts/lib.sh
#
# Most of the scripts check the running platform the way an operator would, after
# "make up". Some of them delete things or add load on purpose. A script that needs
# something else says so at its top.
set -euo pipefail

# Always this cluster, whichever one kubectl happens to be pointing at.
kubectl() {
  command kubectl --context "kind-${CLUSTER_NAME:-gitops-platform}" "$@"
}

fail() {
  # GitHub shows lines that start like this at the top of the run.
  echo "::error::$*" >&2
  exit 1
}

# Usage: wait_for SECONDS DESCRIPTION COMMAND...
# Repeats the command until it succeeds.
wait_for() {
  local deadline=$((SECONDS + $1)) description="$2"
  shift 2
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      fail "Timed out waiting for this: $description"
    fi
    sleep 5
  done
  echo "OK: $description"
}

# Usage: open_ui TARGET URL
# Runs a make target that opens a UI, waits until it answers, and closes it when
# the script ends.
open_ui() {
  trap 'kill $(jobs -p) 2>/dev/null || true; wait' EXIT
  # Only errors, because kubectl prints a line for every request.
  make "$1" >/dev/null &
  wait_for 120 "$1 answers" curl --fail --silent --output /dev/null "$2"
}

# Usage: application NAME JSONPATH
application() {
  kubectl get application "$1" --namespace argocd --output "jsonpath={$2}"
}

# The root is only Synced when every child it defines exists, so this also
# notices a missing Application. New ones don't have to be listed here.
all_synced_and_healthy() {
  local states
  states="$(kubectl get applications --namespace argocd --no-headers --output \
    custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status)" || return 1
  awk '
    $1 == "root" { root = 1 }
    $2 != "Synced" || $3 != "Healthy" { waiting = 1 }
    END { exit !(root && !waiting) }
  ' <<<"$states"
}

# Where "make up" sends the Slack messages when there is no webhook.
LOCAL_SLACK=http://alert-receiver.monitoring.svc:8080/slack

# Succeeds if the Slack messages go to the in-cluster receiver. Never prints the
# address, because a real one is a password.
slack_is_local() {
  local address
  address="$(kubectl get secret slack-webhook --namespace monitoring \
    --output go-template='{{.data.url | base64decode}}')" || fail "Can't read the Secret slack-webhook"
  [ "$address" = "$LOCAL_SLACK" ]
}

# Prints how many Slack messages were accepted, and how many Alertmanager gave up on.
# A message that got through on a second attempt only counts as accepted. Needs
# "open_ui alertmanager-ui".
slack_counts() {
  curl --fail --silent --show-error http://localhost:9093/metrics | awk '
    !/integration="slack"/ { next }
    /^alertmanager_notification_requests_total/ { accepted += $NF }
    /^alertmanager_notification_requests_failed_total/ { accepted -= $NF }
    /^alertmanager_notifications_failed_total/ { failed += $NF }
    END { print accepted + 0, failed + 0 }
  '
}

# The rest is for the network checks. They use small pods as clients, and delete them
# again with delete_clients. The label is how to find them.

# Usage: start_client NAMESPACE NAME IMAGE [LABEL]
# The pod meets the restricted Pod Security level, so it is accepted in any namespace.
# LABEL is one line of YAML.
start_client() {
  kubectl apply --filename - <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $2
  namespace: $1
  labels:
    network-check: client
    ${4:-}
spec:
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 0
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: client
      image: $3
      command: ["sleep", "3600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop:
            - ALL
YAML
  kubectl wait "pod/$2" --namespace "$1" --for=condition=Ready --timeout=2m
}

# Usage: let_clients_connect_out NAMESPACE
# In a locked down namespace, a client's own connections are blocked too. That would
# hide whether the app also refuses them. This lifts it for the clients only.
let_clients_connect_out() {
  kubectl apply --filename - <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: network-check
  namespace: $1
  labels:
    network-check: client
spec:
  podSelector:
    matchLabels:
      network-check: client
  policyTypes: [Egress]
  egress:
    - {}
YAML
}

# Usage: delete_clients NAMESPACE...
delete_clients() {
  local namespace
  for namespace in "$@"; do
    kubectl delete pods,networkpolicies --namespace "$namespace" --selector network-check=client
  done
}

# Usage: connect NAMESPACE POD HOST[:PORT]/PATH
# Prints the HTTP status, or what went wrong. A blocked connection gets no reply at
# all, so it is the only case that prints "timed out". A name that can't be looked up,
# or a port where nothing listens, prints something else.
connect() {
  kubectl exec "$2" --namespace "$1" -- python -c '
import http.client
import sys


def attempt(address):
    host, _, path = address.partition("/")
    connection = http.client.HTTPConnection(host, timeout=3)
    try:
        connection.connect()
    except TimeoutError:
        return "timed out"
    except OSError as error:
        return f"{type(error).__name__}: {error}"
    connection.request("GET", "/" + path)
    return connection.getresponse().status


print(attempt(sys.argv[1]))
' "$3"
}

# Usage: connection_gives RESULT NAMESPACE POD HOST[:PORT]/PATH
# Succeeds if "connect" prints RESULT, which is an HTTP status or "timed out". Otherwise,
# it shows what came back instead.
connection_gives() {
  local result
  result="$(connect "$2" "$3" "$4")" || return 1
  [ "$result" = "$1" ] || { echo "Now: $result"; return 1; }
}

# Usage: expect RESULT NAMESPACE POD HOST[:PORT]/PATH
# Tries for a minute, because a changed policy takes a moment to reach every node.
expect() {
  wait_for 60 "$2/$3 to $4: $1" connection_gives "$@"
}
