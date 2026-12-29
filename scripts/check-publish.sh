#!/usr/bin/env bash
# Checks scripts/publish-image.sh against registries that exist only for this test.
# Unlike the other checks, it doesn't need the platform. It needs Docker, with a
# buildx builder that can build for amd64 and arm64 and reach localhost.
cd "$(dirname "$0")/.."
source scripts/lib.sh

REGISTRY_IMAGE=registry:3.1.5@sha256:b16f50434f3fc0f545c4b340b166b0d80f229c027859729bff1407396d006586
IMAGE=localhost:5000/sample-app
LOCKED_IMAGE=localhost:5001/sample-app       # this registry wants a login
UNREACHABLE_IMAGE=localhost:5002/sample-app  # nothing listens here

copy="$(mktemp -d)"
cleanup() {
  docker rm --force publish-test publish-test-locked >/dev/null 2>&1 || true
  rm -r "$copy"
}
trap cleanup EXIT

# A copy, so the test can change the version and the code.
cp -R app charts scripts "$copy"

set_version() {
  sed -i.bak "s/^appVersion: .*/appVersion: \"$1\"/" "$copy/charts/sample-app/Chart.yaml"
}

# Usage: publish IMAGE
# The prefix keeps GitHub from showing the errors this test expects as real ones.
publish() {
  IMAGE="$1" "$copy/scripts/publish-image.sh" 2>&1 | sed 's/^/| /'
}

# Usage: expect_failure IMAGE MESSAGE
# The message shows that it stopped for the right reason, before building.
expect_failure() {
  local output
  if output="$(publish "$1")"; then
    fail "Publishing $1 succeeded, but should have failed with: $2"
  fi
  echo "$output"
  grep --quiet --fixed-strings "$2" <<<"$output" || fail "The error doesn't mention: $2"
}

digest() {
  docker buildx imagetools inspect "$IMAGE:$1" --format '{{.Manifest.Digest}}'
}

# Runs the published image, because a tag can list an architecture and still hold
# files for another one.
check_architectures() {
  local platform machine
  for platform in linux/amd64=x86_64 linux/arm64=aarch64; do
    machine="$(docker run --rm --pull always --quiet --platform "${platform%=*}" "$IMAGE:$1" uname -m)"
    [ "$machine" = "${platform#*=}" ] || fail "$IMAGE:$1 for ${platform%=*} runs as $machine"
    echo "OK: $IMAGE:$1 runs on ${platform%=*}"
  done
}

docker run --detach --name publish-test --publish 127.0.0.1:5000:5000 "$REGISTRY_IMAGE"
# The registry makes up a login when the password file doesn't exist. The test
# never uses it, so every request is refused.
docker run --detach --name publish-test-locked --publish 127.0.0.1:5001:5000 \
  --env REGISTRY_AUTH=htpasswd \
  --env REGISTRY_AUTH_HTPASSWD_REALM=test \
  --env REGISTRY_AUTH_HTPASSWD_PATH=/tmp/htpasswd \
  "$REGISTRY_IMAGE"
wait_for 60 "the registry answers" curl --fail --silent --output /dev/null http://localhost:5000/v2/
wait_for 60 "the registry with a login answers" curl --silent --output /dev/null http://localhost:5001/v2/

echo "--- The first publish"
set_version 1.2.3
publish "$IMAGE"
check_architectures 1.2.3
source_label="$(docker image inspect "$IMAGE:1.2.3" \
  --format '{{index .Config.Labels "org.opencontainers.image.source"}}')"
[ "$source_label" = https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability ] ||
  fail "The label that links the package to this repository is \"$source_label\""

echo "--- The same version again, with different code"
before="$(digest 1.2.3)"
# Without a change, a rebuild could have the same digest and hide an overwrite.
echo "# Changed by the test" >> "$copy/app/sample_app/main.py"
output="$(publish "$IMAGE")" || fail "Publishing an existing version failed: $output"
echo "$output"
grep --quiet "already published" <<<"$output" || fail "It doesn't say that the version was skipped"
[ "$(digest 1.2.3)" = "$before" ] || fail "Version 1.2.3 was overwritten"
echo "OK: 1.2.3 is still $before"

echo "--- A new version"
set_version 1.2.4
publish "$IMAGE"
check_architectures 1.2.4
[ "$(digest 1.2.4)" != "$before" ] || fail "Version 1.2.4 doesn't contain the changed code"
[ "$(digest 1.2.3)" = "$before" ] || fail "Publishing 1.2.4 changed 1.2.3"

echo "--- Errors that must not pass for a missing tag"
expect_failure "$UNREACHABLE_IMAGE" "Can't tell whether $UNREACHABLE_IMAGE:1.2.4 exists"
expect_failure "$LOCKED_IMAGE" "Can't tell whether $LOCKED_IMAGE:1.2.4 exists"

echo "--- A version that isn't a version number"
set_version latest
expect_failure "$IMAGE" "appVersion"

tags="$(curl --fail --silent --show-error http://localhost:5000/v2/sample-app/tags/list | jq --raw-output '.tags[]' | sort)"
[ "$tags" = "$(printf '1.2.3\n1.2.4')" ] || fail "Expected only the tags 1.2.3 and 1.2.4, but found: $tags"
echo "OK: the registry holds only 1.2.3 and 1.2.4"
