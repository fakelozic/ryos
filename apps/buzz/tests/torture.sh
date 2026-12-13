#!/usr/bin/bash
# Kills moves between disks at random moments, and fills a tiny disk. Run by `zig build torture`.
# In a user namespace of its own, so the tiny disk needs no password and goes away with it.
set -u
tool=$1
if [ "${2:-}" != inside ]; then exec unshare -rm "$0" "$tool" inside; fi
ulimit -c 0
w=$(mktemp -d "$PWD/.zig-cache/torture-XXXX")
trap 'umount "$w/small" "$w/other" 2>/dev/null; rm -rf "$w"' EXIT
mkdir "$w/here" "$w/small" "$w/other" "$w/ref"
mount -t tmpfs -o size=4m none "$w/small"
mount -t tmpfs -o size=200m none "$w/other"
mkdir -p "$w/ref/tree/sub"
for i in $(seq 60); do head -c $((i * 9000)) /dev/urandom > "$w/ref/tree/sub/$i"; head -c 5000 /dev/urandom > "$w/ref/tree/$i"; done
cp -a "$w/ref/tree" "$w/here/tree"

echo "full disk:"
"$tool" move "$w/here/tree" "$w/small" "$w/trash"
diff -r "$w/ref/tree" "$w/here/tree" && [ -z "$(ls -A "$w/small")" ] && echo "  nothing lost, nothing left behind" || exit 1
"$tool" copy "$w/here/tree" "$w/small" "$w/trash"
[ -z "$(ls -A "$w/small")" ] || exit 1

kills=0 late=0
for n in $(seq 250); do
  "$tool" move "$w/here/tree" "$w/other" "$w/trash" 2>/dev/null & p=$!
  sleep "0.$(printf %03d $((RANDOM % 90)))"
  kill -9 $p 2>/dev/null && kills=$((kills + 1)); wait $p 2>/dev/null
  if [ -e "$w/other/tree" ]; then
    late=$((late + 1))
    # It has its real name: then it must be whole.
    diff -r "$w/ref/tree" "$w/other/tree" || { echo "HALF A COPY after $n"; exit 1; }
  else
    diff -r "$w/ref/tree" "$w/here/tree" || { echo "LOST after $n"; exit 1; }
  fi
  find "$w/other" -mindepth 1 -delete; rm -rf "$w/here/tree"; cp -a "$w/ref/tree" "$w/here/tree"
done
echo "killed $kills of 250 moves ($late had already landed): every file whole every time"
