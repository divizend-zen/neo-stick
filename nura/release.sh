#!/usr/bin/env bash
# release.sh IID: publishes the NURA image that the pipeline IID (started with RELEASE=1) tested, as release nura-IID of
# divizend-zen/neo-stick on GitHub, where the Mac downloads it. Needs GITLAB_URL, GITLAB_TOKEN and a signed-in gh.
# Then nura/release.env names it, and the next push builds the installer for it.
set -euo pipefail
iid=$1 repo=divizend-zen/neo-stick project=189
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/nura.XXXXXX"); trap 'rm -rf "$work"' EXIT
api() { curl -fsS --retry 4 -H "PRIVATE-TOKEN: $GITLAB_TOKEN" "$GITLAB_URL/api/v4/projects/$project/$1"; }
package=$(api "packages?package_name=nura&package_version=$iid" | jq -er '.[0].id')
gh release view "nura-$iid" -R "$repo" > /dev/null 2>&1 ||
  gh release create "nura-$iid" -R "$repo" --target stick --prerelease --title "NURA for the MacBook Neo ($iid)" \
    --notes "Made from the packages of NURA (https://nura.eco) and the kernel of Aurora (https://aurorasilicon.org), and started in an emulator. The setup stick downloads it."
# One file at a time, because together they are several gigabytes.
api "packages/$package/package_files?per_page=100" | jq -r '.[]|"\(.file_name) \(.file_sha256)"' | sort -u |
  while read -r name sha256; do
    api "packages/generic/nura/$iid/$name" > "$work/$name"
    echo "$sha256  $work/$name" | sha256sum -c -
    gh release upload "nura-$iid" "$work/$name" -R "$repo" --clobber
    [[ $name != profiles.tar.gz ]] ||
      sed -i "s/^NURA_RELEASE=.*/NURA_RELEASE=nura-$iid/; s/^NURA_PROFILES_SHA256=.*/NURA_PROFILES_SHA256=$sha256/" "$here/release.env"
    rm "$work/$name"
  done
