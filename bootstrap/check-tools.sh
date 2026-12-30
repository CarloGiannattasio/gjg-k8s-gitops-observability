#!/usr/bin/env bash
# Stops with a clear error if a required tool can't be used, and warns if its version could
# be a problem.
# Usage: bootstrap/check-tools.sh TOOL...
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail

# Collect every missing tool, so they can all be installed in one go.
missing=""
for tool in "$@"; do
  command -v "$tool" >/dev/null || missing="$missing $tool"
done

if [ -n "$missing" ]; then
  echo "Missing tools:$missing" >&2
  echo "See the prerequisites in README.md, then try again." >&2
  exit 1
fi

# The docker command can be installed while Docker itself isn't running.
# "docker version" fails in that case, and prints the reason.
case " $* " in
  *" docker "*)
    if ! docker version >/dev/null; then
      echo "Can't reach Docker. Start it, then try again." >&2
      exit 1
    fi
    ;;
esac

# Usage: check_version TOOL PATTERN EXPECTED VERSION
# Only a warning, because another version may still work.
check_version() {
  if ! [[ "$4" =~ $2 ]]; then
    echo "Warning: The platform expects $1 $3, but found: ${4:-no version}" >&2
  fi
}

# Each release of kind is made for certain node images. Helm changes how it works between
# major versions. Kubernetes supports a kubectl that is one minor version older or newer
# than the cluster.
cluster="$(sed -n 's/.*kindest\/node:v1\.\([0-9]*\)\..*/\1/p' "$(dirname "$0")/../cluster/kind.yaml")"
for tool in "$@"; do
  case "$tool" in
    kind) check_version kind 'v0\.33\.' 0.33 "$(kind version || true)" ;;
    helm) check_version Helm '^v4\.' 4 "$(helm version --short || true)" ;;
    kubectl)
      check_version kubectl "v1\.($((cluster - 1))|$cluster|$((cluster + 1)))\." \
        "1.$((cluster - 1)) to 1.$((cluster + 1))" "$(kubectl version --client | head -n 1 || true)"
      ;;
  esac
done
