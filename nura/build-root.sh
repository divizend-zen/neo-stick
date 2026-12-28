#!/usr/bin/env bash
# build-root.sh AURORA_ROOT_IMG OUTPUT_IMG WORK_DIR (as root in a Debian container, without privileges)
#
# NURA (nura.eco, until September 2026 postmarketOS) has no image for the
# MacBook Neo: its Mac package covers the M-series with the Asahi kernel. So
# this builds one from NURA's own signed packages and puts it where Aurora's
# image has Fedora. Aurora's kernel, start chain and disk encryption stay,
# because only they run on this Mac.
#
# The result is a drop-in root.img: same file system ID, NURA in "root", Omarchy in "omarchy".
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$3"
source=$(realpath "$1") output=$(realpath -m "$2") work=$(realpath "$3")
release=v26.12 alpine=v3.25
platform_commit=bdbae12d9a8d023a279682876e98b0ac82899832
root=$work/nura/root
mkdir -p "$root" "$work/fedora"

say() { printf '== %s\n' "$*"; }

say "Aurora's kernel modules and firmware"
uuid=$(blkid -p -s UUID -o value "$source")
btrfs restore -i -S -m --path-regex '^/(|root(|/usr(|/lib(|/(modules|firmware|aurora)(|/.*))))|root(|/etc(|/fstab|/aurora(|/.*)))|root(|/boot))$' "$source" "$work/fedora" > "$work/restore.log" 2>&1 || { tail -5 "$work/restore.log"; exit 1; }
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
# Just enough to run NURA's own package manager in there. It installs the rest,
# so that every package's scripts run as on any NURA system.
apk --initdb add --no-scripts alpine-baselayout alpine-keys busybox apk-tools musl ca-certificates-bundle | tail -1
emulator=$(command -v qemu-aarch64-static || command -v qemu-aarch64)
inside() { proot -0 -q "$emulator" -r "$root" -b /dev -b /proc -b /etc/resolv.conf -w / /usr/bin/env -i PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root SYSTEMD_OFFLINE=1 "$@"; }
# proot's shortcut through seccomp doesn't survive every container's own filter.
export PROOT_NO_SECCOMP=1
# /usr/bin/env is one of the links that busybox makes for itself.
proot -0 -q "$emulator" -r "$root" -b /dev -b /proc -w / /bin/busybox --install -s
inside uname -m
inside apk fix --reinstall --no-interactive 2>&1 | grep -E 'ERROR|WARNING|OK:' || true
# shellcheck disable=SC2086
inside apk add --no-interactive $packages > "$work/apk.log" 2>&1 || true
grep -n -B2 -A2 -E 'ERROR|WARNING' "$work/apk.log" || true
tail -n 1 "$work/apk.log"
for package in postmarketos-ui-gnome postmarketos-base-systemd; do inside apk info -e "$package"; done
# NURA keeps all programs in /usr/bin. Its base package does this on every upgrade.
inside merge-usr --bins
for folder in bin sbin lib usr/sbin; do [[ -L $root/$folder ]] || { echo "/$folder is not merged"; exit 1; }; done

say "Aurora's kernel and first-start layer"
fedora=$work/fedora/root
install -d "$root/usr/lib/modules" "$root/usr/lib/firmware"
cp -a "$fedora/usr/lib/modules/$kernel" "$root/usr/lib/modules/"
cp -an "$fedora/usr/lib/firmware/." "$root/usr/lib/firmware/"
git init -q "$work/platform"
git -C "$work/platform" fetch -q --depth 1 https://github.com/aurora-silicon/aurora-platform.git "$platform_commit"
git -C "$work/platform" checkout -q FETCH_HEAD
make -s -C "$work/platform" install-common DESTDIR="$root" PREFIX=/usr
install -d "$root/etc/aurora" "$root/boot/efi"
cp -a "$fedora/etc/aurora/image-layout" "$fedora/etc/aurora/channel" "$root/etc/aurora/"
cp "$fedora/etc/fstab" "$root/etc/fstab"
[[ -x $root/usr/lib/aurora/aurora-firstboot || -n $(find "$root/usr" -name 'aurora-firstboot*' -print -quit) ]] || { echo "aurora-platform was not installed"; exit 1; }
printf 'aurora-btrfs-v1\n' > "$root/usr/lib/aurora/image-format"
install -d -m 0700 "$root/var/lib/aurora/firstboot"
: > "$root/var/lib/aurora/firstboot/pending"
# Aurora rebuilds the initrd with dracut when the keyboard changes. NURA keeps
# Aurora's initrd, so a small tool under dracut's names adds just the keyboard.
install -Dm755 "$here/files/initrd-keyboard" "$root/usr/lib/neo-stick/initrd-keyboard"
install -d "$root/usr/local/bin"
ln -s ../../lib/neo-stick/initrd-keyboard "$root/usr/local/bin/dracut"
ln -s ../../lib/neo-stick/initrd-keyboard "$root/usr/local/bin/lsinitrd"
cat "$root/etc/fstab" "$root/etc/aurora/image-layout"

say "services"
# Alpine starts with busybox. This system starts with systemd.
[[ -x $root/usr/lib/systemd/systemd ]] || { echo "systemd is missing"; exit 1; }
ln -sf ../lib/systemd/systemd "$root/usr/bin/init"
printf 'neo\n' > "$root/etc/hostname"
: > "$root/etc/machine-id"
inside passwd -l root || true
inside systemd-sysusers
# NURA's own choice of services first, then what this Mac needs.
inside systemctl preset-all --preset-mode=enable-only 2>&1 | tail -3
inside systemctl set-default graphical.target
inside systemctl enable gdm.service NetworkManager.service aurora-firstboot.service aurora-gpu-ready.service \
  aurora-recovery-key.service aurora-recovery-key-done.path
install -m644 "$here"/files/neo-omarchy.{path,service} "$root/usr/lib/systemd/system/"
install -m755 "$here"/files/{prepare-omarchy,linux-menu} "$root/usr/lib/neo-stick/"
inside systemctl enable neo-omarchy.path
inside systemctl mask systemd-firstboot.service
# NURA opens SSH with a password, for phones without a keyboard. A laptop doesn't need that.
inside systemctl disable sshd.service || true
inside systemctl list-unit-files --state=enabled --no-legend --no-pager
find "$root/usr/lib/pam.d" "$root/etc/pam.d" "$root/usr/share/pam.d" -name '*gdm*' 2>/dev/null || true
inside /bin/sh -c 'command -v unix_chkpwd logger useradd localectl; ls -la /sbin/unix_chkpwd /lib/security/pam_exec.so /usr/lib/security/pam_exec.so; getent passwd | grep -E "gdm|messagebus|dbus|polkit"; locale -a | grep de_; ls -la /etc/localtime /usr/share/zoneinfo/Europe/Berlin' || true
"$work/apk/sbin/apk.static" --arch aarch64 --root "$root" search dracut mkinitcpio | head || true

say "Omarchy on the same Aurora kernel"
python3 "$here/omarchy.py" "$work/arch"
arch=$work/arch/tree/root
[[ -x $arch/usr/bin/Hyprland && -d $arch/usr/share/omarchy ]]
[[ -z $(ls -A "$work/arch/tree/home") ]]
# The two systems boot from the same boot.img. Keep Arch's packaged
# modules under their own version so pacman still owns the right files.
cp -a "$fedora/usr/lib/modules/$kernel" "$arch/usr/lib/modules/"
for system in "$root" "$arch"; do
  test -s "$system/usr/lib/modules/$kernel/modules.dep"
done
# Use the same firmware tree as NURA, including Aurora's hardware files.
mv "$arch/usr/lib/firmware" "$work/arch/stock-firmware"
cp -a "$root/usr/lib/firmware" "$arch/usr/lib/"
# Refresh after Aurora assigns per-installation UUIDs on first boot.
install -Dm755 "$here/files/omarchy-fstab" "$root/usr/lib/neo-stick/omarchy-fstab"
sh "$here/files/omarchy-fstab" "$root/etc/fstab" > "$arch/etc/fstab"
test -x "$arch/usr/lib/omarchy-aurora/finalize-owners"
unit=/usr/lib/systemd/system/omarchy-aurora-owners.service
test -s "$arch$unit"
install -d "$arch/etc/systemd/system/multi-user.target.wants"
ln -sfn "$unit" "$arch/etc/systemd/system/multi-user.target.wants/"
: > "$arch/etc/machine-id"
say "pack"
rm -rf "$root/var/cache/apk"/* "$root/tmp"/*
install -d "$work/tree/home" "$work/tree/omarchy-home"
mv "$arch" "$work/tree/omarchy"
mv "$root" "$work/tree/root"
# Start at the Aurora baseline of 32 GiB. Keep at least 8 GiB for Btrfs
# metadata, encryption and updates. payload.py publishes the actual size.
used=$(du -s -B1G "$work/tree" | cut -f1)
size=$(( (used + 8 > 32 ? used + 8 : 32) << 30 ))
du -sh "$work/tree"/*
rm -f "$output"
truncate -s "$size" "$output"
# --rootdir writes the file system without mounting it. Later sizes are Aurora's business.
mkfs.btrfs -q -f -s 4096 -U "$uuid" -L aurora --rootdir "$work/tree" --subvol rw:root --subvol rw:home \
  --subvol rw:omarchy --subvol rw:omarchy-home "$output"
[[ $(stat -c %s "$output") == "$size" ]] || truncate -s "$size" "$output"
blkid -p "$output"
btrfs inspect-internal dump-super "$output" | grep -E '^(total_bytes|bytes_used|sectorsize|nodesize|compat_ro_flags|incompat_flags)'
