#!/usr/bin/env bash
# Warns when a pull request changes the sample app's image, but its version is already
# published. CI tests the new image under the tag "ci", so every check passes. After the
# merge, nothing would be published, and users would keep getting the old image.
#
# Run it on the merge commit that GitHub makes for a pull request. The first parent of
# that commit is the target branch.
set -euo pipefail
cd "$(dirname "$0")/.."

# What app/Dockerfile puts in the image, and the file itself.
changed="$(git diff --name-only HEAD^1 HEAD -- app/Dockerfile app/requirements.txt app/sample_app)"
if [ -z "$changed" ]; then
  echo "This pull request doesn't change the image."
  exit 0
fi
echo "Changed:" $changed

version="$(sed -n 's/^appVersion: "\(.*\)"$/\1/p' charts/sample-app/Chart.yaml)"
image="ghcr.io/carlogiannattasio/sample-app:$version"
# Without a login, like a user. Before the first release, this fails too.
if docker manifest inspect "$image" >/dev/null; then
  echo "::warning file=charts/sample-app/Chart.yaml::This pull request changes the image, but version $version is already published and won't be replaced. To release the change, raise appVersion."
else
  echo "Nobody can pull version $version yet, so there is no old image to keep getting."
fi
