#!/usr/bin/env bash
# package.sh AURORA_APP OUTPUT.zip: everything the Windows computer needs, in one ZIP.
# AURORA_APP is the "Aurora Installer.app" folder that aurora/build.sh made on a Mac.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=$1
out=$(realpath -m "$2")
# mkuser (MIT, Free Geek) creates the owner of the Mac. Its licence is in the file.
mkuser=https://raw.githubusercontent.com/freegeek-pdx/mkuser/3a9e3c2e594bb15f7a9117cffcfbaff1abbf343d/mkuser.sh
mkuser_sha256=a5aa961955056544ef99c01cfa4b7aadde0df8db7b69dfd485fcb45ca4ac4a6d
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
[[ -d $app/Contents/MacOS && $(basename "$app") == "Aurora Installer.app" ]] || { echo "not the app: $app" >&2; exit 1; }

mkdir -p "$work/files"
cp "$here/windows/Prepare the stick.cmd" "$work/"
cp "$here/windows/prepare.ps1" "$work/files/"
cp -R "$here/stick" "$work/files/stick"
curl -fsSL --retry 4 -o "$work/files/stick/neo-stick/mkuser.sh" "$mkuser"
echo "$mkuser_sha256  $work/files/stick/neo-stick/mkuser.sh" | sha256sum -c --quiet -
# A FAT32 stick can't hold the app's file permissions, so it travels as an archive.
tar -C "$(dirname "$app")" --owner=0 --group=0 --numeric-owner -cf "$work/files/stick/neo-stick/aurora.tar" "Aurora Installer.app"
rm -f "$out"
(cd "$work" && find . -type f | LC_ALL=C sort | zip -q -X "$out" -@)
unzip -tq "$out"
