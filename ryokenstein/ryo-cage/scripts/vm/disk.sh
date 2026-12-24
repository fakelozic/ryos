#!/bin/bash
# disk.sh FOLDER IMAGE: a small disk with the parts of this computer's /usr that systemd, logind, polkit and our
# programs need, and FOLDER as /out. A machine that sleeps can't borrow folders from the host: that driver can't sleep.
set -e
from=$(realpath "$1") image=$(realpath -m "$2"); work=$image.files
rm -rf "$work" "$image"; mkdir -p "$work/usr" "$work/out"
cp -r "$from/." "$work/out"
cd /
list=$work.list; : >"$list"
add() { for f in "$@"; do if [ -r "$f" ]; then echo "$f" >>"$list"; fi; done; }
bring() { sort -u "$list" | tar -c --mode=u+w --files-from - 2>/dev/null | tar -x -C "$work" || true; : >"$list"; }
programs="systemd-tmpfiles systemd-hwdb systemd-sysusers stty mkfifo bash sh sleep cat mkdir ln cp chown echo date env awk gawk sed setsid chvt kbd_mode journalctl loginctl systemctl systemd-inhibit busctl pidof tr dbus-broker dbus-broker-launch udevadm setpriv tail head grep id rm touch chmod mount umount coreutils stat dmesg killall5 kill"
for p in $programs; do add usr/bin/$p; done
for p in usr/bin/sh usr/bin/awk usr/bin/pidof; do add "$(realpath --relative-to=/ /$p)"; done
add usr/lib/systemd usr/lib/sysusers.d/basic.conf usr/lib/udev usr/lib/polkit-1 usr/lib/tmpfiles.d/{systemd,systemd-tmp,legacy,x11}.conf usr/lib64/security usr/lib64/systemd
add usr/share/polkit-1/polkitd.conf usr/share/polkit-1/rules.d/50-default.rules usr/share/polkit-1/actions/org.freedesktop.{policykit,login1}.policy
add usr/share/dbus-1/{system,session}.conf usr/share/dbus-1/system.d/org.freedesktop.{login1,PolicyKit1,systemd1}.conf usr/share/dbus-1/system-services/org.freedesktop.{login1,PolicyKit1,systemd1}.service
add usr/share/X11/xkb usr/share/xkeyboard-config-2 usr/share/libinput usr/share/libwacom
add usr/share/fonts/google-noto/NotoSans-Regular.ttf
for l in /usr/lib64/libnss_files.so.2 /usr/lib64/libnss_systemd.so.2 /usr/lib64/ld-linux-x86-64.so.2; do add "${l#/}" "$(realpath --relative-to=/ $l)"; done
# What systemd's programs open only when they need it.
for l in /usr/lib64/lib{pam,mount,blkid,kmod,crypt,cryptsetup,seccomp,audit,acl,selinux,gcrypt,cap}.so.[0-9]; do if [ -e $l ]; then add "${l#/}" "$(realpath --relative-to=/ $l)"; fi; done
bring
rm -f "$work"/usr/lib/systemd/system-generators/{zram,rpm}*
# Libraries of all that, and theirs.
find "$work" -type f \( -perm -u+x -o -name '*.so*' \) -print0 | xargs -0 -n 40 ldd 2>/dev/null | awk '$2 == "=>" { print $3 } $1 ~ "^/" && $1 !~ ":$" { print $1 }' | sort -u | while read -r l; do
  l=$(realpath -s "$l"); l=/usr/${l#/}; l=${l/#\/usr\/usr/\/usr}
  add "${l#/}" "$(realpath --relative-to=/ "$l")"
done
bring
size=$(($(du -sm --apparent-size "$work" | cut -f1) * 5 / 4 + 64))
# Everything on the disk belongs to root.
unshare -r mkfs.ext4 -q -d "$work" "$image" ${size}M
rm -rf "$work" "$list"
echo "disk: $size MB"
