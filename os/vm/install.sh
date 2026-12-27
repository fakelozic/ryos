#!/bin/bash
# The first thing the installation system fetches: RyOS for the test machine.
exec >/dev/ttyS0 2>&1
base=http://10.0.2.2:8765
curl -fsS $base/os-install.sh -o /tmp/install.sh
# The host's.
ZONE=$(curl -fsS $base/zone)
export ZONE
# What machine.py was given for it: PC=real NVIDIA=yes tries what a real PC gets.
export PC=virtual
. <(curl -fsS $base/with)
if DISK=/dev/vda CACHE=/dev/vdb PERSON=ryo PASSWORD=ryo FROM=$base/ryo.tar MORE='openssh' bash /tmp/install.sh; then
  # Only for the test: a way in for the host.
  curl -fsS $base/key.pub | install -Dm600 /dev/stdin /mnt/root/.ssh/authorized_keys
  arch-chroot /mnt systemctl enable sshd
  # Deep sleep hangs in this machine on waking, also without RyOS.
  install -Dm644 /dev/stdin /mnt/etc/systemd/sleep.conf.d/vm.conf <<<$'[Sleep]\nMemorySleepMode=s2idle'
  # The machine's card says it has OpenGL 4.2. Ghostty asks for 4.3 and runs well with this one.
  printf '%s\n' MESA_GL_VERSION_OVERRIDE=4.3 MESA_GLSL_VERSION_OVERRIDE=430 >>/mnt/etc/environment
  echo "RYOS: INSTALLED"
else
  echo "RYOS: FAILED"
fi
sync
umount -R /mnt
poweroff
