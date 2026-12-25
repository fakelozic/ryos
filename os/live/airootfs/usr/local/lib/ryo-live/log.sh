#!/bin/bash
# Beside the journal, a folder for each start: the PC once, then every minute what is used, and how it went at the end.
to=/var/log/ryos/$(date +%Y-%m-%d-%H%M%S)
mkdir -p "$to"
end() {
  journalctl -b --no-pager -p warning >"$to/warnings.txt" 2>&1
  coredumpctl --no-pager list >"$to/crashes.txt" 2>&1
  sync -f "$to"
  exit 0
}
trap end TERM
sleep 20 & wait $!
{
  uname -a; cat /proc/cmdline
  lscpu | grep -E 'Model name|^CPU\(s\)'; free -m; lsblk -o NAME,SIZE,FSTYPE,TRAN,MOUNTPOINTS
  lspci -k; lsusb
  for c in /sys/class/drm/*/status; do echo "$c $(cat "$c") $(head -n1 "${c%status}modes")"; done
  nvidia-smi; rfkill; systemctl --failed --no-pager; systemd-analyze blame --no-pager | head -n 25
} >"$to/pc.txt" 2>&1
while :; do
  {
    date '+== %T'; cat /proc/loadavg; free -m | sed -n '2,3p'
    top -b -n 1 -w 160 -o RES | sed -n '7,22p'
    nvidia-smi --query-gpu=utilization.gpu,memory.used,temperature.gpu --format=csv,noheader
  } >>"$to/use.txt" 2>/dev/null
  sync -f "$to"
  sleep 60 & wait $!
done
