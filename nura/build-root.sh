#!/usr/bin/env bash
# build-root.sh AURORA_ROOT_IMG OUTPUT_IMG WORK_DIR (as root in a Debian container, without privileges)
#
# NURA (nura.eco, until September 2026 postmarketOS) has no image for the
# MacBook Neo: its Mac package covers the M-series with the Asahi kernel. So
# this builds one from NURA's own signed packages and puts it where Aurora's
# image has Fedora. Aurora's kernel, start chain and disk encryption stay,
# because only they run on this Mac.
#
# The result is a drop-in root.img: same file system ID, same "root" volume.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source=$1 output=$2 work=$3
release=v26.12 alpine=v3.25
platform_commit=bdbae12d9a8d023a279682876e98b0ac82899832
root=$work/nura/root
mkdir -p "$root" "$work/fedora"

say() { printf '== %s\n' "$*"; }

say "Aurora's kernel modules and firmware"
uuid=$(blkid -p -s UUID -o value "$source")
btrfs restore -i -S -m --path-regex '^/(|root(|/usr(|/lib(|/(modules|firmware|aurora)(|/.*))))|root(|/etc(|/aurora(|/.*)))|root(|/boot))$' "$source" "$work/fedora" > "$work/restore.log" 2>&1 || { tail -5 "$work/restore.log"; exit 1; }
kernel=$(ls "$work/fedora/root/usr/lib/modules")
[[ $kernel == *aurora* && $kernel != *$'\n'* ]] || { echo "expected one Aurora kernel, found: $kernel"; exit 1; }
du -sh "$work/fedora/root/usr/lib/modules" "$work/fedora/root/usr/lib/firmware"
ls -R "$work/fedora/root/etc/aurora"
say "kernel $kernel, root $uuid"

say "NURA $release"
install -d "$root/etc/apk/keys"
cp "$here"/keys/* "$root/etc/apk/keys/"
cat > "$root/etc/apk/repositories" <<EOF
https://mirror.nura.eco/postmarketos/extra-repos/systemd/$release
https://mirror.nura.eco/postmarketos/$release
https://dl-cdn.alpinelinux.org/alpine/$alpine/main
https://dl-cdn.alpinelinux.org/alpine/$alpine/community
EOF
mkdir -p "$work/apk"
index=https://dl-cdn.alpinelinux.org/alpine/$alpine/main
tool=$(curl -fsSL "$index/$(uname -m)/" | grep -o 'apk-tools-static-[0-9][^"<>]*\.apk' | sort -u | tail -n 1)
curl -fsSL "$index/$(uname -m)/$tool" | tar -xz -C "$work/apk" sbin/apk.static 2>/dev/null
apk() { "$work/apk/sbin/apk.static" --arch aarch64 --root "$root" --no-interactive "$@"; }
packages=$(sed 's/#.*//' "$here/packages")
apk --initdb add
# Unpack everything first; the packages' own scripts need the finished system.
# shellcheck disable=SC2086
apk add --no-scripts $packages | tail -3

say "run the packages' scripts"
emulator=$(command -v qemu-aarch64-static || command -v qemu-aarch64)
inside() { proot -0 -q "$emulator" -r "$root" -b /dev -b /proc -b /etc/resolv.conf -w / /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root "$@"; }
# proot's shortcut through seccomp doesn't survive every container's own filter.
export PROOT_NO_SECCOMP=1
ls -la "$root/bin" "$root/bin/busybox" "$root/lib" "$emulator"; file -L "$emulator" 2>/dev/null || true
"$emulator" -L "$root" "$root/bin/busybox" uname -m || echo "emulator alone: exit $?"
proot -0 -r / /bin/true || echo "proot alone: exit $?"
proot -v 1 -0 -q "$emulator" -r "$root" -w / /bin/busybox uname -m || echo "both: exit $?"
inside /bin/busybox uname -m
inside /bin/busybox --install -s || true
inside /sbin/apk fix --reinstall --no-interactive 2>&1 | tail -40

say "what is there now"
du -sh "$root"
inside /usr/bin/env ls -la /sbin/init /usr/lib/systemd/systemd || true
inside /bin/busybox sh -c 'systemctl --version; gnome-shell --version; bash --version | head -1; python3 --version; cryptsetup --version; getent group wheel; ls /etc/pam.d | tr "\n" " "; cat /etc/os-release'
