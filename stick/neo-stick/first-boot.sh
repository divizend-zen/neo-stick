#!/bin/bash
# Part 2, in macOS: launchd runs this as root at every start until it is done.
# Each stage is written to disk before it begins, so a power cut or the
# restarts of a macOS update resume where they stopped.
#   user -> network -> update -> settle -> linux -> preset -> finish
# If the Mac's owner can't be created, Apple's usual setup comes back.
set -u
here=${NEO_HOME:-/private/var/neo-stick}
root=${NEO_ROOT:-}
minimum_macos=27.2
export PATH=${NEO_PATH:-/usr/bin:/bin:/usr/sbin:/sbin} HOME=${NEO_USER_HOME:-/var/root}
pause() { sleep "${NEO_PAUSE:-$1}"; }

stage() { cat "$here/stage"; }
go() { printf '%s\n' "$1" > "$here/stage.new" && sync && mv -f "$here/stage.new" "$here/stage" && sync; log "stage $1"; }
log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
setting() { sed -n "s/^$1=//p" "$here/settings.txt" | tr -d '\r' | head -1; }
password() { cat "$here/password"; }
count() { # count NAME: how often this was called, kept across restarts
  local n; n=$(($(cat "$here/count-$1" 2>/dev/null || echo 0) + 1)); printf '%s\n' "$n" > "$here/count-$1"; echo "$n"
}

# The text under the clock of the sign-in screen, the only thing a person sees.
banner() {
  defaults write "$root/Library/Preferences/com.apple.loginwindow" LoginwindowText "$1"
  # Nobody is signed in: restarting the sign-in screen shows the new text.
  [ "$(stat -f %Su /dev/console 2>/dev/null)" != root ] || killall loginwindow 2>/dev/null || true
}
copy_log_to_stick() {
  local volume
  for volume in "$root"/Volumes/*; do
    [ -f "$volume/neo-stick/first-boot.sh" ] || continue
    cp "$root/private/var/log/neo-stick.log" "$volume/neo-stick-log-macos.txt" 2>/dev/null || true
  done
}
retire() { # secrets and the job go, whatever happened
  rm -rf "$here/password" "$here/settings.txt" "$here/app" "$here/preset"
  rm -f "$root/Library/LaunchDaemons/com.divizend.neo-stick.plist"
  pmset -a disablesleep 0 >/dev/null 2>&1 || true
  sync
}
stop() {
  log "stopped in stage $(stage): $*"
  copy_log_to_stick
  banner "Setup stopped: $* macOS works, sign in with your password."
  retire
  exit 1
}

wait_for_charger() {
  local shown=0
  until pmset -g batt | grep -q "AC Power"; do
    [ $shown = 1 ] || banner "Please plug in the charger. Setup continues by itself."
    shown=1; pause 20
  done
  [ $shown = 0 ] || banner "This Mac is being set up. Please leave it alone."
}
online() { curl -fsS -m 15 -o /dev/null https://www.apple.com/library/test/success.html 2>/dev/null; }

make_user() {
  local name; name=$(setting USER_NAME)
  if ! id "$name" >/dev/null 2>&1; then
    password | bash "$here/mkuser.sh" --account-name "$name" --full-name "$(setting FULL_NAME)" \
      --stdin-password --administrator --skip-setup-assistant --do-not-confirm --suppress-status-messages
  fi
  if id "$name" >/dev/null 2>&1 && sysadminctl -secureTokenStatus "$name" 2>&1 | grep -q ENABLED; then
    return 0
  fi
  if id "$name" >/dev/null 2>&1; then stop "The Mac's owner has no secure token."; fi
  log "the owner could not be created: back to Apple's own setup"
  copy_log_to_stick
  # First, so that a power cut can't leave a Mac without an owner and without setup.
  rm -f "$root/private/var/db/.AppleSetupDone"; sync
  retire
  reboot; exit 1
}

# What Apple's setup would have asked first: language, keyboard and time zone,
# for the sign-in screen, for the owner and for everybody who comes later.
localize() {
  local locale layout number name file key
  locale=$(setting LINUX_LANGUAGE); locale=${locale%%.*}
  layout=$(setting MAC_KEYBOARD_NAME); number=$(setting MAC_KEYBOARD_ID); name=$(setting USER_NAME)
  for file in "$root/Library/Preferences" "$root/Users/$name/Library/Preferences"; do
    mkdir -p "$file"
    if [ -n "$locale" ]; then
      defaults write "$file/.GlobalPreferences" AppleLanguages -array "$(printf '%s' "$locale" | tr _ -)"
      defaults write "$file/.GlobalPreferences" AppleLocale "$locale"
    fi
    [ -z "$layout" ] || [ -z "$number" ] || for key in AppleEnabledInputSources AppleSelectedInputSources; do
      defaults write "$file/com.apple.HIToolbox" $key -array \
        "<dict><key>InputSourceKind</key><string>Keyboard Layout</string><key>KeyboardLayout ID</key><integer>$number</integer><key>KeyboardLayout Name</key><string>$layout</string></dict>"
    done
  done
  chown -R "$name" "$root/Users/$name/Library/Preferences"
  systemsetup -settimezone "$(setting TIME_ZONE)" >/dev/null 2>&1 || log "the time zone was not set"
}

join_network() {
  local device wifi tries=0
  wifi=$(setting WIFI_NAME)
  device=$(networksetup -listallhardwareports | awk '/Hardware Port: Wi-Fi/ { getline; print $2 }')
  until online; do
    tries=$((tries + 1))
    [ $tries -le 20 ] || stop "No internet. Is the Wi-Fi \"$wifi\" in reach?"
    if [ -n "$wifi" ] && [ -n "$device" ]; then
      networksetup -setairportpower "$device" on >/dev/null 2>&1
      networksetup -setairportnetwork "$device" "$wifi" "$(setting WIFI_PASSWORD)" >/dev/null 2>&1
    fi
    pause 15
  done
}

at_least() { # at_least 27.10 27.2
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$2" ]
}
# "label<TAB>version" of the newest macOS that softwareupdate offers.
offered_macos() {
  softwareupdate -l 2>/dev/null | awk '
    /^\* Label: / { label = substr($0, 10); next }
    /Title: macOS/ && label != "" {
      if (match($0, /Version: [0-9.]+/)) print label "\t" substr($0, RSTART + 9, RLENGTH - 9)
      label = "" }' | sort -t"$(printf '\t')" -k2,2 | awk -F'\t' '
    { split($2, v, "."); n = v[1] * 1000000 + v[2] * 1000 + v[3]; if (n >= best) { best = n; line = $0 } }
    END { if (line != "") print line }'
}
update_macos() {
  local offer label version attempt name installer
  if at_least "$(sw_vers -productVersion)" "$minimum_macos"; then return 0; fi
  attempt=$(count update)
  [ "$attempt" -le 4 ] || stop "macOS could not be updated to $minimum_macos."
  wait_for_charger
  banner "macOS is being updated. Please leave the Mac alone; it restarts by itself."
  name=$(setting USER_NAME)
  offer=$(offered_macos); label=${offer%%$'\t'*}; version=${offer##*$'\t'}
  log "macOS $(sw_vers -productVersion), offered: ${offer:-nothing}, attempt $attempt"
  if [ "$attempt" -le 2 ] && [ -n "$label" ] && at_least "$version" "$minimum_macos"; then
    password | softwareupdate -i "$label" -R --agree-to-license --user "$name" --stdinpass
  else
    softwareupdate --fetch-full-installer
    installer=$(ls -d "$root"/Applications/Install\ macOS*.app 2>/dev/null | tail -1)
    [ -z "$installer" ] || password | "$installer/Contents/Resources/startosinstall" \
      --agreetolicense --nointeraction --forcequitapps --user "$name" --stdinpass
  fi
  # The update restarts the Mac by itself. If it didn't, start over.
  pause 1800
  reboot; exit 0
}

install_linux() {
  local app executable line status
  wait_for_charger
  banner "Linux is being installed. Please leave the Mac alone."
  mkdir -p "$here/app" && tar -xf "$here/aurora.tar" -C "$here/app" || stop "The Linux installer is damaged."
  app=$here/app/Aurora\ Installer.app
  executable="$app/Contents/MacOS/$(defaults read "$app/Contents/Info" CFBundleExecutable)"
  mkdir -p "$here/preset"; : > "$here/linux-status"
  { password | "$executable" --unattended --owner "$(setting USER_NAME)" --profile fedora-gnome \
      --keyboard "$(setting MAC_KEYBOARD)" 2>&1; echo $? > "$here/linux-status"; } |
    while IFS= read -r line; do
      case $line in
        "PERCENT "*0) banner "Linux is being downloaded: ${line#PERCENT }%. Please leave the Mac alone." ;;
        "PERCENT "*) ;;
        # Only from here on does the disk change; before that, a new try is safe.
        "STEP install") go linux-running; banner "Linux is being installed. Please leave the Mac alone and the lid open." ;;
        *) log "aurora: $line" ;;
      esac
    done
  status=$(cat "$here/linux-status")
  [ "$status" = 0 ] || stop "Linux could not be installed."
}

main() {
  [ "$(id -u)" = 0 ] || [ -n "${NEO_ROOT:-}" ] || { echo "root only" >&2; exit 1; }
  log "start in stage $(stage), macOS $(sw_vers -productVersion)"
  caffeinate -dims -w $$ >/dev/null 2>&1 &
  pmset -a disablesleep 1 >/dev/null 2>&1 || true
  while :; do
    case $(stage) in
      user) make_user; localize || log "language and keyboard were not set"; banner "This Mac is being set up. Please leave it alone."; go network ;;
      network) join_network; go update ;;
      update) join_network; update_macos; go settle ;;
      # Aurora wants one more start after an update before it changes the disk.
      settle) go linux; reboot; exit 0 ;;
      linux) join_network; install_linux; go preset ;;
      # The Mac went off while the disk was being changed: a person has to look.
      linux-running)
        if [ "$(cat "$here/linux-status" 2>/dev/null)" = 0 ]; then go preset; continue; fi
        stop "The Mac was interrupted while Linux was being installed." ;;
      preset) bash "$here/linux-preset.sh" "$here" || log "no preset: Linux will ask its own questions"; go finish ;;
      finish)
        copy_log_to_stick
        defaults delete "$root/Library/Preferences/com.apple.loginwindow" LoginwindowText 2>/dev/null || true
        retire; log "done"; shutdown -h now; exit 0 ;;
      *) stop "Unknown stage." ;;
    esac
  done
}
[ -n "${NEO_TEST:-}" ] || main
