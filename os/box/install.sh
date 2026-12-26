#!/bin/bash
# The first thing the installation system fetches: RyOS for a virtual machine that is given away (box/make.py).
exec >/dev/ttyS0 2>&1
base=http://10.0.2.2:8765
curl -fsS $base/os-install.sh -o /tmp/install.sh
# UTC: we don't know where it goes. The letter in the folder says where to set the time zone.
if DISK=/dev/vda CACHE=/dev/vdb PERSON=ryo PASSWORD=ryo ZONE=UTC MORE=virtualbox-guest-utils FROM=$base/ryo.tar bash /tmp/install.sh; then
  ok=y
  # The start image holds only the drivers of the machine it is made in. This one will wake up in another.
  install -Dm644 /dev/stdin /mnt/etc/mkinitcpio.conf.d/box.conf <<'P' || ok=
# The disks of VirtualBox, VMware, Hyper-V and QEMU.
MODULES+=(ahci sd_mod nvme virtio_pci virtio_blk virtio_scsi vmw_pvscsi mptspi mptsas hv_vmbus hv_storvsc)
P
  arch-chroot /mnt mkinitcpio -P || ok=
  # VirtualBox: the size of its window, copy and paste, and the time.
  arch-chroot /mnt systemctl enable vboxservice || ok=
  # Its own file starts everything it has. It takes RyOS for X11 as soon as X11 apps can run, and then what is copied
  # outside never arrives. A file of the same name in the person's folder takes its place.
  install -Dm644 /dev/stdin /mnt/home/ryo/.config/autostart/vboxclient.desktop <<'P' || ok=
[Desktop Entry]
Type=Application
Name=VirtualBox copy and paste
Exec=/usr/bin/VBoxClient --session-type wayland --clipboard
NoDisplay=true
P
  # A machine in a window has nothing to save by sleeping, and in VirtualBox no key wakes it up again. And its "shutdown
  # signal" is the power button: that means off here.
  install -Dm644 /dev/stdin /mnt/etc/systemd/sleep.conf.d/box.conf <<'P' || ok=
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowHybridSleep=no
AllowSuspendThenHibernate=no
P
  install -Dm644 /dev/stdin /mnt/home/ryo/.config/ryo/settings.zon <<<'.{ .rest = .{ .button = .off } }' || ok=
  arch-chroot /mnt chown -R ryo:ryo /home/ryo/.config || ok=
  # Each machine is one of its own: these are made new at the first start.
  : >/mnt/etc/machine-id
  rm -f /mnt/var/lib/systemd/random-seed /mnt/boot/loader/random-seed /mnt/var/lib/dbus/machine-id
  rm -rf /mnt/var/log/journal/*
  fstrim -av
  [ -n "$ok" ] && echo "RYOS: INSTALLED"
fi
[ -n "${ok:-}" ] || echo "RYOS: FAILED"
sync
umount -R /mnt
poweroff
