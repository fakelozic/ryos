#!/bin/bash
# The last step of the image, inside it. build.sh leaves who and where in live.env.
set -euxo pipefail
set -a; . /root/live.env; set +a
bash /root/setup.sh
# Whoever starts it is there to try it.
SUDO_UID=$(id -u "$PERSON") /usr/lib/ryo/no-password on
sed -i 's/^#Server/Server/' /etc/pacman.d/mirrorlist
# Firefox keeps its crashes to itself otherwise.
echo MOZ_CRASHREPORTER_DISABLE=1 >>/etc/environment
systemctl enable ryo-live-log ryo-live-keys
# It cares for a disk that RyOS is installed on.
systemctl mask systemd-boot-random-seed.service
rm /root/{live.sh,live.env,setup.sh} /etc/pacman.d/hooks/95-ryo.hook
