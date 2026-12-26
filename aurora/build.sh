#!/bin/bash
# Builds "Aurora Installer.app" with the unattended mode, on a Mac: the official
# release app, checked against its published SHA-256, with only its main program
# replaced by one built from the same commit plus unattended.patch, and with the
# profile of our NURA image (nura/payload.py) next to Aurora's own profiles.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
out=${1:?usage: build.sh OUTPUT_DIRECTORY [PROFILE_DIRECTORY]}
profile=${2:-}
arch=${ARCH:-arm64}  # x86_64: the same program for an Intel Mac, to try it there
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
xcrun swift build -c release --arch "$arch" --product AuroraAppleInstallerApp
binary=$(xcrun swift build -c release --arch "$arch" --show-bin-path)/AuroraAppleInstallerApp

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
if [[ -n $profile ]]; then
  [[ -f $profile/catalog.json.sig && $(basename "$profile") == nura-gnome ]] || { echo "not the NURA profile: $profile" >&2; exit 1; }
  ditto "$profile" "$app/Contents/Resources/Release/Profiles/nura-gnome"
fi
# Seals the program and the resources again. The helper inside keeps Aurora's signature.
codesign --force --sign - "$app"
echo "built $app ($executable, Aurora $AURORA_TAG)"
