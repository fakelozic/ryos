#!/bin/bash
# Tries the way back (BACK.md) in a test machine that was just installed:   back.sh MACHINE [TEST ...]
# MACHINE is machine.py, or a script that calls it. It changes the machine's system, and stops at the first thing that
# isn't as it should be.
set -euo pipefail
m=$1
shift
box() { "$m" sh "$1"; }
ok() { echo "  ok: $1"; }
is() { # WHAT GOT WANTED
  [ "$2" = "$3" ] || { printf 'NOT AS IT SHOULD BE: %s\n  is:     %s\n  should: %s\n' "$1" "$2" "$3"; exit 1; }
  ok "$1"
}
up() {
  for _ in $(seq 150); do
    if box 'systemctl is-active -q ryo-back-proven && [ -e /run/user/*/ryo-on-screen ]' >/dev/null 2>&1; then return; fi
    sleep 1
  done
  echo "the machine doesn't start"
  box 'systemctl --failed; journalctl -b -u "ryo-back*" --no-pager | tail -30' || true
  exit 1
}
started() { box 'cat /proc/sys/kernel/random/boot_id'; }
again() { # it starts anew, by itself as often as it needs
  local old
  old=$(started)
  box 'systemctl reboot' >/dev/null 2>&1 || true
  while [ "$(started 2>/dev/null || echo "$old")" = "$old" ]; do sleep 1; done
  up
}
root() { box 'findmnt -nro FSROOT /'; }
entries() { box 'cd /boot/loader/entries; ls | grep -v "ryos-back" | sort | paste -sd" "'; }
systems() { box '[ -e /boot/ryos/going ] && echo going; mount -o subvolid=5 /dev/vda2 /mnt; ls -d /mnt/@*[0-9@] /mnt/@ 2>/dev/null | sort -u | wc -l; umount /mnt'; }
untried() { box 'ls /boot/loader/entries | grep -c "back.*+" || true'; } # snapshots that would be gone back to by themselves
first() { box "ryo-back list | awk -F'\t' -v w='$1' '\$3 == w { print \$1; exit }'"; }
quiet() { is "nothing failed" "$(box 'systemctl --failed --no-legend --plain | cut -d" " -f1')" ""; }

fresh() {
  echo "a new system"
  is "entries" "$(entries)" "ryos-lts.conf ryos.conf"
  is "what starts" "$(box 'cat /boot/loader/loader.conf | paste -sd,')" "timeout 0,editor no"
  is "the name" "$(box '. /etc/os-release; echo $NAME')" RyOS
  is "nothing to go back to" "$(box 'ryo-back list | wc -l')" 0
  quiet
}
clean() { box 'rm -f /etc/ryo-mark; systemctl enable -q fstrim.timer'; } # also what a run that was broken off left
marks() { # what must go back, what must stay
  box 'echo new >/etc/ryo-mark; mkdir -p /home/ryo/keep; echo mine >/home/ryo/keep/file; echo app >/var/lib/flatpak/app; rm -f /usr/share/ryo-gone; systemctl disable -q fstrim.timer'
}
went() { # NUMBER of what was before
  is "a new file of the system is gone" "$(box '[ -e /etc/ryo-mark ] && echo there || echo gone')" gone
  is "a setting is back" "$(box 'systemctl is-enabled fstrim.timer')" enabled
  is "the person's file stays" "$(box 'cat /home/ryo/keep/file')" mine
  is "apps from Flatpak stay" "$(box 'cat /var/lib/flatpak/app')" app
  is "the entries have their usual names" "$(box 'grep -h ^linux /boot/loader/entries/ryos.conf /boot/loader/entries/ryos-lts.conf | paste -sd,')" "linux /vmlinuz-linux,linux /vmlinuz-linux-lts"
  is "nothing is left over" "$(systems)" 1
  is "it can be written on" "$(box 'touch /etc/x && rm /etc/x && echo yes')" yes
  is "the kernel has its modules" "$(box 'modinfo -k $(uname -r) btrfs >/dev/null 2>&1 && echo yes')" yes
  quiet
}
going() {
  echo "going back from the running system"
  local n
  clean
  n=$(box 'ryo-back take "A good one"' | tail -n1)
  marks
  box "ryo-back go $n" | tail -n1
  again
  went
  is "what was before is kept" "$(box 'ryo-back list | head -n1 | cut -f3')" "Before going back"
  echo "and forward again"
  box "ryo-back go $(first 'Before going back')" | tail -n1
  again
  is "the file is there again" "$(box 'cat /etc/ryo-mark')" new
  is "apps from Flatpak stay" "$(box 'cat /var/lib/flatpak/app')" app
  clean
  quiet
}
menu() {
  echo "going back from the start menu"
  local n
  clean
  n=$(box 'ryo-back take "For the menu"' | tail -n1)
  marks
  box "bootctl set-oneshot ryos-back-$n.conf"
  again
  is "it really went" "$(box 'tail -n1 /var/log/ryo/history | grep -c "went back to '"$n"' "')" 1
  went
}
update() {
  echo "an update"
  local n
  n=$(box 'ryo-back list | wc -l')
  box 'pacman -S --noconfirm linux 2>&1 | grep -i -e ryo -e warn -e error || true'
  is "it can be gone back to" "$(box 'ryo-back list | wc -l')" $((n + 1))
  is "the new kernel has its tries" "$(entries)" "ryos+2.conf ryos-lts+1.conf"
  again
  is "it is trusted now" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
  is "the start menu stays hidden" "$(box 'grep timeout /boot/loader/loader.conf')" "timeout 0"
  is "no longer in doubt" "$(box 'ls /boot/ryos/unproven 2>/dev/null | wc -l')" 0
  quiet
}
# Each start that hangs is ended as a person does it: off and on again.
hang() { # HOW OFTEN
  for _ in $(seq "$1"); do
    sleep 9
    "$m" do "shot:hang" reset
  done
}
dead() {
  echo "an update after which nothing starts"
  clean
  marks
  box 'rm /etc/ryo-mark; systemctl enable -q fstrim.timer; ryo-back before; echo new >/etc/ryo-mark; systemctl disable -q fstrim.timer
    for i in /boot/initramfs-linux.img /boot/initramfs-linux-lts.img; do head -c 5000000 /dev/urandom >$i; done; echo x | ryo-back updated; systemctl reboot' >/dev/null 2>&1 || true
  sleep 8 # three times it stops, and starts again by itself
  up
  went
  is "it was RyOS itself" "$(box 'cut -d" " -f1 /var/lib/ryo/told')" failed
  is "the entries" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
}
stuck() {
  echo "going back to something that doesn't start"
  local n here
  here=$(root)
  n=$(box 'ryo-back take "Broken"' | tail -n1)
  box 'echo app >/var/lib/flatpak/app; echo new >/etc/ryo-mark; f=/boot/ryos/initramfs-linux.img-0; head -c 5000000 /dev/urandom >$f; sed -i "s/initramfs-linux.img-.*/initramfs-linux.img-0/" /boot/ryos/'"$n.kernels; ryo-back go $n; systemctl reboot" >/dev/null 2>&1 || true
  sleep 8
  up
  is "the same system as before" "$(root), $(box 'cat /etc/ryo-mark')" "$here, new"
  is "it is told" "$(box 'cut -d" " -f1 /var/lib/ryo/told')" stayed
  is "the entries" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
  is "apps from Flatpak are there" "$(box 'cat /var/lib/flatpak/app')" app
  is "nothing is left over" "$(systems)" 1
  box "ryo-back drop $n"
  clean
  quiet
}
broken() {
  echo "a kernel that doesn't start"
  box 'pacman -S --noconfirm linux >/dev/null 2>&1; cp /boot/initramfs-linux.img /root/good.img; head -c 5000000 /dev/urandom >/boot/initramfs-linux.img; sync; systemctl reboot' >/dev/null 2>&1 || true
  hang 2
  up
  is "the older kernel runs" "$(box 'uname -r | grep -o lts')" lts
  is "the entries" "$(entries), $(untried)" "ryos+0-2.conf ryos-lts.conf, 0"
  is "it will be told" "$(box 'cut -d" " -f1 /var/lib/ryo/told')" kernel
  again
  is "and the next time, without trying" "$(box 'uname -r | grep -o lts')" lts
  box 'pacman -S --noconfirm nano >/dev/null 2>&1'
  is "an update without a new kernel gives no new tries" "$(entries)" "ryos+0-2.conf ryos-lts+1.conf"
  box 'pacman -S --noconfirm linux >/dev/null 2>&1'
  is "a new kernel does" "$(entries)" "ryos+2.conf ryos-lts+1.conf"
  again
  is "and starts" "$(box 'uname -r | grep -c lts || true')" 0
  quiet
}
many() {
  echo "many updates"
  for _ in $(seq 10); do box 'ryo-back before' >/dev/null; done
  is "eight are kept" "$(box "ryo-back list | grep -c 'Before an update'")" 8
  is "each has its line" "$(box 'ls /boot/loader/entries | grep -c ryos-back')" "$(box 'ryo-back list | wc -l')"
  is "kernels are there once" "$(box 'ls /boot/ryos | grep -c vmlinuz')" "$(box 'cat /boot/ryos/*.kernels | grep vmlinuz | cut -d" " -f2 | sort -u | wc -l')"
  n=$(box 'ryo-back list | tail -n1 | cut -f1')
  box "snapper --no-dbus -c root delete $n"
  is "deleted with Snapper, its line goes too" "$(box "ls /boot/loader/entries | grep -c 'ryos-back-$n[.+]' || true")" 0
  echo "a start partition that is nearly full"
  box 'fallocate -l $(($(df --output=avail -B1 /boot | tail -1) - 150000000)) /boot/fill 2>/dev/null || head -c $(($(df --output=avail -B1 /boot | tail -1) - 150000000)) /dev/zero >/boot/fill; echo x >>/etc/mkinitcpio.conf.d/x.conf 2>/dev/null; mkdir -p /etc/mkinitcpio.conf.d; echo "FILES+=(/etc/fstab)" >/etc/mkinitcpio.conf.d/x.conf; mkinitcpio -P >/dev/null 2>&1; ryo-back before; df -h /boot | tail -1; rm /boot/fill /etc/mkinitcpio.conf.d/x.conf; mkinitcpio -P >/dev/null 2>&1'
  is "older ones made room" "$([ "$(box 'ryo-back list | wc -l')" -ge 1 ] && echo yes)" yes
}
changed() {
  echo "gone back, and then an update without a new start"
  local n here
  here=$(root)
  n=$(box 'ryo-back take "Not taken"' | tail -n1)
  box "ryo-back go $n" >/dev/null
  box 'pacman -S --noconfirm nano 2>&1 | grep -i ryo || true'
  is "it starts what was updated" "$(box 'grep -ho "subvol=[^ ]*" /boot/loader/entries/ryos+2.conf')" "subvol=${here#/}"
  again
  is "the same system" "$(root)" "$here"
  quiet
}
torn() {
  echo "it is cut off in the middle"
  local n i
  n=$(box 'ryo-back take "To be cut"' | tail -n1)
  for i in 0.04 0.08 0.12 0.16 0.2 0.24 0.28 0.32; do
    box "timeout -s KILL $i ryo-back go $n >/dev/null 2>&1; umount -R /run/ryo-back/top 2>/dev/null; true"
    "$m" do reset
    sleep 3
    up
    ok "it starts after $i s: $(root), $(entries)"
    is "nothing is left over" "$(systems)" 1
  done
  quiet
}
if [ $# -eq 0 ]; then set -- fresh going menu update dead stuck broken many changed torn; fi
up
for t in "$@"; do "$t"; done
echo "ALL AS IT SHOULD BE"
