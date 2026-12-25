#!/bin/bash
# Puts RyOS on an empty disk. Runs as root in Arch's own installation system; EVERYTHING ON THE DISK IS LOST.
#   DISK=/dev/vda PERSON=ryo PASSWORD=ryo ZONE=Asia/Tokyo FROM=http://host/ryo.tar install.sh
# FROM is what os/pack.sh makes. Optional: CACHE=/dev/vdb (a disk that keeps the packages), MORE="package ...",
# KEYS=us, HOST=ryos.
set -euxo pipefail
: "$DISK" "$PERSON" "$PASSWORD" "$FROM" "$ZONE"
[ -f "/usr/share/zoneinfo/$ZONE" ]
KEYS=${KEYS:-us} HOST=${HOST:-ryos}
to=/mnt
[ "$(lsblk -dno TYPE "$DISK")" = disk ]

# A small part for starting, the rest is btrfs. Home, logs and packages are parts of their own, so that a snapshot
# of the system can go back without taking anybody's files with it.
wipefs -af "$DISK"
sfdisk --wipe always "$DISK" <<P
label: gpt
size=1GiB, type=uefi, name=boot
type=linux, name=ryos
P
udevadm settle
mapfile -t parts < <(lsblk -lnpo NAME,TYPE "$DISK" | awk '$2 == "part" { print $1 }')
mkfs.fat -F32 -n BOOT "${parts[0]}"
mkfs.btrfs -fL ryos "${parts[1]}"
mount "${parts[1]}" $to
for v in @ @home @log @pkg; do btrfs subvolume create $to/$v; done
umount $to
way=compress=zstd:1,noatime
mount -o $way,subvol=@ "${parts[1]}" $to
mkdir -p $to/{boot,home,var/log,var/cache/pacman/pkg}
mount -o $way,subvol=@home "${parts[1]}" $to/home
mount -o $way,subvol=@log "${parts[1]}" $to/var/log
mount -o $way,subvol=@pkg "${parts[1]}" $to/var/cache/pacman/pkg
mount -o umask=0077 "${parts[0]}" $to/boot
genfstab -U $to >/tmp/fstab
if [ -n "${CACHE:-}" ]; then
  [ "$(lsblk -dno LABEL "$CACHE")" = packages ] || mkfs.ext4 -qL packages "$CACHE"
  umount $to/var/cache/pacman/pkg
  mount "$CACHE" $to/var/cache/pacman/pkg
fi

curl -fsS "$FROM" | tar -x -C /tmp
mapfile -t packages < <(grep -v '^#' /tmp/ryo/packages)
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf
# The last three only put our own packages together.
pacstrap -K $to "${packages[@]}" ${MORE:-} fakeroot debugedit binutils
cat /tmp/fstab >>$to/etc/fstab

run() { arch-chroot $to "$@"; }
# Our packages, before the person: a new home folder starts as /etc/skel.
cp -r /tmp/ryo $to/var/tmp/ryo
run chown -R nobody /var/tmp/ryo
run runuser -u nobody -- env HOME=/var/tmp/ryo sh -c 'cd /var/tmp/ryo && makepkg --nodeps PKGEXT=.pkg.tar'
run sh -c 'pacman -U --noconfirm /var/tmp/ryo/*.pkg.tar'
run env PERSON="$PERSON" PASSWORD="$PASSWORD" ZONE="$ZONE" KEYS="$KEYS" HOST="$HOST" bash /var/tmp/ryo/setup.sh
rm -rf $to/var/tmp/ryo
run hwclock --systohc
run systemctl enable systemd-boot-update fstrim.timer

run bootctl install
root=$(blkid -s UUID -o value "${parts[1]}")
printf 'default ryos.conf\ntimeout 0\n' >$to/boot/loader/loader.conf
cat >$to/boot/loader/entries/ryos.conf <<P
title RyOS
linux /vmlinuz-linux
initrd /initramfs-linux.img
options root=UUID=$root rootflags=subvol=@ rw quiet loglevel=3 zswap.enabled=0
P
