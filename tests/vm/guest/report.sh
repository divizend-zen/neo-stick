#!/bin/bash
# Runs inside the started Linux and prints facts for run.py. It changes nothing.
user=$(cat /run/neo-test/user)
say() { printf '\nNEO-REPORT %s\n' "$*" > /dev/ttyAMA0; }
once() { [[ -e /run/neo-test/said-$1 ]] || { : > "/run/neo-test/said-$1"; shift; say "$@"; }; }
# busybox has no "pgrep -u".
runs() { local p; for p in /proc/[0-9]*; do [[ $(cat "$p/comm" 2>/dev/null) == "$1" && $(stat -c %U "$p" 2>/dev/null) == "$user" ]] && return 0; done; return 1; }
# A session can run in the background while the sign-in screen is still the one people see.
on_screen() { [[ $(loginctl show-session "$(loginctl show-seat seat0 -p ActiveSession --value)" -p Name --value) == "$user" ]]; }
say "root-mounted $(findmnt -rn -o FSROOT /)"
while sleep 5; do
  if systemctl is-active -q display-manager.service; then once greeter greeter active; fi
  if on_screen && runs gnome-shell && journalctl -b -o cat "_UID=$(id -u "$user")" | grep -q 'Reached target GNOME Session Manager is ready'; then
    once desktop desktop GNOME "$user"
  elif on_screen && runs Hyprland && compgen -G "/run/user/$(id -u "$user")/wayland-*" >/dev/null; then
    once desktop desktop Hyprland "$user"
  fi
  if journalctl -b -o cat -t aurora-firstboot | grep -q 'the owner password now unlocks the disk; the temporary key is gone'; then
    once rekeyed rekeyed yes
  fi
  if [[ -e /run/neo-test/said-greeter && ! -e /run/neo-test/said-facts ]]; then
    : > /run/neo-test/said-facts
    say "mode $(journalctl -b -o cat -t aurora-firstboot | sed -n 's/^first-boot mode: //p' | tail -1)"
    say "mounts $(findmnt -rn -o FSROOT /) $(findmnt -rn -o FSROOT /home)"
    say "groups $(id -nG "$user" 2>&1)"
    say "name $(getent passwd "$user" | cut -d: -f5)"
    say "language $(sed -n 's/^LANG=//p' /etc/locale.conf | tr -d '"')"
    say "keyboard $(localectl status | sed -n 's/^ *X11 Layout: //p')"
    say "zone $(timedatectl show -p Timezone --value)"
    say "wifi $(nmcli -g NAME,TYPE connection show | grep -c '^neo-stick\|:802-11-wireless$')"
    say "esp-leftover $(find /boot/efi/neo-stick /boot/efi/EFI -path '*neo-stick*' 2>/dev/null | wc -l)"
    say "secrets-left $(find /run/neo-owner -name owner.conf 2>/dev/null | wc -l)"
    say "selinux $(getenforce 2>/dev/null)"
    say "failed $(systemctl --failed --no-legend --plain | awk '{ print $1 }' | tr '\n' ' ')"
    say "home $(stat -c '%U %a' "$(getent passwd "$user" | cut -d: -f6)") $(ls -dZ "$(getent passwd "$user" | cut -d: -f6)" | cut -d' ' -f1)"
    journalctl -b -u neo-owner.service -o cat --no-pager | sed 's/^/NEO-OWNER /' > /dev/ttyAMA0
    say 'facts done'
  fi
  if [[ -e /run/neo-test/triple && -e /run/neo-test/said-rekeyed ]]; then
    if [[ -e /var/lib/aurora/firstboot/omarchy-ready ]]; then
      once menu menu ready
    elif systemctl is-failed -q neo-omarchy.service; then
      journalctl -b -u neo-omarchy.service -o cat --no-pager > /dev/ttyAMA0
      once menu menu failed
    else
      continue
    fi
  fi
  if [[ -e /run/neo-test/off ]]; then exit 0; fi
  if [[ -e /run/neo-test/said-rekeyed && -e /run/neo-test/said-desktop ]] ||
     [[ -e /run/neo-test/second && -e /run/neo-test/said-desktop ]]; then
    : > /run/neo-test/off; sleep 180; say off;  # run.py takes its picture of the desktop now.
    systemctl poweroff
  fi
done
