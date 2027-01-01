#!/bin/bash
# The buttons, joined together: RyOS's window program in its sandbox, this program in it, and a mouse that clicks a button
# and then stays still. What it presses has to happen without anything more coming in.
# Usage: RYOKENSTEIN=~/ryokenstein scripts/mouse.sh FOLDER     (its ryo-cage and this program built before; FOLDER is made anew)
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
cage=$RYOKENSTEIN/ryo-cage
mkdir "$1"; out=$(realpath "$1")
cp "${SNIP:-$here/zig-out/bin/snip}" "$out/snip"
bad=0
# try NAME HOW-MANY-PICTURES [APP…], with the hands on standard input
try() {
  name=$1 want=$2; shift 2
  rm -rf "$out/home"; mkdir -p "$out/home"
  cat > "$out/hands"
  SET="HOME=/out/home XDG_PICTURES_DIR=/out/home/Pictures" timeout 30 bash "$cage/scripts/sandbox.sh" "$out" --size 1920x1080 \
    --after 4 --screenshots /out/snip --hands /out/hands --picture "/out/$name.png" -- "$@" > "$out/$name.log" 2>&1 || true
  got=$(find "$out/home" -name 'Screenshot*.png' | wc -l)
  if [ "$got" = "$want" ]; then echo "right: $name"; else echo "WRONG: $name: $got pictures, $want wanted"; bad=1; fi
  find "$out/home" -name 'Screenshot*.png' -exec cp {} "$out/one.png" \;
}
try capture 1 sleep 9 <<H
0.5 tap 99
1.2 move 500 250
1.3 press left
1.4 glide 1300 750 0.3
1.8 release left
2.0 move 1165 1032
2.1 click left
H
# That picture, drawn on. An arrow is in the hand without a word.
cp "$out/one.png" "$out/page.png" || exit 1
try save 1 /out/snip /out/page.png <<H
1.0 move 700 400
1.1 press left
1.2 glide 900 500 0.3
1.6 release left
1.8 move 1091 1032
1.9 click left
H
try nothing-new 0 /out/snip /out/page.png <<H
1.8 move 1091 1032
1.9 click left
H
exit $bad
