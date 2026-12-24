#!/bin/bash
# Gives the freshly installed Linux its owner, language, keyboard, time zone and
# Wi-Fi, so that it starts at its sign-in screen instead of asking.
#
# The signed image stays as it is. Only the small FAT partition Linux starts
# from changes: it gets one extra start file (neo-stick/owner.img), and grub.cfg
# passes it along through the image's own $tuned_initrd slot. Linux removes both
# at its first start (linux/neo-owner/owner.sh). The password travels only as a SHA-512 crypt hash.
set -eu
here=$1
setting() { sed -n "s/^$1=//p" "$here/settings.txt" | tr -d '\r' | head -1; }

# glibc's SHA-512 crypt ($6$) with nothing but openssl, which macOS has. Bytes
# are kept as hex because bash can't hold a NUL.
sha512_crypt() { # sha512_crypt PASSWORD SALT [ROUNDS]
  local LC_ALL=C password=$1 salt=$2 rounds=${3:-5000}
  local p s a b c dp ds sp='' ss='' i n lp ls out='' block
  local digits=./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
  hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
  hash() { printf "$(printf '%s' "$1" | sed 's/../\\x&/g')" | openssl dgst -sha512 | sed 's/^.*= *//'; }
  repeat() { local r=''; while [ ${#r} -lt $(($2 * 2)) ]; do r=$r$1; done; printf '%s' "${r:0:$(($2 * 2))}"; }
  p=$(hex "$password"); s=$(hex "$salt"); lp=$((${#p} / 2)); ls=$((${#s} / 2))
  b=$(hash "$p$s$p")
  a=$p$s$(repeat "$b" "$lp")
  i=$lp; while [ $i -gt 0 ]; do if [ $((i & 1)) = 1 ]; then a=$a$b; else a=$a$p; fi; i=$((i >> 1)); done
  a=$(hash "$a")
  dp=''; i=0; while [ $i -lt "$lp" ]; do dp=$dp$p; i=$((i + 1)); done
  sp=$(repeat "$(hash "$dp")" "$lp")
  ds=''; i=0; n=$((16 + 0x${a:0:2})); while [ $i -lt $n ]; do ds=$ds$s; i=$((i + 1)); done
  ss=$(repeat "$(hash "$ds")" "$ls")
  i=0
  while [ $i -lt "$rounds" ]; do
    c=''
    if [ $((i & 1)) = 1 ]; then c=$sp; else c=$a; fi
    [ $((i % 3)) = 0 ] || c=$c$ss
    [ $((i % 7)) = 0 ] || c=$c$sp
    if [ $((i & 1)) = 1 ]; then c=$c$a; else c=$c$sp; fi
    a=$(hash "$c"); i=$((i + 1))
  done
  byte() { printf '%d' "0x${a:$(($1 * 2)):2}"; }
  encode() { local w=$1 k=$2; while [ "$k" -gt 0 ]; do out=$out${digits:$((w & 63)):1}; w=$((w >> 6)); k=$((k - 1)); done; }
  for block in '0 21 42' '22 43 1' '44 2 23' '3 24 45' '25 46 4' '47 5 26' '6 27 48' '28 49 7' \
    '50 8 29' '9 30 51' '31 52 10' '53 11 32' '12 33 54' '34 55 13' '56 14 35' '15 36 57' \
    '37 58 16' '59 17 38' '18 39 60' '40 61 19' '62 20 41'; do
    set -- $block; encode $((($(byte "$1") << 16) | ($(byte "$2") << 8) | $(byte "$3"))) 4
  done
  encode "$(byte 63)" 2
  if [ "$rounds" = 5000 ]; then printf '$6$%s$%s\n' "$salt" "$out"
  else printf '$6$rounds=%s$%s$%s\n' "$rounds" "$salt" "$out"; fi
}

make_owner_image() { # make_owner_image OUTPUT
  local tree=$here/preset/tree salt key
  rm -rf "$tree"; mkdir -p "$tree"
  cp -R "$here/linux/." "$tree/"
  mkdir -p "$tree/etc/systemd/system/initrd.target.wants"
  ln -s ../neo-owner-handover.service "$tree/etc/systemd/system/initrd.target.wants/neo-owner-handover.service"
  salt=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  {
    for key in USER_NAME FULL_NAME LINUX_LANGUAGE LINUX_KEYBOARD TIME_ZONE WIFI_NAME WIFI_PASSWORD; do
      printf '%s=%s\n' "$key" "$(setting "$key")"
    done
    printf 'PASSWORD_HASH=%s\n' "$(sha512_crypt "$(cat "$here/password")" "$salt")"
  } > "$tree/neo-owner/owner.conf"
  chmod 755 "$tree" "$tree/etc" "$tree/etc/systemd" "$tree/etc/systemd/system" "$tree/etc/systemd/system/initrd.target.wants"
  chmod 700 "$tree/neo-owner"; chmod 600 "$tree/neo-owner/owner.conf"
  chmod 644 "$tree"/etc/systemd/system/*.service "$tree/neo-owner/neo-owner.service"
  (cd "$tree" && find . ! -name . ! -name '._*' ! -name .DS_Store | LC_ALL=C sort | cpio -o -H newc 2>/dev/null) > "$1"
  rm -rf "$tree"
}

# Aurora's grub.cfg finds the start partition and then hands over to the main
# configuration. For the one start with owner.img, start the entry directly.
patch_grub() { # patch_grub GRUB_CFG: 0 when changed or already done
  local config=$1
  if grep -q '^# neo-stick begin$' "$config"; then return 0; fi
  [ "$(grep -c '^  configfile (\$root)/grub2/grub.cfg$' "$config")" = 1 ] || return 1
  awk '
    $0 == "  configfile ($root)/grub2/grub.cfg" {
      print "# neo-stick begin"
      print "  if test -f \"($aurora_esp)/neo-stick/owner.img\"; then"
      print "    set boot=\"$aurora_esp\""
      print "    set tuned_params=\"\""
      print "    set tuned_initrd=\"($aurora_esp)/neo-stick/owner.img\""
      print "    export boot tuned_params tuned_initrd"
      print "    set default=0"
      print "    set timeout=0"
      print "    insmod blscfg"
      print "    blscfg"
      print "  else"
      print "# neo-stick else"
      print
      print "# neo-stick fi"
      print "  fi"
      print "# neo-stick end"
      next }
    { print }' "$config" > "$here/preset/grub.cfg"
  cp "$here/preset/grub.cfg" "$config"
}

preset() { # preset ESP_MOUNT
  local esp=$1 config
  mkdir -p "$esp/neo-stick" "$here/preset"
  make_owner_image "$here/preset/owner.img"
  # The image first: without it the changed grub.cfg starts Linux as usual.
  cp "$here/preset/owner.img" "$esp/neo-stick/owner.img"
  cmp -s "$here/preset/owner.img" "$esp/neo-stick/owner.img"
  for config in "$esp/EFI/fedora/grub.cfg" "$esp/EFI/BOOT/grub.cfg"; do patch_grub "$config"; done
  sync
}

main() {
  local partition mount=$here/preset/esp
  mkdir -p "$mount"
  for partition in $(diskutil list internal | awk '$2 == "EFI" { print $NF }'); do
    diskutil mount -mountPoint "$mount" "$partition" >/dev/null 2>&1 || continue
    if [ -f "$mount/omarchy/install.conf" ] && [ -f "$mount/EFI/fedora/grub.cfg" ]; then
      if preset "$mount"; then diskutil unmount "$mount" >/dev/null; return 0; fi
      rm -rf "$mount/neo-stick"
    fi
    diskutil unmount "$mount" >/dev/null 2>&1 || true
  done
  echo "no Linux start partition could be prepared" >&2
  return 1
}
[ -n "${NEO_TEST:-}" ] || main
