#!/bin/bash
# What machine.py does with ONTO for a drive that a real PC will start from. Nothing of the test machine is on it: no way
# in for the host, nothing that is only good in a virtual machine.
#   ONTO=/dev/disk/by-id/ata-... WITH="NVIDIA=yes" machine.py install drive.sh
exec >/dev/ttyS0 2>&1
base=http://10.0.2.2:8765
curl -fsS $base/os-install.sh -o /tmp/install.sh
# The host's: this drive stays with it.
ZONE=$(curl -fsS $base/zone)
export ZONE
. <(curl -fsS $base/with)
if DISK=/dev/vda CACHE=/dev/vdb PERSON=ryo PASSWORD=ryo FROM=$base/ryo.tar bash /tmp/install.sh; then echo "RYOS: INSTALLED"; else echo "RYOS: FAILED"; fi
sync
umount -R /mnt
poweroff
