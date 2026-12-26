#!/bin/bash
# try.sh APP: starts the app that build.sh made, on any Mac that isn't a MacBook Neo. Without a window it has to look at the Mac and refuse
# it, and it may neither install for somebody who isn't root nor show the password it is given.
set -euo pipefail
app=$1
exe="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
status=0; out=$("$exe" --unattended --check 2>&1) || status=$?
echo "$out"; echo "status $status"
grep -q '^STEP inspect' <<< "$out" && [[ $status -eq 1 ]]
status=0; out=$(echo secret-pw | "$exe" --unattended --owner runner 2>&1) || status=$?
echo "${out//secret-pw/THE PASSWORD}"; echo "status $status"
grep -q 'has to run as root' <<< "$out" && [[ $status -eq 1 && $out != *secret-pw* ]]
