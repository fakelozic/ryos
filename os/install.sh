#!/bin/bash
# Puts RyOS on an empty disk. Runs as root in Arch's own installation system; EVERYTHING ON THE DISK IS LOST.
#   DISK=/dev/vda PERSON=ryo PASSWORD=ryo ZONE=Asia/Tokyo FROM=http://host/ryo.tar install.sh
# FROM is what os/pack.sh makes. Optional: CACHE=/dev/vdb (a disk that keeps the packages), MORE="package ...",
# KEYS=us, HOST=ryos, PC=virtual (it stays a virtual machine: no firmware), NVIDIA=yes or no (its driver; without a word
# the graphics card in this machine says it).
set -euxo pipefail
: "$DISK" "$PERSON" "$PASSWORD" "$FROM" "$ZONE"
[ -f "/usr/share/zoneinfo/$ZONE" ]
KEYS=${KEYS:-us} HOST=${HOST:-ryos}
# What can't work is said before anything is erased. A keyboard is one of systemd's table, which setup.sh reads too.
awk -v keys="$KEYS" '$1 == keys { found = 1 } END { exit !found }' /usr/share/systemd/kbd-model-map || {
  echo "There is no keyboard called \"$KEYS\". These are known:" $(awk '!/^#/ { print $1 }' /usr/share/systemd/kbd-model-map | sort) >&2
  exit 1
}
curl -fsS "$FROM" | tar -x -C /tmp
needs=$(</tmp/ryo/processor)
# Not through a pipe: grep would end at the first match, and with pipefail that counts as a fault of what writes.
[[ $(/lib64/ld-linux-x86-64.so.2 --help) = *"$needs (supported"* ]] || {
  echo "RyOS doesn't run on this processor: it has to be one of $needs, which are those since about 2013 to 2015. In a virtual machine, let it have the computer's own processor." >&2
  exit 1
}
# NVIDIA's open driver knows the cards since the GTX 16 and RTX 20 (their numbers start at 1e00). Older ones, and all
# others, have theirs in the kernel.
if [ -z "${NVIDIA:-}" ]; then
  NVIDIA=no
  for card in /sys/bus/pci/devices/*; do
    if [[ $(<"$card/class") = 0x03* && $(<"$card/vendor") = 0x10de && $(($(<"$card/device"))) -ge $((0x1e00)) ]]; then NVIDIA=yes; fi
  done
fi
to=/mnt
[ "$(lsblk -dno TYPE "$DISK")" = disk ]

# A part for starting, with room for the kernels of several snapshots (a pair takes 220 MB with NVIDIA's driver, and it
# can't be made larger later); the rest is btrfs. Home, logs and packages are
# parts of their own, so that the system can go back without taking anybody's files with it (BACK.md).
start=2GiB
[ "$(blockdev --getsize64 "$DISK")" -lt 100000000000 ] || start=4GiB
wipefs -af "$DISK"
sfdisk --wipe always "$DISK" <<P
label: gpt
size=$start, type=uefi, name=boot
type=linux, name=ryos
P
udevadm settle
mapfile -t parts < <(lsblk -lnpo NAME,TYPE "$DISK" | awk '$2 == "part" { print $1 }')
mkfs.fat -F32 -n BOOT "${parts[0]}"
mkfs.btrfs -fL ryos "${parts[1]}"
mount "${parts[1]}" $to
for v in @ @home @log @pkg @snapshots; do btrfs subvolume create $to/$v; done
umount $to
way=compress=zstd:1,noatime
mount -o $way,subvol=@ "${parts[1]}" $to
mkdir -p $to/{boot,home,.snapshots,var/log,var/cache/pacman/pkg,var/lib}
# What lies here is the person's too, but among the system: a snapshot leaves out a subvolume, and ryo-back takes it along.
for v in flatpak docker containers libvirt; do btrfs subvolume create $to/var/lib/$v; done
mount -o $way,subvol=@home "${parts[1]}" $to/home
mount -o $way,subvol=@log "${parts[1]}" $to/var/log
mount -o $way,subvol=@pkg "${parts[1]}" $to/var/cache/pacman/pkg
mount -o $way,subvol=@snapshots "${parts[1]}" $to/.snapshots
mount -o umask=0077 "${parts[0]}" $to/boot
genfstab -U $to >/tmp/fstab
if [ -n "${CACHE:-}" ]; then
  [ "$(lsblk -dno LABEL "$CACHE")" = packages ] || mkfs.ext4 -qL packages "$CACHE"
  umount $to/var/cache/pacman/pkg
  mount "$CACHE" $to/var/cache/pacman/pkg
fi

mapfile -t packages < <(grep -v '^#' /tmp/ryo/packages)
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf
hardware=()
[ "${PC:-}" = virtual ] || hardware+=(linux-firmware sof-firmware intel-ucode amd-ucode)
# The start image holds only the drivers of the machine it is made in, and this disk may wake up in another: so it gets
# those of every usual disk, and of VirtualBox, VMware, Hyper-V and QEMU.
drivers=(ahci sd_mod nvme xhci_pci usb_storage uas virtio_pci virtio_blk virtio_scsi vmw_pvscsi mptspi mptsas hv_vmbus hv_storvsc)
if [ "$NVIDIA" = yes ]; then
  # One driver for each of the two kernels. And from the first moment: what draws takes the card that is there when it starts.
  hardware+=(nvidia-open nvidia-open-lts nvidia-utils)
  drivers=(nvidia nvidia_modeset nvidia_uvm nvidia_drm "${drivers[@]}")
fi
mkdir -p $to/etc/mkinitcpio.conf.d
echo "MODULES+=(${drivers[*]})" >$to/etc/mkinitcpio.conf.d/ryo-hardware.conf
# linux-lts is the kernel that starts when a new one doesn't. The last three only put our own packages together.
pacstrap -K $to "${packages[@]}" linux-lts snapper "${hardware[@]}" ${MORE:-} fakeroot debugedit binutils
cat /tmp/fstab >>$to/etc/fstab
# A virtual machine saves nothing by sleeping, and doesn't wake well. Deep sleep hangs in QEMU, and no key wakes VirtualBox.
# In light sleep its clock goes on, so after three minutes systemd takes its own login service for stuck and ends it on
# waking: then nobody says that the night is over, and screen and network stay off.
if [ "${PC:-}" = virtual ]; then
  mkdir -p $to/etc/systemd/sleep.conf.d
  printf '%s\n' '[Sleep]' AllowSuspend=no AllowHibernation=no AllowHybridSleep=no AllowSuspendThenHibernate=no >$to/etc/systemd/sleep.conf.d/virtual.conf
fi

run() { arch-chroot $to "$@"; }
# Our packages, before the person: a new home folder starts as /etc/skel.
cp -r /tmp/ryo $to/var/tmp/ryo
run chown -R nobody /var/tmp/ryo
run runuser -u nobody -- env HOME=/var/tmp/ryo sh -c 'cd /var/tmp/ryo && makepkg --nodeps PKGEXT=.pkg.tar'
run sh -c 'pacman -U --noconfirm /var/tmp/ryo/*.pkg.tar'
run env PERSON="$PERSON" PASSWORD="$PASSWORD" ZONE="$ZONE" KEYS="$KEYS" HOST="$HOST" bash /var/tmp/ryo/setup.sh
rm -rf $to/var/tmp/ryo
run hwclock --systohc
run systemctl enable systemd-boot-update fstrim.timer ryo-back-early ryo-back-good ryo-back-proven

run bootctl install
root=$(blkid -s UUID -o value "${parts[1]}")
mkdir -p $to/boot/loader/entries
cat >$to/boot/loader/entries/ryos.conf <<P
title RyOS
linux /vmlinuz-linux
initrd /initramfs-linux.img
options root=UUID=$root quiet loglevel=3 panic=10 systemd.crash_action=reboot zswap.enabled=0 rootflags=subvol=@ rw
P
# The entry of the second kernel, what is started when, and the place for what can be gone back to.
run ryo-back setup
