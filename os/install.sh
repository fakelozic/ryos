#!/bin/bash
# Puts RyOS on an empty disk. Runs as root in Arch's own installation system; EVERYTHING ON THE DISK IS LOST.
#   DISK=/dev/vda PERSON=ryo PASSWORD=ryo ZONE=Asia/Tokyo FROM=http://host/ryo.tar install.sh
# FROM is what os/pack.sh makes. Optional: CACHE=/dev/vdb (a disk that keeps the packages), MORE="package ...",
# KEYS=us, HOST=ryos.
# ZONE has no usual value: a clock left at UTC shows the wrong time, and YouTube takes such a browser for a robot.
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

sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf
pacstrap -K $to base linux btrfs-progs dosfstools sudo networkmanager bluez power-profiles-daemon upower zram-generator \
  fakeroot debugedit binutils \
  noto-fonts noto-fonts-cjk noto-fonts-emoji ghostty firefox flatpak gnome-keyring xdg-user-dirs nano man-db ${MORE:-}
cat /tmp/fstab >>$to/etc/fstab

run() { arch-chroot $to "$@"; }
run ln -sf "/usr/share/zoneinfo/$ZONE" /etc/localtime
run hwclock --systohc
echo 'en_US.UTF-8 UTF-8' >$to/etc/locale.gen
run locale-gen
echo LANG=en_US.UTF-8 >$to/etc/locale.conf
echo "KEYMAP=$KEYS" >$to/etc/vconsole.conf
echo "$HOST" >$to/etc/hostname
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' $to/etc/pacman.conf

# Our packages, before the person: a new home folder starts as /etc/skel.
curl -fsS "$FROM" | tar -x -C $to/var/tmp
run chown -R nobody /var/tmp/ryo
run runuser -u nobody -- env HOME=/var/tmp/ryo sh -c 'cd /var/tmp/ryo && makepkg --nodeps PKGEXT=.pkg.tar'
run sh -c 'pacman -U --noconfirm /var/tmp/ryo/*.pkg.tar'
rm -rf $to/var/tmp/ryo

run useradd -mG wheel "$PERSON"
echo "$PERSON:$PASSWORD" | run chpasswd
run passwd -l root
install -m440 /dev/stdin $to/etc/sudoers.d/wheel <<<'%wheel ALL=(ALL:ALL) ALL'

# Arch locks an account for ten minutes after three wrong passwords. RyOS says "try again in 10 seconds" after five, and
# means it.
sed -i -e 's/^# *deny *=.*/deny = 5/' -e 's/^# *unlock_time *=.*/unlock_time = 10/' $to/etc/security/faillock.conf
grep -q '^deny = 5' $to/etc/security/faillock.conf
grep -q '^unlock_time = 10' $to/etc/security/faillock.conf

# Its own name. The package `filesystem` owns the file this was a link to.
rm -f $to/etc/os-release
cat >$to/etc/os-release <<P
NAME=RyOS
PRETTY_NAME=RyOS
ID=ryos
ID_LIKE=arch
BUILD_ID=rolling
ANSI_COLOR="38;2;255;128;69"
P
sed -i 's/^Arch Linux/RyOS/' $to/etc/issue

# Memory that isn't in use is kept packed, as in Fedora: a full memory slows an app down before it ends one.
cat >$to/etc/systemd/zram-generator.conf <<P
[zram0]
zram-size = min(ram, 8192)
compression-algorithm = zstd
P

run systemctl enable greetd NetworkManager systemd-timesyncd bluetooth power-profiles-daemon systemd-boot-update fstrim.timer

run bootctl install
root=$(blkid -s UUID -o value "${parts[1]}")
printf 'default ryos.conf\ntimeout 0\n' >$to/boot/loader/loader.conf
cat >$to/boot/loader/entries/ryos.conf <<P
title RyOS
linux /vmlinuz-linux
initrd /initramfs-linux.img
options root=UUID=$root rootflags=subvol=@ rw quiet loglevel=3 zswap.enabled=0
P
