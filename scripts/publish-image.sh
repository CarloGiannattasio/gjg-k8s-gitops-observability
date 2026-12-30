#!/usr/bin/env bash
# Publishes the sample app's image for amd64 and arm64, unless its version has
# been published before. CI runs this on main, after every other check has passed.
#
# Needs a buildx builder that can build for both, and a login to the registry.
# IMAGE chooses where to publish, so that scripts/check-publish.sh can test it.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${IMAGE:-ghcr.io/carlogiannattasio/sample-app}"

# The only place the version is set. The chart deploys the same one by default.
version="$(sed -n 's/^appVersion: "\(.*\)"$/\1/p' charts/sample-app/Chart.yaml)"
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::appVersion in charts/sample-app/Chart.yaml is \"$version\", but has to look like \"1.2.3\"" >&2
  exit 1
fi
tag="$IMAGE:$version"

# A failed lookup can also mean that the registry is down or refused the login.
# Only this exact answer means that the tag is free, so anything else stops here.
# With the job's login, GitHub's registry also gives it for a package that doesn't exist
# yet, so the first release works. Without a login, it answers "403 Forbidden" instead.
if output="$(docker buildx imagetools inspect "$tag" 2>&1)"; then
  echo "::notice::$tag is already published, so there is nothing to do. To release a new version, raise appVersion in charts/sample-app/Chart.yaml."
  exit 0
elif [ "$output" != "ERROR: $tag: not found" ]; then
  echo "$output" >&2
  echo "::error::Can't tell whether $tag exists, so nothing was published. The error is above." >&2
  exit 1
fi

# Without provenance, the image lists only the two architectures. With it, the
# package page would also show entries for an "unknown" one.
docker buildx build --platform linux/amd64,linux/arm64 --provenance=false \
  --tag "$tag" --push app
echo "::notice::Published $tag"
