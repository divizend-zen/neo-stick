#!/usr/bin/env bash
# release.sh RUN: publishes everything that goes on the stick as a release of divizend-zen/neo-stick on GitHub. RUN is the workflow run
# "Mac" that built the installer app. Prints the two lines for mods/neo-stick/stick.env in divizend/misc/mods. Needs a signed-in gh.
set -euo pipefail
run=$1 repo=divizend-zen/neo-stick
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/stick.XXXXXX"); trap 'rm -rf "$work"' EXIT
commit=$(gh run view "$run" -R "$repo" --json headSha --jq .headSha)
# The scripts have to be the ones that the app was built with, and the app has to know our NURA image.
[[ $(git -C "$here" rev-parse HEAD) == "$commit" && -z $(git -C "$here" status --porcelain) ]] || { echo "check out $commit first" >&2; exit 1; }
gh run download "$run" -R "$repo" -n aurora-app -D "$work"
mkdir "$work/app" && tar -xf "$work/aurora-app.tar" -C "$work/app"
app="$work/app/Aurora Installer.app"
[[ -f "$app/Contents/Resources/Release/Profiles/nura-gnome/catalog.json.sig" ]] || { echo "this app doesn't know the NURA image" >&2; exit 1; }
"$here/package.sh" "$app" "$work/stick.tar"
tag=stick-${commit:0:8}
gh release create "$tag" "$work/stick.tar" -R "$repo" --target "$commit" --prerelease --title "Files for the setup stick (${commit:0:8})" \
  --notes "Everything that inputmeter's mod neo-stick writes on a USB stick to set up a MacBook Neo. It is of no use without that mod."
echo "STICK_URL=https://github.com/$repo/releases/download/$tag/stick.tar"
echo "STICK_SHA256=$(sha256sum "$work/stick.tar" | cut -d' ' -f1)"
