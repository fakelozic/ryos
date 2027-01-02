#!/bin/bash
# RyOS is on the drive already: only our own packages become new, as an update of pacman's does it, with the way back it
# takes before (BACK.md). For a drive of this computer that cannot be started just now:
#   ONTO=/dev/disk/by-id/... machine.py install vm/update.sh
# Nobody's files can change: they are there only for reading. What our programs newly need comes from Arch; no other package
# changes.
exec >/dev/ttyS0 2>&1
set -euxo pipefail
trap 'sync; umount -R /mnt || true; poweroff' EXIT
base=http://10.0.2.2:8765
to=/mnt root=/dev/vda2 boot=/dev/vda1
[ "$(lsblk -dno LABEL $root)" = ryos ]
way=compress=zstd:1,noatime

# Where the system lies is in its start entry and nowhere else. One where a change was cut off, or that didn't start,
# is left alone; one whose last change was never started yet ("new") is whole.
mount -o ro $boot $to
if grep -qsx changing $to/ryos/doubt; then exit 1; fi
entry=$(ls $to/loader/entries | grep -E '^ryos(\+[1-9][0-9]*(-[0-9]+)?)?\.conf$')
system=$(sed -n 's/^options .*rootflags=subvol=\/*\([^ ]*\).*/\1/p' "$to/loader/entries/$entry")
umount $to
[ -n "$system" ]

mount -o "$way,subvol=$system" $root $to
mount -o $way,subvol=@log $root $to/var/log
mount -o $way,subvol=@pkg $root $to/var/cache/pacman/pkg
mount -o $way,subvol=@snapshots $root $to/.snapshots
mount -o umask=0077 $boot $to/boot
mount -o "ro,$way,subvol=@home" $root $to/home
# Each writing gives a subvolume a new number: the same one afterwards is the proof that nothing was written.
number() { btrfs subvolume show $to/home | sed -n 's/^\s*Generation:\s*//p'; }
before=$(number)

run() { arch-chroot $to "$@"; }
installed() { run pacman -Q ryo-os ryo-desktop ryo-apps ryo-icons; }
installed
files() { run pacman -Qlq ryo-os ryo-desktop ryo-apps ryo-icons | sort; }
had=$(files)
others() { run pacman -Q | grep -v '^ryo-' | sort; }
others=$(others)
# In memory: neither the drive nor the snapshot has to keep what the packages are made of.
run sh -euxc "cd /tmp && curl -fsS $base/ryo.tar | tar -x && chown -R nobody ryo && cd ryo &&
  runuser -u nobody -- env HOME=/tmp/ryo makepkg --nodeps PKGEXT=.pkg.tar && pacman -U --noconfirm /tmp/ryo/*.pkg.tar"
installed
echo "Files that came (>) and went (<):"
diff <(echo "$had") <(files) || true
run ryo-back list
echo "Packages that came with it:"
comm -13 <(echo "$others") <(others)
[ -z "$(comm -23 <(echo "$others") <(others))" ]
[ "$(number)" = "$before" ]
ls $to/boot/loader/entries
sync
umount -R $to
btrfs check --readonly $root
echo "RYOS: INSTALLED"
