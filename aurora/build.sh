#!/bin/bash
# Builds "Aurora Installer.app" with the unattended mode, on a Mac: the official
# release app, checked against its published SHA-256, with only its main program
# replaced by one built from the same commit plus unattended.patch.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
out=${1:?usage: build.sh OUTPUT_DIRECTORY}
. "$here/pin.env"
work=$(mktemp -d)
trap 'hdiutil detach -quiet "$work/dmg" 2>/dev/null || true; rm -rf "$work"' EXIT
base=https://github.com/aurora-silicon/aurora-installer

git clone -q --depth 1 --branch "$AURORA_TAG" "$base" "$work/src"
[[ $(git -C "$work/src" rev-parse HEAD) == "$AURORA_COMMIT" ]] || { echo "tag moved" >&2; exit 1; }
git -C "$work/src" apply "$here/unattended.patch"
if [[ -d $here/tests ]]; then cp "$here"/tests/*.swift "$work/src/macOS/Tests/AuroraAppleInstallerAppTests/"; fi
cd "$work/src/macOS"
[[ -z ${AURORA_TESTS:-} ]] || xcrun swift test --filter "$AURORA_TESTS"
xcrun swift build -c release --arch arm64 --product AuroraAppleInstallerApp
binary=$(xcrun swift build -c release --arch arm64 --show-bin-path)/AuroraAppleInstallerApp

curl -fsSL --retry 4 -o "$work/app.dmg" "$base/releases/download/$AURORA_TAG/$AURORA_DMG"
echo "$AURORA_DMG_SHA256  $work/app.dmg" | shasum -a 256 -c -
mkdir "$work/dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/dmg" "$work/app.dmg"
mkdir -p "$out"
ditto "$work/dmg/Aurora Installer.app" "$out/Aurora Installer.app"
app="$out/Aurora Installer.app"
executable=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")
cp "$binary" "$app/Contents/MacOS/$executable"
strip -x "$app/Contents/MacOS/$executable"
codesign --force --sign - "$app/Contents/MacOS/$executable" 2>/dev/null || codesign --force --sign - "$app"
echo "built $app ($executable, Aurora $AURORA_TAG)"
