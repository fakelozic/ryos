#!/bin/bash
# Breaks one thing at a time in a part; its tests must notice.
# Usage: scripts/mutate-parts.sh [WORD]   only the lines with this word in them, such as tray/
# One after the other, so that it needs little memory; JOBS=4 for four at once.
cd "$(dirname "$0")/../parts"
out=$(mktemp -d "${TMPDIR:-/var/tmp}/ryo-mutate.XXXXXX"); trap 'rm -rf "$out"' EXIT
cache=${CACHE:-$out/cache}
mkdir -p "$out/base" && cp -r [a-z]*/ build.zig build.zig.zon "$out/base/" && rm -rf "$out/base/zig-pkg" "$out/base/zig-out"
i=0
while IFS='~' read -r file from to; do
  case "$file $from" in *"${1:-}"*) ;; *) continue ;; esac
  i=$((i+1)); (d=$out/$i; cp -r "$out/base" "$d"; ln -s "$PWD/zig-pkg" "$d/"
  python3 - "$d/$file" "$from" "$to" <<'P' || exit
import sys
s=open(sys.argv[1]).read(); a=sys.argv[2].replace('\\n','\n'); assert s.count(a)==1, (s.count(a), a)
open(sys.argv[1],'w').write(s.replace(a,sys.argv[3].replace('\\n','\n')))
P
  if (cd "$d" && timeout 100 zig build "test-${file%%/*}" --cache-dir "$cache" -j2 >log 2>&1); then echo "MISSED: $file: $from"
  elif grep -q "[0-9] errors\?$" "$d/log"; then echo "DOESN'T COMPILE: $file: $from"
  else echo "caught: $file: $from"; fi
  rm -rf "$d") &
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-1}" ]; do wait -n; done
done < <(sed -n '/^<<L$/,/^L$/p' ../scripts/mutate-parts.sh | sed '1d;$d')
wait
exit
<<L
line/server.zig~        s.bury();\n            while~        while
line/server.zig~if (s.guests.items.len == most_guests) {~if (false) {
line/server.zig~                if (!g.wire.idle()) continue;\n~
line/server.zig~                if (!g.wire.idle()) s.send(g);\n                if (!g.wire.idle()) continue;~                if (!g.wire.idle()) continue;
line/server.zig~if (!g.wire.closed and g.wire.unread() > most_behind) {~if (false) {
line/server.zig~if (event[0].events & linux.EPOLL.OUT != 0) s.send(g);~
line/server.zig~if (over) g.wire.close();~
line/server.zig~                    g.behind = false;\n~
line/server.zig~if (g.wire.closed and !over) {~if (false) {
line/server.zig~if (g.last and g.wire.idle()) g.wire.close();~
line/server.zig~!g.behind and !g.last~!g.behind
line/server.zig~!g.behind and !g.last~!g.last
line/server.zig~if (s.let()) |fd| sys.close(fd) else |_| {}~
line/server.zig~s.spare = another(s.listener);~s.spare = null;
line/server.zig~if (s.pinged(g, line)) continue;~
line/server.zig~@intFromBool(g.waits or g.behind)~0
line/server.zig~@intFromBool(g.waits or g.behind)~@intFromBool(g.waits)
line/client.zig~if (now < c.due or !c.call(now)) return null;~if (!c.call(now)) return null;
line/client.zig~                c.fails = 0;\n~
line/client.zig~                c.due = 0;\n~
line/client.zig~if (now -| c.since >= good) {~if (true) {
line/client.zig~if (!w.fill()) c.round = most_at_once;~_ = w.fill();\n                c.round = most_at_once;
line/client.zig~if (writing) @as(u32, linux.EPOLL.OUT) else 0~0
line/wire.zig~if (all.len - w.at > most_line) w.close();~
line/wire.zig~if (w.unread() > most_unread) w.close();~
line/wire.zig~error.WouldBlock => return w.tidy(),~error.WouldBlock => return,
line/wire.zig~        w.out.writer.end = left;\n~
line/wire.zig~if (w.out.writer.end - before > most_line) {~if (false) {
line/wire.zig~if (w.out.writer.end - before > most_line) {~if (w.out.writer.end - before >= most_line) {
line/wire.zig~        w.seen = 0;\n~
line/wire.zig~if (left == 0 and w.in.capacity > kept)~if (left == 1 and w.in.capacity > kept)
line/words.zig~'"' => "\\\"",~'"' => "\"",
line/words.zig~} else return error.Nonsense;~} else @field(out, name) = undefined;
line/place.zig~try sys.makePath(dir.slice(), 0o700);~try sys.makePath(dir.slice(), 0o755);
line/place.zig~        sys.close(fd);\n        return error.Taken;~        sys.close(fd);
line/place.zig~error.WouldBlock => return error.Taken,~error.WouldBlock => {},
line/place.zig~if (err != error.Failed or sys.last != .CONNREFUSED) return err,~{},
line/place.zig~if (err != error.Failed or sys.last != .CONNREFUSED) return err,~return err,
line/place.zig~std.posix.LOCK.EX~std.posix.LOCK.SH
line/words.zig~ and r.all[r.at] != ' ') r.at += 1;\n        if (r.at == r.all.len or~) r.at += 1;\n        if (r.at == r.all.len or
bus/bus.zig~if (l.tries < 8)~if (l.tries < 80)
bus/bus.zig~l.more = c.in_end > c.in_start;~
bus/bus.zig~const left: ?u64 = if (l.more) 0 else~const left: ?u64 =
bus/bus.zig~_ = linux.madvise(l.in.ptr + kept, l.in.len - kept, linux.MADV.DONTNEED);~
bus/bus.zig~            from.left -= 1;\n~            _ = &from;\n
bus/bus.zig~if (s.find(unique)) |q| q.* = .{};~_ = s.find(unique);
bus/bus.zig~if (l.works) l.conn.close();\n        l.works = false;~if (l.works) l.conn.close();
sound/sound.zig~@min(v.to, 150)~v.to
sound/sound.zig~if (all) g.mine.n else g.mine.n -% 1~if (all) g.mine.n else g.mine.n
sound/sound.zig~.went => p.hearing(),~.went => {},
sound/sound.zig~if (g.mine.listens and g.wire.idle())~if (g.wire.idle())
sound/sound.zig~p.told = m.version;\n                p.server.owe();~p.told = m.version;
start/start.zig~if (now -| since >= s.options.long * ms) k.fails = 0;~_ = since;
start/start.zig~k.fails += 1;~
start/start.zig~            if (k.listener == null) s.later(k, sys.monoNs());\n~
start/start.zig~    signal(r.pid, .KILL);\n    const exit~    const exit
start/start.zig~linux.getppid() == starter~starter > 0
start/start.zig~@backingInt(linux.SIG.TERM), 0, 0, 0);\n    return~0, 0, 0, 0);\n    return
start/start.zig~        if (fds[0].revents & linux.POLL.OUT == 0) return;\n~
ask/ask.zig~g + most_heard~g + 100 * sec
ask/ask.zig~else last + patience else null~else last + q else null
ask/ask.zig~if (sys.monoNs() >= u) return if (pending.len > 0) .unsent else~if (sys.monoNs() >= u) return if (false) .unsent else
start/start.zig~if (k.again) return;\n~
start/start.zig~.own_group = true,~
start/start.zig~if (part.when == .always) k.due = 0;~
start/start.zig~k.kill_at = null;\n                    signal(r.pid, .KILL);~k.kill_at = null;
start/start.zig~    spawn.signalGroup(pid, sig);\n~    _ = &spawn.signalGroup;\n
start/start.zig~if (at == null and k.part.when == .asked) fd = k.listener orelse -1;~fd = k.listener orelse -1;
start/start.zig~if (clean and k.part.when == .asked and !(if (k.listener) |l| ready(l) else false)) {~if (clean and k.part.when == .asked) {
tray/host.zig~if (was.same(&f)) return f.deinit();~
tray/host.zig~if (each >= most_each) return false;~if (each > 99) return false;
tray/host.zig~if (p.quiet) |until| next = @min(next orelse until, until) else p.tell();~if (p.quiet) |until| next = @min(next orelse until, until);\n        p.tell();
tray/host.zig~if (now >= until or p.named and p.all()) {~if (now >= until + 9 * second or p.named and p.all()) {
tray/host.zig~if (p.open) |o| if (o.item == i.number) p.dropMenu();~
tray/host.zig~if (p.open) |o| if (o.by == g) p.close();~
tray/host.zig~if (o.item == number and o.by == g) p.close(),~if (o.item == number) p.close(),
tray/host.zig~if (!i.seen() or !p.link.works) return;~
tray/host.zig~if (p.wanted("item_px") != was) for (p.items.items) |i| {~if (was == 0) for (p.items.items) |i| {
tray/host.zig~i.older = !i.older;~
tray/host.zig~p.apps_until = p.now + apps_rest;~p.apps_until = p.now + 1000 * apps_rest;
tray/host.zig~if (i.seen()) p.server.owe();\n        p.free(i);~p.free(i);
tray/host.zig~        // It may be only us who left: then they are asked again.\n        p.moved = false;~
tray/host.zig~                if (!bus.fromBus(m) and !eql(u8, m.sender, i.owner.slice())) {\n                    i.stale = true;~                if (false) {\n                    i.stale = true;
tray/host.zig~                    i.stale = true;\n                    return;~                    return;
tray/facts.zig~w > 1024 or h > 1024 or data.len <~w > 1024 or h > 1024 or 0 >
tray/menu.zig~if (deep == most_deep or~if (deep == 60 or
tray/menu.zig~s.seen.items[n].row.line = line and above;~s.seen.items[n].row.line = line or !above;
tray/kept.zig~bus.len > 0 and std.mem.eql(u8, k.bus, bus)~bus.len > 0
pictures/named.zig~decode(gpa, data, px, out, most_side);~decode(gpa, data, px, out, 4096);
tray/host.zig~if (!isUnique(owner) or path.len~if (owner.len > 255 or path.len
tray/host.zig~    return parts >= 2;~    return parts >= 1;
tray/host.zig~eql(u8, i.from.slice(), from)~eql(u8, i.owner.slice(), owner)
tray/host.zig~if (i.facts == null) break p.gone(i);~_ = i;
tray/host.zig~const silent = i.asked and i.facts == null;~const silent = false;
tray/host.zig~                p.pending.forget(.{ .pressed = number });\n~
tray/host.zig~        p.pending.forget(.{ .about = i.number });\n~
bus/bus.zig~if (q.calls >= few or s.firsts.fill(newly, now) < 1) return false;~if (true) return false;
tray/menu.zig~        s.left -= cost;\n~
apps/apps.zig~        total += word.items.len;\n~        _ = &total;\n
apps/apps.zig~std.mem.eql(u8, d, "RyOS") or ~
line/place.zig~if (try maker(fd) != linux.getppid()) return error.LeftAlone;~
tray/host.zig~if (moved) p.menuMoved(i);~
tray/host.zig~        if (i.facts.?.menu.len > 0) return;\n        // One~        // One
tray/host.zig~        o.by.say(words.Said{ .menu = .{ .item = i.number } });\n~
tray/host.zig~            const at = i.at + if (i.asked) patience else 0;~            if (i.asked) continue;\n            const at = i.at;
tray/host.zig~            const at = o.at + if (o.asked) patience else 0;~            if (o.asked) return next;\n            const at = o.at;
tray/host.zig~if (i.asked) p.pending.forget(.{ .facts = i.number });~
tray/host.zig~ and o.asked and p.now < o.at + patience) return;~ and o.asked) return;
start/start.zig~if (!std.fs.path.isAbsolute(file) or !runs(path)) return~if (false) return
start/start.zig~        k.breaks += 1;\n~
start/start.zig~        if (was == .own) k.by = .ours;\n~
start/start.zig~        k.gave_up = was;\n~
start/start.zig~            s.next(k);\n            return s.begin(k, now);~            return s.later(k, now);
start/start.zig~        } else if (s.broke(k)) s.begin(k, now) else s.later(k, now);~        } else if (!clean and s.broke(k)) s.begin(k, now) else s.later(k, now);
part/part.zig~if (k.answers(name, j.pid, until)) seen~if (k.answers(name, j.pid, until) or true) seen
part/part.zig~        if (how == .silent) try k.ask(.{ .back = .{ .name = .of(name) } });\n~
part/part.zig~if (s.kind != .link) return error.Theirs;~if (s.kind == .other) return error.Theirs;
part/part.zig~    if (!start.runs(out)) return error.NoProgram;\n~
part/part.zig~            try unlink(link);\n            if (how == .silent)~            if (how == .silent)
sound/alsa.zig~        return if (e[1] == .out) null else~        return if (false) null else
L
