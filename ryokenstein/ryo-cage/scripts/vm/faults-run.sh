# Inside the machine: each broken copy on the card with a cursor layer, for two seconds.
. /out/steps.sh
udev
mkdir -p /run/user /run/home/Music && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home
insmod /out/vkms.ko enable_cursor=1 enable_overlay=0
sleep 0.3
for v in no-layer refuses-once busy quiet-once quiet hang card-no-layer card-refuses-once card-busy card-quiet-once card-crash card-crash-for-good card-cant-show; do
  draw=processor
  case $v in card-*) draw=card ;; esac
  # The silent card is given up after three times a second.
  after=2; [ $v = quiet ] && after=6
  began=$(date +%s%N)
  [ $v = card-cant-show ] && draw=either
  how="--draw $draw"; [ $draw = either ] && how=
  ryo-${v#card-} --screen --direct $how --card /dev/dri/card1 --after $after --timing /out/$v.csv -- spin >/out/$v.log 2>&1
  code=$?
  case $v in quiet | card-crash-for-good) want=1 ;; hang) want=142 ;; *) want=0 ;; esac
  [ $code = $want ] && word=ok || word=WRONG
  say "$word $v: ended $code after $((($(date +%s%N) - began) / 1000000)) ms; $(grep -o "[0-9]* pictures\|[0-9]* came late\|the card never.*\|the graphics card.*\|the processor draws" /out/$v.log | tr '\n' ';')"
  pkill spin
done

# With the arrow drawn by the card, too.
# The checksum of what the monitor gets must be the same with the cursor on its layer and with the
# cursor drawn into the picture, in the middle and over three edges. Half see-through pixels are
# rounded differently, so this copy's arrow has none.
crc=$(ls -d /sys/kernel/debug/dri/[0-9]*/crtc-*/crc -d | while read -r d; do grep -q vkms "${d%/crtc*}/name" && echo "$d"; done | head -1)
sums() {
  echo auto >$crc/control
  sleep 0.1
  timeout 0.3 head -c 200 $crc/data | tr -d '\0' | sed -n 2p | cut -d' ' -f2-
}
for how in layer drawn card; do
  more=--drawn-cursor; [ $how = layer ] && more=; [ $how = card ] && more="$more --draw card"
  ryo-hard-cursor --screen --direct --card /dev/dri/card1 $more -- tally >/out/$how.log 2>&1 &
  pid=$!
  ask sleep 1
  a=$(sums); ask move -40 -40 80; b=$(sums); ask move 40 40 80; c=$(sums); ask move -9 -17 13; d=$(sums)
  ask keys ctrl+alt+backspace
  wait $pid
  echo "$a $b $c $d" >/out/crc-$how
done
cmp /out/crc-layer /out/crc-drawn && cmp /out/crc-layer /out/crc-card && [ "$(wc -w </out/crc-layer)" = 4 ] && word=ok || word=WRONG
say "$word hard-cursor: $(cat /out/crc-layer) and $(cat /out/crc-drawn) and $(cat /out/crc-card)"
