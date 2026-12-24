#!/bin/bash
# Breaks one thing at a time in the panel; its tests must notice.
# Usage: scripts/mutate.sh [WORD]   only the lines with this word in them, such as notify
# Each line: file ~ what stands there ~ what is put there ~ the tests that should notice (by a word in their names).
# One after the other, so that it needs little memory; JOBS=2 for two at once.
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/var/tmp}/glow-mutate.XXXXXX"); trap 'rm -rf "$out"' EXIT
cache=${CACHE:-$out/cache}
mkdir -p "$out/base" "$out/ryo-cage" "$out/ryo-style" && cp -r src share build.zig build.zig.zon "$out/base/"
for n in parts protocols; do ln -s "$(cd ../../ryo-cage && pwd)/$n" "$out/ryo-cage/$n"; done
# Unbroken they must pass: else everything would look caught.
d=$out/ryo-style/0; cp -r "$out/base" "$d"; ln -s "$PWD/zig-pkg" "$d/"
(cd "$d" && zig build test --cache-dir "$cache" -j2 -Doptimize=debug "-Dtest-filter=${2:-accident}" >log 2>&1) || { echo "The tests fail as they are:"; grep -m3 "error" "$d/log" | cut -c1-300; exit 1; }
i=0
while IFS='~' read -r file from to tests; do
  case "$file $from" in *"${1:-}"*) ;; *) continue ;; esac
  i=$((i+1)); (d=$out/ryo-style/$i; cp -r "$out/base" "$d"; ln -s "$PWD/zig-pkg" "$d/"
  python3 - "$d/src/$file" "$from" "$to" <<'P' || exit
import sys
s=open(sys.argv[1]).read(); a=sys.argv[2].replace('\\n','\n'); assert s.count(a)==1, (s.count(a), a)
open(sys.argv[1],'w').write(s.replace(a,sys.argv[3].replace('\\n','\n')))
P
  if (cd "$d" && timeout 200 zig build test --cache-dir "$cache" -j2 -Doptimize=debug "-Dtest-filter=$tests" >log 2>&1); then echo "MISSED: $file: $from"
  elif grep -q "[0-9] errors\?$" "$d/log"; then echo "DOESN'T COMPILE: $file: $from"
  else echo "caught: $file: $from"; fi
  rm -rf "$d") &
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-1}" ]; do wait -n; done
done < <(sed -n '/^<<L$/,/^L$/p' scripts/mutate.sh | sed '1d;$d')
wait
exit
<<L
notify.zig~ and s.typing != i and s.over != i) break i;~ and s.typing != i) break i;~under the mouse
notify.zig~const at = if (s.over) |o| s.placeOf(o) + 1 else 0;~const at: usize = 0;~under the mouse
notify.zig~return app.time >= s.decks[i].moved + aim;~return app.time >= s.decks[i].moved;~under the mouse
notify.zig~        for (&s.decks) |*d| d.moved = 0;~        _ = s;~nearer the edge
notify.zig~if (s.over) |o| k < s.placeOf(o) else false;~false;~nearer the edge
notify.zig~if (again and !n.transient) file.soon else file.rest~file.rest~accident
notify.zig~        const quiet = (s.hushed(app) or muted or covered) and !n.answers;~        const quiet = s.hushed(app) or muted or covered;~internet
notify.zig~if (q.answers and std.mem.eql(u8, q.title.text, title)) {~if (false) {~asked for
notify_file.zig~@max(1, k.next + numbers_lost)~@max(1, k.next)~accident
notify_file.zig~    n.actions = acts;~~accident
notify_file.zig~if (o.critical) n.urgency = .critical;~~accident
notify_file.zig~.waits = n.waits() and s.deckOf(n.id) != null~.waits = false~accident
starts.zig~(app.time > o.at + young or app.windowOf(o.id.slice()) != null)~(app.time > o.at + young)~asked for
starts.zig~(app.time > o.at + young or app.windowOf(o.id.slice()) != null)~(app.windowOf(o.id.slice()) != null)~asked for
starts.zig~if (!e.success()) failed~if (true) failed~asked for
app.zig~orelse return starts.failed(s, name, starts.missing);~orelse return;~asked for
deeds.zig~        if (!slips and !starts(q, d.name()) and !starts(q, d.also())) return 0;~~deeds
launcher.zig~" ").len >= 2) for~" ").len >= 1) for~what there is to do
launcher.zig~if (d == .page and !pages) continue;~if (d == .page and !pages and false) continue;~what there is to do
internet.zig~o.asks and all and !known(~o.asks and (all or true) and !known(~nmcli
internet.zig~o.asks and all and !known(saved, o.name.slice());~o.asks and all and saved.len < 1 << 40;~nmcli
internet.zig~ and std.mem.find(u8, lock.slice(), "802.1X") == null~~nmcli
internet.zig~if (s.joining.len > 0) s.drop();~if (s.joining.len > 0) return;~internet
app.zig~if (s.open != .internet) s.tell(~s.tell(~internet
gpu.zig~sys.writeAll(h.fd, "?") catch return g.gone();~sys.writeAll(h.fd, "?") catch return;~helper
end.zig~if (!good) e.awake(~if (false) e.awake(~sleep
sound.zig~o.key *% 8 +% @backingInt(o.kind)~o.key +% @backingInt(o.kind)~sound
L
