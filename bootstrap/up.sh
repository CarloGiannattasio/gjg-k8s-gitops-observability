#!/usr/bin/env bash
# Builds the platform. Run it with "make up".
#
# Runs on macOS as shipped, so this has to work with bash 3.2.
set -euo pipefail
cd "$(dirname "$0")/.."

bootstrap/check-tools.sh docker kind kubectl
