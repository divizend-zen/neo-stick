#!/bin/bash
# In Linux, before Aurora's first-boot setup: create the owner the stick chose.
# Aurora then skips its questions, and the first sign-in also unlocks the disk
# from now on (aurora-firstboot, "pre-provisioned owner"). Safe to run again.
set -euo pipefail
conf=${NEO_CONF:-/run/neo-owner/owner.conf}
root=${NEO_ROOT:-}
esp=$root/boot/efi
setting() { sed -n "s/^$1=//p" "$conf" | head -1; }
relabel() { ! command -v restorecon >/dev/null || restorecon -RF "$@" 2>/dev/null || true; }

name=$(setting USER_NAME)
[[ $name =~ ^[a-z][a-z0-9_-]{0,30}$ ]]
if ! getent passwd "$name" >/dev/null; then
  useradd --create-home --comment "$(setting FULL_NAME)" --groups wheel --shell /bin/bash \
    --password "$(setting PASSWORD_HASH)" "$name"
fi
home=$root$(getent passwd "$name" | cut -d: -f6)
chmod 0700 "$home"  # NURA makes it readable for everyone, Fedora doesn't.
install -d -m 0700 -o "$name" -g "$name" "$home/.config"
# GNOME's welcome screens ask what is already answered here.
printf 'yes\n' > "$home/.config/gnome-initial-setup-done"
chown "$name:$name" "$home/.config/gnome-initial-setup-done"

language=$(setting LINUX_LANGUAGE)
# Fedora lists de_DE.utf8, NURA de_DE. Both know the language by the same first part.
if [[ $language =~ ^[a-z]{2}_[A-Z]{2}\.UTF-8$ ]] && locale -a 2>/dev/null | cut -d. -f1 | grep -qx "${language%%.*}"; then
  printf 'LANG=%s\n' "$language" > "$root/etc/locale.conf"
fi
keyboard=$(setting LINUX_KEYBOARD)
if [[ $keyboard =~ ^[a-z]{2}$ ]]; then
  printf 'KEYMAP=%s\nXKBLAYOUT=%s\n' "$keyboard" "$keyboard" > "$root/etc/vconsole.conf"
  install -d "$root/etc/X11/xorg.conf.d"
  printf 'Section "InputClass"\n        Identifier "system-keyboard"\n        MatchIsKeyboard "on"\n        Option "XkbLayout" "%s"\nEndSection\n' \
    "$keyboard" > "$root/etc/X11/xorg.conf.d/00-keyboard.conf"
fi
zone=$(setting TIME_ZONE)
if [[ $zone =~ ^[A-Za-z_]+(/[A-Za-z_-]+)+$ && -f $root/usr/share/zoneinfo/$zone ]]; then
  ln -sfn "../usr/share/zoneinfo/$zone" "$root/etc/localtime"
fi
wifi=$(setting WIFI_NAME)
if [[ -n $wifi && -d $root/etc/NetworkManager/system-connections ]]; then
  # NetworkManager's key files: a backslash is the only character to escape.
  secret=$(setting WIFI_PASSWORD)
  (
    umask 077
    {
      printf '[connection]\nid=%s\ntype=wifi\n\n[wifi]\nmode=infrastructure\nssid=%s\n' \
        "${wifi//\\/\\\\}" "${wifi//\\/\\\\}"
      [[ -z $secret ]] || printf '\n[wifi-security]\nkey-mgmt=wpa-psk\npsk=%s\n' "${secret//\\/\\\\}"
      printf '\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n'
    } > "$root/etc/NetworkManager/system-connections/neo-stick.nmconnection"
  )
fi
relabel "$home" "$root/etc/passwd" "$root/etc/shadow" "$root/etc/group" "$root/etc/gshadow" \
  "$root/etc/locale.conf" "$root/etc/vconsole.conf" "$root/etc/X11" "$root/etc/localtime" \
  "$root/etc/NetworkManager/system-connections"
sync

# Done. The settings go first: without owner.img, Linux starts as usual even if
# the power fails before the lines in grub.cfg are gone. Only those lines go,
# because Aurora writes this installation's IDs into the same files.
rm -rf "$esp/neo-stick" "$(dirname "$conf")/owner.conf"
sync
for config in "$esp"/EFI/*/grub.cfg; do
  grep -q '^# neo-stick begin$' "$config" || continue
  sed -e '/^# neo-stick begin$/,/^# neo-stick else$/d' -e '/^# neo-stick fi$/,/^# neo-stick end$/d' "$config" > "$config.new"
  sync
  mv -f "$config.new" "$config"
done
sync
