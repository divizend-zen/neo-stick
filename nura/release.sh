#!/usr/bin/env bash
# release.sh IID: publishes the NURA image that the pipeline IID (started with RELEASE=1) tested, as release nura-IID of
# divizend-zen/neo-stick on GitHub, where the Mac downloads it. Needs GITLAB_URL, GITLAB_TOKEN and a signed-in gh.
# Publish only the package selected for the Mac build.
set -euo pipefail
iid=$1 repo=divizend-zen/neo-stick project=189
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/nura.XXXXXX"); trap 'rm -rf "$work"' EXIT
api() { curl -fsS --retry 4 -H "PRIVATE-TOKEN: $GITLAB_TOKEN" "$GITLAB_URL/api/v4/projects/$project/$1"; }
package=$(api "packages?package_name=nura&package_version=$iid" | jq -er '.[0].id')
. "$here/release.env"
[[ $NURA_RELEASE == "nura-$iid" ]]
api "packages/generic/nura/$iid/profiles.tar.gz" > "$work/profiles.tar.gz"
cmp "$work/profiles.tar.gz" "$here/profiles.tar.gz"
gh release view "nura-$iid" -R "$repo" > /dev/null 2>&1 ||
  gh release create "nura-$iid" -R "$repo" --target "$(git -C "$here" rev-parse HEAD)" --prerelease --title "NURA and Omarchy for the MacBook Neo ($iid)" \
    --notes "NURA and Omarchy share the Aurora kernel. Both desktops were tested in an emulator. The setup stick downloads it."
# One file at a time, because together they are several gigabytes.
api "packages/$package/package_files?per_page=100" | jq -r '.[]|"\(.file_name) \(.file_sha256)"' | sort -u |
  while read -r name sha256; do
    api "packages/generic/nura/$iid/$name" > "$work/$name"
    echo "$sha256  $work/$name" | sha256sum -c -
    gh release upload "nura-$iid" "$work/$name" -R "$repo" --clobber
    rm "$work/$name"
  done
