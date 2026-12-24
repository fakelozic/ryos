# For the scripts inside the machine: asking the host to do something, and waiting until it did.
asked=0
# A machine that sleeps shares no folder with the host: it hears the answer on its second serial line.
[ -e /out/answers-on-the-line ] && exec 9</dev/ttyS1
ask() {
  asked=$((asked + 1))
  echo "ASK $asked $*" >/dev/ttyS0
  [ -e /out/answers-on-the-line ] && { until [ "$answer" = "done-$asked" ]; do read -r answer <&9; done; return; }
  until [ -e "/out/done-$asked" ]; do sleep 0.02; done
}
say() { echo "$*" >/dev/ttyS0; }
# libinput asks udev what each device is.
udev() { /usr/lib/systemd/systemd-udevd --daemon >/dev/null 2>&1; udevadm trigger; udevadm settle; }

# start NAME OPTIONS...: ryo-cage in the background, its words in NAME.log.
start() {
  name=$1; shift
  say "== $name"
  ryo-cage --screen --direct "$@" >/out/$name.log 2>&1 &
  pid=$!
  ask sleep "${SETTLE:-1.5}"
}
finish() {
  t0=$(date +%s%N)
  ask keys ctrl+alt+backspace
  wait $pid
  say "ended: $? after $((($(date +%s%N) - t0) / 1000000)) ms"
  cat /out/$name.log >/dev/ttyS0
}
