#!/bin/sh
# in.sh: puts RyOS Test into the test machine that runs (as root in there; the files lie beside this one)
set -e
cd "$(dirname "$0")"
install -Dm755 ryo-try /usr/local/bin/ryo-try
install -Dm644 70-ryo-try.rules /etc/udev/rules.d/70-ryo-try.rules
install -Dm644 org.ryos.Test.desktop /usr/share/applications/org.ryos.Test.desktop
udevadm control --reload
modprobe uinput
udevadm trigger --action=change --sysname-match=uinput
