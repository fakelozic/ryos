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
goods() { box 'snapper --no-dbus -c root --csvout list --columns cleanup,userdata | grep -c "^number,.*important=yes"'; } # a person's own are counted apart
state() { box 'cat /boot/ryos/doubt 2>/dev/null || echo trusted'; }
told() { box 'cut -d" " -f1 /var/lib/ryo/told'; }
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
  box 'pacman -S --noconfirm linux 2>&1 | grep -i -e ryo -e warn -e error || true'
  is "it can be gone back to" "$(box 'ryo-back list | head -n1 | cut -f3')" "Before an update"
  is "the new kernel has its tries" "$(entries)" "ryos+2.conf ryos-lts+1.conf"
  again
  is "it is trusted now" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
  is "the start menu stays hidden" "$(box 'grep timeout /boot/loader/loader.conf')" "timeout 0"
  is "no longer in doubt" "$(state)" trusted
  quiet
}
# Each start that hangs is ended as a person does it: off and on again.
hang() { # HOW OFTEN
  for _ in $(seq "$1"); do
    sleep 14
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
  is "it was RyOS itself" "$(told)" failed
  is "the entries" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
}
gave_up() {
  echo "a start that gives up: before the disk is there, then after it"
  local new
  # With fstab in it the small system wants /boot, which it can't read.
  new=$(box 'cp /boot/initramfs-linux.img /root/good.img; echo "FILES+=(/etc/fstab)" >/etc/mkinitcpio.conf.d/x.conf; ryo-back before >/dev/null; mkinitcpio -p linux >/dev/null 2>&1; rm /etc/mkinitcpio.conf.d/x.conf; echo x | ryo-back updated; ls /boot/loader/entries | grep -v back | paste -sd" "')
  is "it is tried twice, then the older kernel" "$new" "ryos+2.conf ryos-lts+1.conf"
  again
  is "the older kernel runs" "$(box 'uname -r | grep -o lts')" lts
  is "it is told" "$(told)" kernel
  box 'cp /root/good.img /boot/initramfs-linux.img; rm /root/good.img; echo x | ryo-back updated'
  again
  is "the usual one again" "$(box 'uname -r | grep -c lts || true')" 0
  box 'ryo-back before >/dev/null; echo "UUID=0000-0000 /nowhere vfat x-systemd.device-timeout=3s 0 0" >>/etc/fstab; echo x | ryo-back updated'
  again
  is "RyOS went back" "$(told), $(box 'grep -c nowhere /etc/fstab || true')" "failed, 0"
  is "the entries" "$(entries), $(untried)" "ryos-lts.conf ryos.conf, 0"
  quiet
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
  sleep 8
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
fill() { # so many times the size of all kernels stays free on the start partition
  box "all=\$(cat /boot/vmlinuz-* /boot/initramfs-* | wc -c); head -c \$((\$(df --output=avail -B1 /boot | tail -1) - all * $1)) /dev/zero >/boot/fill"
}
many() {
  echo "many updates"
  box 'for i in $(seq 10); do ryo-back before "Before an update"; echo x | ryo-back updated; ryo-back proven; done' >/dev/null
  is "two good ones are kept" "$(goods)" 2
  box 'for i in $(seq 7); do ryo-back before "Before an update"; echo x | ryo-back updated; done' >/dev/null
  is "many updates without a new start don't push them out" "$(goods)" 2
  is "of the others one is kept" "$(box "ryo-back list | grep -c 'Before an update'")" 3
  is "only the good ones would start by themselves" "$(box 'ls /boot/loader/entries | grep -c "back.*+1"')" "$(box 'snapper --no-dbus -c root --csvout list --columns userdata | grep -c important=yes')"
  box 'ryo-back proven'
  is "each has its line" "$(box 'ls /boot/loader/entries | grep -c ryos-back')" "$(box 'ryo-back list | wc -l')"
  is "kernels are there once" "$(box 'ls /boot/ryos | grep -c vmlinuz')" "$(box 'cat /boot/ryos/*.kernels | grep vmlinuz | cut -d" " -f2 | sort -u | wc -l')"
  n=$(box 'ryo-back list | tail -n1 | cut -f1')
  box "snapper --no-dbus -c root delete $n"
  is "deleted with Snapper, its line goes too" "$(box "ls /boot/loader/entries | grep -c 'ryos-back-$n[.+]' || true")" 0
  echo "a start partition that is nearly full"
  # A new one needs twice as much as the kernels in use take: once for its own, once for the next update's. The size of a
  # kernel depends on the PC: NVIDIA's driver makes its start file four times as large.
  box 'for i in 1 2; do ryo-back before; echo x | ryo-back updated; ryo-back proven; done; echo "FILES+=(/etc/services)" >/etc/mkinitcpio.conf.d/x.conf; mkinitcpio -P >/dev/null 2>&1'
  local last
  last=$(box 'ryo-back list | head -n1 | cut -f1')
  fill '3 / 2'
  box 'ryo-back before' >/dev/null
  is "the last good one stays when a new one has no place" "$(box "ryo-back list | cut -f1 | grep -x $last")" "$last"
  box 'rm /boot/fill /etc/mkinitcpio.conf.d/x.conf; echo x | ryo-back updated; ryo-back proven; mkinitcpio -P >/dev/null 2>&1; ryo-back before; echo x | ryo-back updated; ryo-back proven' >/dev/null
  is "with room there are two again" "$(goods)" 2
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

# ── packages that are broken ──────────────────────────────────────────────────────────────────

# A package as it is installed, with a higher number and one file in it that is only noise. In /var/tmp/NAME.pkg.tar.
evil() { # NAME FILE [SCRIPT that does something else in the folder of the package]
  local noise=${2:+"chmod u+w $2; head -c 200000 /dev/urandom >noise; cat noise >$2; rm noise"}
  box "set -e
    d=/var/tmp/evil-$1; rm -rf \$d; mkdir \$d; cd \$d
    pacman -Qlq $1 | grep -v '/\$' | sed 's|^/||' | tar -C / -cf files.tar -T -
    cat >PKGBUILD <<P
pkgname=$1
epoch=9
pkgver=\$(pacman -Q $1 | cut -d' ' -f2 | sed 's/^[0-9]*://; s/-.*//')
pkgrel=1
arch=(x86_64)
options=(!strip !debug !zipman !purge !libtool emptydirs staticlibs)
package() {
  tar -C \"\\\$pkgdir\" -xf \"\\\$startdir/files.tar\"
  cd \"\\\$pkgdir\"
  ${noise:-true}
  ${3:-true}
}
P
    chown -R nobody .
    runuser -u nobody -- env HOME=\$d PKGEXT=.pkg.tar makepkg --nodeps >log 2>&1 || { tail log; exit 1; }
    chown root *.pkg.tar; mv *.pkg.tar /var/tmp/$1.pkg.tar; cd /; rm -rf \$d"
}
put_in() { box "pacman -U --noconfirm -dd --overwrite '*' $1 2>&1 | grep -i -e ryo -e warn -e error -e fail || true"; }
broken_state() { # the system that is in use isn't the one with the package
  is "it is the RyOS before it" "$(box "pacman -Q $1 | grep -c ' 9:' || true")" 0
  is "it is trusted" "$(state)" trusted
  is "it says why" "$(told)" "$2"
  is "pacman works" "$(box 'pacman -S --noconfirm nano >/dev/null 2>&1 && echo yes')" yes
  again
  quiet
}
app() {
  echo "a broken app"
  evil firefox usr/lib/firefox/firefox
  put_in /var/tmp/firefox.pkg.tar
  is "the app is broken" "$(box 'firefox --version >/dev/null 2>&1 && echo works || echo broken')" broken
  again
  is "RyOS starts, and nothing goes back by itself" "$(box 'pacman -Q firefox | grep -c " 9:"'), $(state)" "1, trusted"
  box "ryo-back go $(first 'Before an update')" | tail -n1
  again
  is "after going back it works" "$(box 'firefox --version >/dev/null 2>&1 && echo works || echo broken')" works
  is "pacman works" "$(box 'pacman -S --noconfirm nano >/dev/null 2>&1 && echo yes')" yes
  again
  quiet
}
desktop() {
  echo "a broken desktop: nothing comes on the screen"
  evil ryo-desktop usr/bin/ryo-cage
  put_in /var/tmp/ryo-desktop.pkg.tar
  box 'systemctl reboot' >/dev/null 2>&1 || true
  sleep 80 # nobody touches it, nobody is logged in
  up
  broken_state ryo-desktop failed
}
driver() {
  echo "a broken graphics driver: the processor draws instead"
  evil mesa usr/lib/libgbm.so.1.0.0
  put_in /var/tmp/mesa.pkg.tar
  again
  is "RyOS starts all the same" "$(box 'pacman -Q mesa | grep -c " 9:"'), $(state)" "1, trusted"
  box "ryo-back go $(first 'Before an update')" | tail -n1
  again
  is "it is gone" "$(box 'pacman -Q mesa | grep -c " 9:" || true')" 0
  quiet
}
base() {
  echo "a broken part that everything needs (glibc)"
  evil glibc usr/lib/libc.so.6
  box 'sync'
  put_in /var/tmp/glibc.pkg.tar || true
  sleep 5
  "$m" do shot:glibc reset
  sleep 5
  up
  broken_state glibc cut
}
first_program() {
  echo "a broken systemd: found only at the next start"
  evil systemd usr/lib/systemd/systemd
  put_in /var/tmp/systemd.pkg.tar
  "$m" do reset
  hang 3
  up
  broken_state systemd failed
}
kernel_package() {
  echo "a kernel whose parts don't fit together"
  evil linux '' 'mv usr/lib/modules/* usr/lib/modules/99-ryos'
  put_in /var/tmp/linux.pkg.tar
  is "the usual kernel is gone" "$(entries)" "ryos-lts+1.conf"
  again
  is "the older kernel runs" "$(box 'uname -r | grep -o lts')" lts
  is "it says why" "$(told)" kernel
  box "ryo-back go $(first 'Before an update')" | tail -n1
  again
  is "after going back the usual one runs" "$(box 'uname -r | grep -c lts || true')" 0
  quiet
}
refused() {
  echo "packages that pacman doesn't take"
  local n
  box 'pacman -S --noconfirm nano >/dev/null 2>&1'
  again
  n=$(box 'ryo-back list | wc -l')
  evil nano '' 'mkdir -p etc; echo x >etc/passwd'
  box 'pacman -U --noconfirm /var/tmp/nano.pkg.tar 2>&1 | grep -i -e conflict -e error || true'
  is "refused before anything changed: nothing to do" "$(state), $(box 'ryo-back list | wc -l')" "trusted, $n"
  evil nano ''
  box 's=$(stat -c %s /var/tmp/nano.pkg.tar); truncate -s $((s * 2 / 3)) /var/tmp/nano.pkg.tar; pacman -U --noconfirm /var/tmp/nano.pkg.tar 2>&1 | grep -i -e error -e ryo -e fail -e warn || true'
  echo "  the file that ends too early leaves RyOS $(state)"
  if [ "$(state)" = changing ]; then
    is "a snapshot of it can be taken, and isn't called good" "$(box 'n=$(ryo-back take Half | tail -n1); ls /boot/loader/entries | grep -c "back-$n+0.conf"')" 1
    again
    broken_state nano cut
  fi
}
cut_update() {
  echo "the power goes while pacman writes: a browser, a driver and a kernel"
  local t n
  evil linux '' 'mv usr/lib/modules/* usr/lib/modules/99-ryos'
  evil firefox ''
  evil mesa ''
  for t in ${CUTS:-0.6 1 1.1 1.2 1.3 1.4 1.5 1.6 1.7 1.8}; do
    box 'systemd-run -q --collect sh -c "pacman -U --noconfirm -dd /var/tmp/firefox.pkg.tar /var/tmp/mesa.pkg.tar /var/tmp/linux.pkg.tar >/var/log/cut.txt 2>&1"'
    sleep "$t"
    "$m" do reset
    sleep 4
    up
    n=$(box "pacman -Q firefox mesa linux | grep -c ' 9:' || true")
    echo "  after $t s, at: $(box 'tr "\r" "\n" </var/log/cut.txt | grep -a -v "^ *$" | tail -n1 | cut -c1-60; tail -n1 /var/log/ryo/history')"
    case $n in
      0 | 3) ok "all of it or nothing: $n of 3" ;;
      *) is "all of it or nothing" "$n" "0 or 3" ;;
    esac
    is "it is trusted, and pacman isn't locked" "$(state), $(box '[ -e /var/lib/pacman/db.lck ] || echo free')" "trusted, free"
    if [ "$n" = 3 ]; then
      box "ryo-back go $(first 'Before an update')" >/dev/null
      again
    fi
  done
  quiet
}
bad_packages="app desktop driver base first_program kernel_package refused cut_update"
if [ $# -eq 0 ]; then set -- fresh going menu update dead gave_up stuck broken many changed torn $bad_packages; fi
up
for t in "$@"; do
  [ "$(state)" = trusted ] || again # a test before it was broken off
  "$t"
done
echo "ALL AS IT SHOULD BE"
