#!/usr/bin/env bash
# Stops with a clear error if a required tool can't be used.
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
