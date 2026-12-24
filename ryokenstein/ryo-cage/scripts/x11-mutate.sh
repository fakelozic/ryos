#!/bin/bash
# Breaks one thing at a time in what is there for X11 apps; its tests must notice. Two at a time.
# Usage: scripts/x11-mutate.sh [WORD]   only the lines with this word in them. About a minute and a half.
# CACHE=DIR: where the builds go (.zig-cache)
cd "$(dirname "$0")/.." && mkdir -p out || exit 1
cache=$(realpath "${CACHE:-.zig-cache}")
base=out/x11mut$$
trap 'rm -rf "$base"' EXIT
for half in 0 1; do
  mkdir -p "$base/$half"; cp -r src protocols build.zig build.zig.zon "$base/$half/"; ln -s "$PWD/zig-pkg" "$PWD/parts" "$base/$half/"
done
test() { (cd "$d" && timeout 60 zig build test --cache-dir "$cache" -j2 -Dtest-filter=x11 -Dtest-filter=X11 >log 2>&1); }
d=$base/0
test || { echo "the tests fail without any change"; exit 1; }
work() { # 0 or 1: every second line
  d=$base/$1
  missed=0
  i=0
  while IFS='~' read -r file from to; do
    case "$file $from" in *"$2"*) ;; *) continue ;; esac
    i=$((i + 1))
    [ $((i % 2)) = "$1" ] || continue
    python3 - "$d/src/$file" "$from" "$to" <<'P' || { missed=1; continue; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[2]) != 1: sys.exit('NOT THERE ONCE: ' + sys.argv[2])
open(sys.argv[1], 'w').write(s.replace(sys.argv[2], sys.argv[3]))
P
    if test; then echo "MISSED: $file: $from"; missed=1
    elif grep -q "compilation error" "$d/log"; then echo "DOESN'T COMPILE: $from"; missed=1
    else echo "caught: $from"; fi
    cp "$base/src/$file" "$d/src/$file"
  done < <(sed -n "/^<<L$/,/^L$/p" "$0" | sed '1d;$d')
  return $missed
}
cp -r src "$base/src"
work 0 "${1:-}" & first=$!
work 1 "${1:-}" & second=$!
missed=0
wait $first || missed=1
wait $second || missed=1
exit $missed
<<L
x11_wm.zig~if (y.alarm == 0 or !x.syncs or y.late or y.waits) return;~if (true) return;
x11_wm.zig~if (left(x.sync.until, time) == 0) x.giveUp();~if (left(x.sync.until, time) == 1 << 31) x.giveUp();
x11_wm.zig~if (m.quarrels.count <= max_quarrels) m.giveKeys();~m.giveKeys();
x11_wm.zig~        return now.xwin != null;~        return now.xwin != null or true;
x11_wm.zig~if (!x.deletes) return m.conn.request(op.kill_client, 0, &.{x.id});~
x11_wm.zig~        if (f.under) |s| if (s.client.is_x11) return;~
x11_wm.zig~if (f.under) |s| if (s.client.is_x11) return;~if (f.under != null) return;
x11_wm.zig~0x80 | (b & 0x3f)~0x80 | b & 0x3f
x11_wm.zig~(if (up.isUnder(w)) null else up)~up
x11_wm.zig~const r = arrange.stay(goal.place, goal.pulled, outer);~const r = arrange.stay(goal.place, .{}, outer);
x11_wm.zig~        el.look.rect = .of(px[0], px[1], @intCast(el.look.picture[0]), @intCast(el.look.picture[1]));~
x11_wm.zig~if (x.window) |w| if (w.kind == .loose) x.putLoose(w);~
x11_share.zig~        if (m.keys_on == null) return say(m, r, 0);~
x11_share.zig~        if (m.keys_on == null) return s.dropTheirs(m, which);~
x11_share.zig~            if (now == it) return;~            if (now == it and h.turn == 0) return;
x11_share.zig~            it.last = !it.parts or (it.offset == 0);~            it.last = !it.parts;
x11_share.zig~            if (deleted) it.taken = true;~            it.taken = true;
x11.zig~if (len > max_answer) {~if (false) {
client.zig~if (interface == &more.xwayland_shell_v1.interface) return c.is_x11;~
window.zig~if (w.shown and w.want.maximized != to.maximized) server.changed();~
L
