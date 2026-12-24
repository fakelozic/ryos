#!/bin/sh
# Runs try.sh on text screen 3 as a normal user's login, without typing there, and then shows the
# desktop again. Needs root. Usage: try-as-root.sh USER [SECONDS]
set -u
here=$(cd "$(dirname "$0")" && pwd)
seconds=${2:-240}
back=$(tr -dc 0-9 </sys/class/tty/tty0/active)
[ "$back" != 3 ] || { echo "text screen 3 is in use"; exit 1; }
# First out of sight, into a picture in memory: the screen is only taken if every window opens.
rm -f "$here/../out/real/log.txt"
# No --pipe: SELinux lets systemd have no file of a home folder. try.sh writes its own log.
systemd-run --quiet --collect --wait --unit=ryo-rehearsal -p User="$1" -p PAMName=login -p RuntimeMaxSec=40 \
  -E REHEARSE=1 /usr/bin/bash "$here/try.sh" "${PRACTICE:-13}"
n=$(grep -c '^ryo-cage: window ' "$here/../out/real/log.txt")
want=3
command -v ghostty >/dev/null && want=4
[ "$n" = "$want" ] || { cat "$here/../out/real/log.txt"; journalctl -u ryo-rehearsal --no-pager -n 20; echo "only $n of $want windows opened: the screen was left alone"; exit 1; }
cp "$here/../out/real/log.txt" "$here/../out/real/rehearsal.txt"
# Through bash: SELinux doesn't let systemd start a program from a home folder itself.
# Whatever happens to it, the desktop comes back.
trap 'chvt "$back"' EXIT
systemd-run --quiet --collect --unit=ryo-try -p User="$1" -p PAMName=login -p TTYPath=/dev/tty3 \
  -p StandardInput=tty -p StandardOutput=tty -p StandardError=tty -p TTYReset=yes -p TTYVHangup=yes \
  -p RuntimeMaxSec=$((seconds + 15)) /usr/bin/bash "$here/try.sh" "$seconds"
sleep 0.5
systemctl is-active --quiet ryo-try || { systemctl status --no-pager ryo-try; journalctl -u ryo-try --no-pager -n 20; exit 1; }
chvt 3
while systemctl is-active --quiet ryo-try; do sleep 0.5; done
