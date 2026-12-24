# Inside the machine with systemd: the computer sleeps for real, and wakes up.
echo "== the machine is up" >/dev/ttyS0
. /out/steps.sh
export XDG_RUNTIME_DIR=/run/user/1000
mkdir -p /home/tester/.config/ryo; echo '.{ .rest = .{ .dark = 0, .sleep = 0, .button = .sleep } }' >/home/tester/.config/ryo/settings.zon
chown -R 1000:1000 /home/tester
cat >/out/person-1.sh <<'S'
echo "This is text screen 1."
ryo-cage --screen --timing /tmp/t.csv -- tally -- spin >/tmp/one.log 2>&1
echo "ended: $?" >>/tmp/one.log
sleep 100
S
[ -e /out/plain ] && {
  say "== the machine alone, without us"
  for i in 1 2 3; do (sleep 0.3; echo mem >/sys/power/state) & ask nap 6 0.3; ask sleep 1; done
  dmesg | grep -iE "pm:|acpi|wake" | tail -45 >/dev/ttyS0
  say "== end"; exit 0
}
state() { say "monitor: $(cat /sys/class/drm/card*-Virtual-1/enabled 2>&1), dpms $(cat /sys/class/drm/card*-Virtual-1/dpms), sleeps so far: $(cat /sys/power/suspend_stats/success), failed: $(cat /sys/power/suspend_stats/fail)"; }
holds() { systemd-inhibit --list --no-pager --no-legend 2>&1 | grep -i ryo >/dev/ttyS0; }
say "== start; the kernel offers: $(cat /sys/power/state), $(cat /sys/power/mem_sleep)"
systemctl start person@1; chvt 1; ask sleep 2.5
pid=$(pidof ryo-cage)
[ -n "$pid" ] || { say "it didn't start"; { cat /tmp/one.log; systemctl --no-pager status person@1 systemd-logind polkit; journalctl --no-pager -b | tail -60; } >/dev/ttyS0 2>&1; exit 1; }
ask move 2 2 50
ask shot sleep-1-before; state; holds

# QEMU sleeps soundly only once in each run: from the second time on it wakes up at once. So the button and the
# clock have a run each.
if [ -e /out/clock ]; then
  say "== the monitor goes off after a minute, the computer sleeps after two"
  echo '.{ .rest = .{ .dark = 1, .sleep = 2, .button = .sleep } }' >/home/tester/.config/ryo/settings.zon
  ask sleep 57; ask shot sleep-6-dimming; ask sleep 8; state; ask shot sleep-7-dark
  ask nap 70 1
  ask sleep 1; ask shot sleep-8-after; state
else
  say "== the power button"
  ask power
  ask nap 10 1
  ask sleep 1
  ask shot sleep-2-after; state; holds
  ask move 3 0 40; ask shot sleep-3-mouse
  say "still there: $(pidof ryo-cage tally spin)"

  say "== somebody else asks: systemctl suspend"
  systemctl suspend; ask sleep 3; state; ask shot sleep-4-after; holds

  # Its power button is dead from here on (its kernel hears nothing); the key is not.
  say "== twice more, the key for sleep"
  for i in 1 2; do ask keys sleep; ask sleep 3.5; state; done
  ask shot sleep-5-after
fi
ask keys ctrl+alt+backspace; ask sleep 0.7
cat /tmp/one.log >/dev/ttyS0
journalctl --no-pager -b -u systemd-logind -u person@1 -k | grep -iE "ryo|drm|gpu|suspend|sleep|inhibit|PM:|error|warn" | tail -${LINES_LEFT:-40} >/dev/ttyS0
say "== end"
