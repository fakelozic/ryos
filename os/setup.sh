#!/bin/bash
# Makes RyOS of an Arch that has our packages. Runs inside the new system: on a disk (install.sh), on the stick (live/).
#   PERSON=ryo PASSWORD=ryo ZONE=Asia/Tokyo setup.sh      Optional: KEYS=us, HOST=ryos.
# ZONE has no usual value: a clock left at UTC shows the wrong time, and YouTube takes such a browser for a robot.
set -euxo pipefail
: "$PERSON" "$PASSWORD" "$ZONE"
[ -f "/usr/share/zoneinfo/$ZONE" ]

ln -sf "/usr/share/zoneinfo/$ZONE" /etc/localtime
echo 'en_US.UTF-8 UTF-8' >/etc/locale.gen
locale-gen
echo LANG=en_US.UTF-8 >/etc/locale.conf
# The keyboard, for the text screen and for the desktop: they have different names for it, and systemd's own table says which
# belong together. What `localectl` would do, which needs a system that runs.
keys=${KEYS:-us}
echo "KEYMAP=$keys" >/etc/vconsole.conf
mkdir -p /etc/X11/xorg.conf.d
awk -v keys="$keys" '
  /^#/ || $1 != keys { next }
  {
    print "Section \"InputClass\"\n  Identifier \"system-keyboard\"\n  MatchIsKeyboard \"on\""
    split("XkbLayout XkbModel XkbVariant XkbOptions", name, " ")
    for (i = 1; i <= 4; i++) if ($(i + 1) != "-") print "  Option \"" name[i] "\" \"" $(i + 1) "\""
    print "EndSection"
    found = 1
    exit
  }
  END { exit !found }
' /usr/share/systemd/kbd-model-map >/etc/X11/xorg.conf.d/00-keyboard.conf
echo "${HOST:-ryos}" >/etc/hostname
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf

useradd -mG wheel "$PERSON"
echo "$PERSON:$PASSWORD" | chpasswd
passwd -l root
install -m440 /dev/stdin /etc/sudoers.d/wheel <<<'%wheel ALL=(ALL:ALL) ALL'

# Arch locks an account for ten minutes after three wrong passwords. RyOS says "try again in 10 seconds" after five, and
# means it.
sed -i -e 's/^# *deny *=.*/deny = 5/' -e 's/^# *unlock_time *=.*/unlock_time = 10/' /etc/security/faillock.conf
grep -q '^deny = 5' /etc/security/faillock.conf
grep -q '^unlock_time = 10' /etc/security/faillock.conf

# Its own name: ryo-os brings the file, and this puts it in its place.
systemd-tmpfiles --create 00-ryo-os.conf
grep -q '^ID=ryos' /etc/os-release
sed -i 's/^Arch Linux/RyOS/' /etc/issue

# Memory that isn't in use is kept packed, as in Fedora: a full memory slows an app down before it ends one.
cat >/etc/systemd/zram-generator.conf <<P
[zram0]
zram-size = min(ram, 8192)
compression-algorithm = zstd
P

systemctl enable greetd NetworkManager systemd-timesyncd bluetooth power-profiles-daemon
