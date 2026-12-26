#!/bin/bash
# Part 1, in recoveryOS: runs when the stick's icon is chosen on the startup
# screen. It asks for a password and puts part 2 on the Mac, which macOS runs
# by itself at its next start. A Mac that somebody already uses is refused.
# recoveryOS has bash 3.2 and few tools: keep to diskutil, cp, chmod and friends.
set -u
stick=${NEO_STICK:-$(cd "$(dirname "$0")/../../.." && pwd -P)}
files=$stick/neo-stick
log=$stick/neo-stick-log.txt

say() { printf '%s\n' "$*"; }
note() { printf '%s recovery: %s\n' "$(date '+%F %T')" "$*" >> "$log" 2>/dev/null; }
stop() {
  note "stopped: $*"
  say; say "  Nothing was changed."; say "  $*"; say
  say "  Switch the Mac off by holding the power button."
  exit 1
}

# The Data volume of the one macOS inside this Mac, as "disk3s5".
data_volumes() {
  diskutil apfs list internal 2>/dev/null |
    sed -n 's/^.*APFS Volume Disk (Role): *\(disk[0-9]*s[0-9]*\) (Data).*$/\1/p'
}
mount_point() { diskutil info "$1" 2>/dev/null | sed -n 's/^ *Mount Point: *\(\/.*\)$/\1/p'; }

# Somebody's account: a local user whose home folder is in /Users.
has_people() {
  local record
  [ ! -e "$1/private/var/db/.AppleSetupDone" ] || return 0
  for record in "$1"/private/var/db/dslocal/nodes/Default/users/*.plist; do
    [ -e "$record" ] || continue
    case ${record##*/} in _* | root.plist | daemon.plist | nobody.plist) ;; *) return 0 ;; esac
  done
  return 1
}

# Only keys that type the same on US, UK and German keyboards: the keyboard
# layout here can differ from the one macOS and Linux use later.
password_problem() {
  case $1 in *[!a-xA-X0-9]*) echo "Please use only the letters a to x and numbers."; return ;; esac
  [ ${#1} -ge 8 ] || echo "Please use at least 8 characters."
}

ask_password() {
  local again problem
  while :; do
    say; say "  Choose a password for this Mac: at least 8 letters (a to x) or numbers."
    say "  You won't see anything while you type. Press Enter at the end."
    printf '  Password: '; IFS= read -r -s password || exit 1; say
    problem=$(password_problem "$password")
    if [ -n "$problem" ]; then say "  $problem"; continue; fi
    printf '  Once more: '; IFS= read -r -s again || exit 1; say
    [ "$password" != "$again" ] || return 0
    say "  The two passwords were different."
  done
}

setting() { sed -n "s/^$1=//p" "$files/settings.txt" | tr -d '\r' | head -1; }

# Windows doesn't give the Wi-Fi password to every program (WIFI_ASK=yes). It
# is shown while it is typed: the keyboard here can type other characters than
# the keys show, and macOS couldn't go online later with a wrong one.
ask_wifi() {
  local answer
  while :; do
    wifi=$(setting WIFI_NAME); say
    while [ -z "$wifi" ]; do printf '  Name of your Wi-Fi: '; IFS= read -r wifi || exit 1; done
    say "  Password of the Wi-Fi \"$wifi\". If it has none, just press Enter."
    printf '  Wi-Fi password: '; IFS= read -r wifi_password || exit 1
    if [ -n "$wifi_password" ] && { [ ${#wifi_password} -lt 8 ] || [ ${#wifi_password} -gt 63 ]; }; then
      say "  A Wi-Fi password has 8 to 63 characters."; continue
    fi
    say "  The Mac will use the Wi-Fi \"$wifi\" with ${wifi_password:-no password}"
    printf '  Press Enter if that is right, or type n: '; IFS= read -r answer || exit 1
    case $answer in [nN]*) ;; *) return 0 ;; esac
  done
}

main() {
  printf '\033[2J\033[H'
  say; say "  Set up this Mac with macOS and Linux"; say
  [ -f "$files/first-boot.sh" ] && [ -f "$files/settings.txt" ] ||
    stop "Files are missing on the stick. Prepare it again on the Windows computer."
  local volumes data target
  volumes=$(data_volumes)
  [ -n "$volumes" ] || stop "No macOS was found on this Mac."
  [ "$(printf '%s\n' "$volumes" | wc -l | tr -d ' ')" = 1 ] ||
    stop "This Mac has more than one macOS."
  data=$(mount_point "$volumes")
  if [ -z "$data" ]; then
    diskutil mount "$volumes" > /dev/null 2>&1 ||
      stop "This Mac's disk is locked, so somebody already uses it."
    data=$(mount_point "$volumes")
  fi
  [ -n "$data" ] && [ -d "$data/private/var/db" ] || stop "This Mac's disk can't be read."
  ! has_people "$data" || stop "This Mac has already been set up. The stick is only for new Macs."
  note "found a new macOS on $volumes"
  ask_password
  wifi=; wifi_password=
  [ "$(setting WIFI_ASK)" != yes ] || ask_wifi

  say; say "  Copying. This takes a minute or two..."
  target=$data/private/var/neo-stick
  rm -rf "$target"
  umask 077
  mkdir -p "$target" "$data/Library/LaunchDaemons" &&
    cp -R "$files/." "$target/" &&
    { [ -z "$wifi" ] || {
      sed '/^WIFI_/d' "$files/settings.txt" > "$target/settings.txt" &&
        printf 'WIFI_NAME=%s\nWIFI_PASSWORD=%s\n' "$wifi" "$wifi_password" >> "$target/settings.txt"
    }; } &&
    printf '%s\n' "$password" > "$target/password" &&
    printf 'user\n' > "$target/stage" ||
    { rm -rf "$target"; stop "The files could not be copied to the Mac."; }
  unset password wifi_password
  chown -R 0:0 "$target"; chmod 700 "$target" "$target"/*.sh; chmod 600 "$target/password"
  # Last, so that an interrupted copy leaves a Mac that simply starts its usual setup.
  cp "$files/com.divizend.neo-stick.plist" "$data/Library/LaunchDaemons/" &&
    chown 0:0 "$data/Library/LaunchDaemons/com.divizend.neo-stick.plist" &&
    chmod 644 "$data/Library/LaunchDaemons/com.divizend.neo-stick.plist" &&
    : > "$data/private/var/db/.AppleSetupDone" &&
    chown 0:0 "$data/private/var/db/.AppleSetupDone" &&
    rm -f "$data/private/var/db/.AppleSetupTermsOfService" || {
      rm -rf "$target" "$data/Library/LaunchDaemons/com.divizend.neo-stick.plist" \
        "$data/private/var/db/.AppleSetupDone"
      stop "The files could not be copied to the Mac."
    }
  sync
  note "part 2 is in place, restarting"
  printf '\033[2J\033[H'
  say; say "  Done. The Mac now works by itself for an hour or longer."
  say "  Leave the charger plugged in and the lid open, and don't press anything."
  say "  When it has switched itself off, continue with step 5 on your sheet."
  sleep "${NEO_PAUSE:-12}"
  "${NEO_RESTART:-reboot}"
}
[ -n "${NEO_TEST:-}" ] || main
