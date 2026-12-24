# Inside the machine with systemd: a person logs in on a text screen and starts ryo-cage there.
. /out/steps.sh
cat >/out/person-1.sh <<'P'
echo "This is text screen 1."
ryo-cage --screen --timing /tmp/t.csv -- tally -- spin >/tmp/one.log 2>&1
echo "ended: $?" >>/tmp/one.log
cp /tmp/one.log /out/one.log
echo "ryo-cage ended, this is text screen 1 again."
sleep 100
P
cat >/out/person-2.sh <<'P'
echo "This is text screen 2."
sleep 100
P
mode() { say "text screen $(cat /sys/class/tty/tty0/active), keys: $(kbd_mode -C /dev/tty1 2>&1)"; }
used() { awk '{print $14+$15}' /proc/$1/stat; }

screens() {
say "== without a login"
XDG_RUNTIME_DIR=/run ryo-cage --screen --after 1 >/dev/ttyS0 2>&1; say "ended: $?"

say "== log in and start"
systemctl start person@1 person@2
chvt 1; sleep 0.5
ask sleep 1.5
pid=$(pidof ryo-cage)
[ -n "$pid" ] || {
  say "it didn't start"
  { cat /tmp/one.log; loginctl; systemctl --no-pager status person@1 systemd-logind; systemctl --no-pager --failed; journalctl --no-pager -b | tail -40; } >/dev/ttyS0 2>&1
  ask shot login-1
  exit 1
}
ask move 2 2 50
ask shot login-1
mode

say "== a second one in the same login"
setpriv --reuid 1000 --regid 1000 --clear-groups env "XDG_SESSION_ID=$(tr '\0' '\n' </proc/$pid/environ | sed -n s/^XDG_SESSION_ID=//p)" XDG_RUNTIME_DIR=/run/user/1000 /out/bin/ryo-cage --screen --after 1 >/dev/ttyS0 2>&1; say "ended: $?"

say "== to text screen 2 and back, five times"
for i in 1 2 3 4 5; do
  ask keys ctrl+alt+f2
  ask sleep 0.6
  if [ $i = 1 ]; then mode; ask shot login-2; a=$(used $pid); sleep 1; say "ticks used while away: $(($(used $pid) - a))"; fi
  ask keys ctrl+alt+f1
  ask sleep 0.6
done
ask move 2 2 50
ask shot login-3
mode

say "== the key that quits"
ask keys ctrl+alt+backspace
ask sleep 0.5
mode
cat /out/one.log >/dev/ttyS0
ask shot login-4

say "== killed"
systemctl restart person@1; ask sleep 1.5
ask shot login-5
kill -9 $(pidof ryo-cage); sleep 0.5
mode
ask shot login-6
cp /tmp/t.csv /out/login.csv
pidof tally spin && say "apps are left over"

}
[ -e /out/only-try ] || screens

say "== the try-out script"
chvt 1
# The person's home folder is where the apps are looked for.
sed -i 's|^\([^:]*:[^:]*:1000:[^:]*:[^:]*:\)[^:]*|\1/out/home|' /etc/passwd
mkdir -p /etc && cp -r /out/fonts /etc/fonts
PRACTICE=25 /out/ryo/scripts/try-as-root.sh "$(id -un 1000)" 25 >/tmp/root.txt 2>&1 &
root=$!
ask sleep 50
ask shot login-7
wait $root; say "the root script ended: $?"
cat /tmp/root.txt /out/ryo/out/real/log.txt >/dev/ttyS0
mode; ask shot login-8
say "== end"
