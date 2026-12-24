#!/bin/bash
# Breaks one thing at a time; the tests must notice.
# Usage: [CARD=/dev/dri/renderD128] scripts/mutate.sh [WORD]   only the lines with this word in them.
# "=": those that only a real card notices.
cd "$(dirname "$0")/.." && mkdir -p out
# From a copy, so that src can be worked on meanwhile.
rm -rf out/mutbase$$; mkdir -p out/mutbase$$; cp -r src protocols build.zig build.zig.zon out/mutbase$$/
zig build test >/dev/null 2>&1 || { echo "the tests fail without any change"; exit 1; }
i=0
JOBS=${JOBS:-$(( $(nproc) - 2 ))}
[ -n "${CARD:-}" ] && JOBS=${JOBS_CARD:-6}
while IFS='~' read -r file from to; do
  # Those need a real card.
  [ "$file" = "=" ] && { [ -n "${CARD:-}" ] && continue || break; }
  case "= $file $from" in *"${1:-}"*) ;; *) continue ;; esac
  i=$((i+1)); (d=out/mut$$-$i; rm -rf $d; mkdir -p $d; cp -r out/mutbase$$/. $d/; ln -s "$PWD/zig-pkg" "$PWD/parts" $d/
  python3 - "$d/src/$file" "$from" "$to" <<'P'
import sys
s=open(sys.argv[1]).read(); assert s.count(sys.argv[2].replace('\\n','\n'))>=1, sys.argv[2]
open(sys.argv[1],'w').write(s.replace(sys.argv[2].replace('\\n','\n'),sys.argv[3].replace('\\n','\n'),1))
P
  if (cd $d && timeout 120 zig build test --cache-dir ../../.zig-cache -Dfuzz-rounds=300 ${CARD:+-Dcard=$CARD} >log 2>&1); then echo "MISSED: $file: $from"; else grep -q "error: .*tests\?\.\|failed" $d/log && { grep -q "compilation error" $d/log && echo "DOESN'T COMPILE: $from" || echo "caught: $from"; }; fi
  rm -rf $d) &
  while [ "$(jobs -rp | wc -l)" -ge $JOBS ]; do wait -n; done
done < <(if [ "${1:-}" = "=" ]; then sed -n '/^=~/,/^L$/p' "$0" | sed '1d;$d'; else sed -n "/^<<L$/,/^L$/p" "$0" | sed '1d;$d'; fi)
wait
rm -rf out/mutbase$$
exit
<<L
choices.zig~.auto => hour >= 7 and hour < 19~.auto => hour >= 7 and hour < 20
choices.zig~if (c.trial) |d| if (std.mem.eql(u8, d.name, name)) d else null~if (c.trial) |d| d
choices.zig~std.math.clamp(d.scale, 100, 200)~std.math.clamp(d.scale, 100, 999)
choices.zig~if (millis == 0) s.motion.on = false;~
choices.zig~.ignore_unknown_fields = true~.ignore_unknown_fields = false
wishes.zig~if (at >= w.trial_until) c.trial = null;~if (at > w.trial_until + 1) c.trial = null;
wishes.zig~!new.same(was.?) or~!new.same(was.?) or new.scale > 0 or
wishes.zig~        w.trial_until = 0;\n        return w;~        return w;
wishes.zig~if (print == w.seen) return;~
wishes.zig~if (std.mem.eql(u8, &name, &w.layout)) return;~
places.zig~if (one.alike(new)) if (one.x == new.x and one.y == new.y) return else continue;~if (one.alike(new)) continue;
places.zig~list.items[list.items.len -| most..]~list.items
places.zig~if (one.alike(new)) if~if (std.mem.eql(u8, one.app, new.app)) if
window.zig~if (std.meta.eql(q.to, now)) q.from else now~q.from
window.zig~w.pushed = if (std.meta.eql(home, to)) null else .{ .from = home, .to = to };~w.pushed = null;
arrange.zig~const w = if (max[0] > 0) @min(max[0], area.width()) else area.width();~const w = area.width();
arrange.zig~r.x0 +| @divFloor(r.width() - w, 2)~r.x0
server.zig~const moved = w.settle(b, area);~const moved = [2]i32{ b.x0, @min(b.y0, area.y1) };
wallpaper.zig~if (w.job) |job| if (job.ready.load(.acquire)) {~if (w.job) |job| if (true) {
wallpaper.zig~if (!gone and w.job != null) return;~
layer.zig~std.math.clamp(s.zone +| margin, 0,~std.math.clamp(s.zone +| margin, -99999,
shell.zig~if (std.meta.eql(old, is)) continue;~if (old.state == is.state) continue;
shell.zig~if (w.told == null) return;~
shell.zig~if (on != s.client) ~if (on != s.client or true) 
shell.zig~if (!down and which != .louder and which != .quieter) return;~
shell.zig~        for (v.windows.items) |w| w.told = null;~
server.zig~        if (v.desk > last) v.goTo(last);~
server.zig~        for (v.windows.items) |w| if (w.desk > last) {~        for (v.windows.items) |w| if (w.desk > last + 1) {
focus.zig~f.down_count == 1 and f.button_count == 0~f.button_count == 0
focus.zig~        for (f.buttons[0..f.button_count]) |b| if (b.code == code) return;\n        f.tap = null;~        for (f.buttons[0..f.button_count]) |b| if (b.code == code) return;
focus.zig~v.time -% at_ < tap_within~v.time -% at_ < 99999
focus.zig~const shell = if (v.shell) |*shell| shell else return false;~const shell = if (v.shell) |*shell| shell else return true;
client.zig~return c.is_panel;~return true;
frost.zig~        if (right < w) f.glBlit~        if (right < w and w == 1) f.glBlit
frost.zig~        if (low < h) f.glBlit~        if (low < h and h == 1) f.glBlit
frost.zig~+ (c - grey) * treat.x~+ (c - grey)
frost.zig~pot.used + 3)) k.drop~pot.used + 3000)) k.drop
frost.zig~        pot.busy = false;~
scene.zig~        if (have and std.meta.eql(u.glass, glass.*) and u.seen.holds(list, all)) return true;~        if (have and std.meta.eql(u.glass, glass.*)) return true;
scene.zig~        if (have and std.meta.eql(u.glass, glass.*) and~        if (have and
scene.zig~u.seen.holds(list, all)) return true;~u.seen.holds(list, area)) return true;
scene.zig~            base.items.items.len = s.desktop;~
scene.zig~        for (&s.panes) |*u| if (!u.used) u.deinit(s.gpa);~
scene.zig~        try u.fresh.add(s.gpa, .of(0, 0, area.width(), area.height()));~
scene.zig~if (v.screen.card) |card| card.kit.sweep(card, true);~
scene.zig~        if (w.dress.under) |*u| u.fresh.clear();~
scene.zig~        for (&s.panes) |*u| u.fresh.clear();~
scene.zig~            try s.lookBelow(v, menu, list);~
paint.zig~if (!onScreen(e, r).intersect(area).empty()) return false;~_ = r;
paint.zig~if (!onScreen(e, r).intersect(area).empty()) return false;~if (r.x0 < 99999) return false;
paint.zig~        return n == m.items.items.len;~        return true;
client.zig~                next.* = .{};~
layer.zig~if (rest.width() * 2 >= screen.width() and rest.height() * 2 >= screen.height()) left = rest;~left = rest;
layer.zig~if (s.zone < 0) screen else left~left
layer.zig~        if (w.layer.told) |told| if (!std.meta.eql(told, s.sizeIn(w.layer.room))) w.tell();\n~
layer.zig~(s.zone > 0) != keeps~(s.zone > 9999) == keeps
server.zig~std.sort.insertion(*Window, v.layers.items, {}, lower);~
server.zig~            .maximized, .tiled => w.tell(),~            .maximized, .tiled => {},
server.zig~w.shown and s.keys and (s.level == .top or s.level == .overlay)~w.shown and s.keys
server.zig~w.shown and s.keys and (~w.shown and (
server.zig~if (i == top) if (v.layerUnder(.top~if (i == 0 and top > 0) if (v.layerUnder(.top
server.zig~if (v.layerUnder(.overlay, x, y)) |hit| return .{ .app = hit };~
server.zig~        if (first) v.scene.appear(v, w);\n    }\n\n    fn lower~    }\n\n    fn lower
scene.zig~if (w.kind == .layer and !opens(w)) return;~
scene.zig~if (!opens(w)) return;~
scene.zig~g.layer = w.layer.state.level;~
window.zig~if (w.shown and w.kind == .popup) server.changed();\n        if (w.kind == .layer) server.dropLayer(w);~if (w.shown and w.kind == .popup) server.changed();
window.zig~        w.layer.told = null;~
scene.zig~w.dress.moving or w.dress.live != null) w.dress.rest~w.dress.moving) w.dress.rest
scene.zig~        if (!d.moving) if (d.live) |*live|~        if (d.moving) if (d.live) |*live|
pair.zig~!page.part.?.sync and std.meta~std.meta
pair.zig~std.meta.eql(page.size(), now)) return page~true) return page
pair.zig~w.agreed.serial == w.goal.serial or ~
pair.zig~!pair.framed or pair.page.waiting~pair.page.waiting
server.zig~        v.join(w);\n        v.raise(w);~        v.raise(w);
server.zig~if (up.shown) break;~break;
client.zig~                c.server.join(w);\n~
server.zig~v.scene.appear(v, w);\n    }~}
server.zig~v.scene.forget(w);~
scene.zig~        d.place.jump(about(r, small));\n~
scene.zig~if (d.gone) return;~
scene.zig~w.size[0] == 0 or s.ghosts.items.len >= most_ghosts~w.size[0] == 0
scene.zig~s.now -| d.old_at < 100 * ms;\n        if (!whole~false;\n        if (!whole
scene.zig~        d.gone = how == .closed;\n~
scene.zig~        if (!d.moving) d.place.jump(floats(from));\n~
scene.zig~!d.moving and (d.old == null or d.kept)) return;~!d.moving) return;
scene.zig~if (v.focus.carries(w)) d.place.shift~if (false) d.place.shift
scene.zig~!d.kept and w.surface.news()) if (card)~d.kept and w.surface.news()) if (card)
surface.zig~!(same_view and s.transform == 0)~!((same_view or s.scale > 0) and s.transform == 0)
surface.zig~(src[k] + @as(f64, @floatFromInt(end))~(@as(f64, @floatFromInt(end))
surface.zig~@floor(px) - 1 else @ceil(px) + 1~@floor(px) - 9 else @ceil(px) + 9
pair.zig~left == 0 or left > 1 << 31~left == 0
pair.zig~, units| {\n                if (@abs~, units| {\n                if (false and @abs
pair.zig~of_screen, @ceil(of_screen)~1, 1 + 0 * of_screen
surface.zig~        try s.callbacks.appendSlice(s.client.gpa(), ch.callbacks.items);\n        ch.callbacks.clearRetainingCapacity();\n~
surface.zig~what.frame = old.frame;~_ = old;
window.zig~(w.bar() > 0 or server.focus.choosing() != null)~(w.bar() > 0)
window.zig~(w.bar() > 0 or server.focus.choosing() != null)~(server.focus.choosing() != null)
window.zig~if (!same and w.shown~if ((!same or true) and w.shown
surface.zig~if (pair.page == s) w.letPairGo() else~if (pair.page == s) {} else
surface.zig~if (ch.picture == .none) {\n            w.letPairGo();~if (ch.picture == .none and w.kind == .none) {\n            w.letPairGo();
window.zig~        w.dropPair();\n        if (w.kind~        if (w.kind
pace.zig~l.period * 3 / 4, l.usual + l.margin~l.period, l.usual + l.margin
pace.zig~l.period * 3 / 4, l.usual + l.margin~l.period * 3 / 4, 0
pace.zig~l.took = @max(l.took, took);~
scene.zig~if (is_small) area = frame;~
scene.zig~if (s.moving) v.changed();~
scene.zig~or lost) {~or (lost and w == 0)) {
scene.zig~if (!s.zone_on and done(s.zone_seen, s.now)) s.zone.jump~if (false) s.zone.jump
scene.zig~s.chooser == null or s.chooser_is != is~s.chooser == null
scene.zig~if (d.bar != null and std.meta.eql(d.bar_is, is)) return;~if (d.bar != null) return;
scene.zig~s.shades_are[which] != s.version~false
scene.zig~if (f.shot.texture.id != shot.texture.id) f.shot.deinit();~
scene.zig~if (d.live) |*at| if (at.texture.id != shot.texture.id) at.deinit();~
trim.zig~if (place >= room) return null;~if (place >= room + 9) return null;
trim.zig~.maximize => if (can_grow) 1 else return null,~.maximize => 1,
trim.zig~const hole = c.shapeOf(box, radius, e);~const hole = c.shapeOf(box, 0, e);
trim.zig~if (inside > 0) pixel.*~if (false) pixel.*
focus.zig~            f.setOurs(v, null);\n~
act.zig~if (at < last) return error.Bad;~
act.zig~if (much == 1) s.glide = null;~
paint.zig~for (fresh.rects()) |r| try t.spoil(onScreen(e, r));~for (fresh.rects()) |r| _ = onScreen(e, r);
paint.zig~try t.spoil(old.look.rect);~
paint.zig~if (highest != null and was < highest.?)~if (false)
paint.zig~while (gone.next()) |i| try t.spoil(t.old.items[i.*].look.rect);~_ = gone.next();
paint.zig~.fy = -1, .y = w }~.fy = -1, .y = w + 1 }
paint.zig~- 1, @as(f64, @floatFromInt(r.y0)) - 1~+ 2, @as(f64, @floatFromInt(r.y0)) + 2
scene.zig~return s.addSmall(windows, list);~return;
paint.zig~        new.key = e.key | 1 << 63;~
paint.zig~        new.look.clip = clip;~
paint.zig~to[0] + (r[0] - from[0]) * fit~to[0] + r[0] * fit
surface.zig~if (!b.destroyed) s.client~if (true) s.client
surface.zig~pic.deinit(gpa);\n        try s.read~if (b.width == 0) pic.deinit(gpa);\n        try s.read
surface.zig~if (all) {~if (all and s.scale == 9) {
card.zig~if (solid) f.glTexParameteri(gl.texture_2d, gl.texture_swizzle_a~if (solid and width == 0) f.glTexParameteri(gl.texture_2d, gl.texture_swizzle_a
objects.zig~pic.solid and pic.copy == null~pic.solid and pic.copy != null
objects.zig~if (got == 0) return error.Failed;~if (got == 0) return;
client.zig~r.data.buffer.destroyed = true;~
client.zig~if (parent.within(s))~if (false)
window.zig~if (picture and !w.answered)~if (false)
window.zig~const cut = f.intersect(all);~const cut = f;
surface.zig~if (!part.empty()) all = all.around(~if (s.scale == 9) all = all.around(
wire.zig~const fds: usize = @min(~const fds = @min(
window.zig~w.surface.window = null;~
wire.zig~std.mem.copyForwards(sys.fd_t, c.in_fds[0..c.in_fd_count], c.in_fds[1 .. c.in_fd_count + 1]);~
server.zig~v.pointer[0] / per + by[0]~v.pointer[0] / per + by[0] / per
server.zig~const drew = may_draw and v~const drew = (may_draw or true) and v
pace.zig~l.dearest[1] = l.dearest[0];~
pace.zig~missed and !l.surprise~missed
pace.zig~l.margin = @min(l.margin + ms / 2, l.period / 2);~
monitor.zig~if (!m.plain() or~if (
input.zig~h.alt != 0) return~true) return
window.zig~w.leaveParent();\n~
window.zig~if (!w.closed and w.parent != null) w.shown = true;~w.shown = true;
window.zig~const from: [2]i32 = if (w.parent) |parent| parent.corner() else .{ 0, 0 };~const from: [2]i32 = .{ 0, 0 };
popup.zig~if (may.flip) {~if (false) {
focus.zig~if (f.button_count > 0) {~if (false) {
focus.zig~} else if (f.press.client != c) return false;~} else if (f.press.client != c and menus.len > 9) return false;
focus.zig~f.closeMenus();\n                send = false;~send = false;
focus.zig~if (f.menus.items.len > 0 and f.menus.items[0].surface.client != h.surface.client) return null;~if (f.menus.items.len > 99 and f.menus.items[0].surface.client != h.surface.client) return null;
focus.zig~return s.client == c and serial == f.enter_serial;~return s.client == c and (serial == f.enter_serial or serial != f.enter_serial);
focus.zig~if (pressed == (at != null)) return;~if (pressed and at != null) return;
focus.zig~if (version >= 8) {~if (version >= 8 or a.v120 != 0) {
focus.zig~if (f.keys_on == s) f.keys_on = null;~
focus.zig~            v.clipboard.tell(s.client);~            if (v.serial == 0) v.clipboard.tell(s.client);
focus.zig~            v.marked.tell(s.client);~            if (v.serial == 0) v.marked.tell(s.client);
focus.zig~if (to[0] == w.x and to[1] == w.y and std.meta.eql(drop, m.drop)) return;~if (to[0] == w.x and to[1] == w.y) return;
focus.zig~            f.aimKeys(v);\n            ours~            ours
share.zig~if (!s.has(kind)) return sys.close(fd);~if (!s.has(kind)) return;
share.zig~if (old != source) old.cancel();~
share.zig~source.client = null;~
client.zig~op(I, "receive") => if (c.server.focus.keyClient() == c) s.ask~op(I, "receive") => if (c.server.focus.keyClient() == c or c.server.serial != 0) s.ask
client.zig~if (r.opcode == op(I, "set_selection") and c.server.focus.keyClient() == c)~if (r.opcode == op(I, "set_selection"))
server.zig~t.* = 0;~
server.zig~v.app_cursor_version == v.focus.cursor_version)~true)
server.zig~v.shown_count += 1;~
server.zig~if (v.focus.held(v, want)) |to|~if (@as(?[2]f64, want)) |to|
focus.zig~if (h.lock) return null;~
focus.zig~if (now == want and now.covers(f.spot[0], f.spot[1])) return;~if (now == want) return;
focus.zig~const front = if (v.activeWindow()) |w| s != null and s.?.topWindow() == w else false;~const front = s != null;
focus.zig~if (h.over or !h.covers(f.spot[0], f.spot[1])) return;~if (!h.covers(f.spot[0], f.spot[1])) return;
focus.zig~if (h.over or !h.covers(f.spot[0], f.spot[1])) return;~if (h.over) return;
focus.zig~if (f.under != s or !h.covers(hint[0], hint[1])) return;~if (f.under != s) return;
focus.zig~if (f.frame_due) f.frame();~if (f.frame_due) f.frame_due = false;
hold.zig~if (!on and h.once) h.over = true;~
hold.zig~if (!s.takesMouse(x, y)) return false;~if (!s.takesMouse(x, y) and h.over) return false;
hold.zig~const r = part.intersect(other).intersect(all);~const r = part.intersect(all);\n            _ = other;
hold.zig~if (far < least) {~if (true) {
hold.zig~if (h.next_hint) |hint| h.hint = hint;~
client.zig~if (s.hold != null) return~if (false) return
client.zig~if (c.server.focus.keyClient() == c) c.server.marked.tellDevice(c, r.newId(0));~
client.zig~if (c.server.focus.keyClient() == c) return c.server.marked.set(c.server, source);~if (true) return c.server.marked.set(c.server, source);
client.zig~if (r.opcode == op(I, "receive")) {\n            if (c.server.focus.keyClient() == c)~if (r.opcode == op(I, "receive")) {\n            if (c.server.focus.keyClient() == c or c.server.serial != 0)
surface.zig~discard(c, &ch.feedbacks);~
card.zig~if (!c.cursor.empty()) try c.behind.add(card.gpa, c.cursor);~
card.zig~            try card.mount(c);\n            c.stale = true;~            try card.mount(c);
card.zig~if (t.filter != filter) {~if (false) {
card.zig~(map.low[0] + 0.5) / w)~(map.low[0] - 3) / w)
card.zig~for (damage.rects()) |r| c.behind~for (damage.rects()[0..damage.rects().len / 2]) |r| c.behind
objects.zig~try pic.unsent.add(gpa, r);~if (r.empty()) try pic.unsent.add(gpa, r);
drm.zig~if (index < m.offset or index - m.offset >= 64) continue;~if (index < m.offset) continue;
drm.zig~@max(formats_end, modifiers_end) > blob.len~@max(formats_end, 0 * modifiers_end) > blob.len
pace.zig~if (l.from == 0) return;~
pace.zig~if (took <= l.dearest[0]) return;~
window.zig~if (w.leads_solid[0] and page.painted.x1 > 0)~if (false)
window.zig~        w.leads = null;\n        w.pageCame();~        w.leads = null;
window.zig~std.meta.eql(f, w.inner())) 0 else left;~(std.meta.eql(f, w.inner()) and left == 0)) 0 else left;
window.zig~if (left == 0 or left > 1 << 31) return 0;~if (left == 0) return 0;
window.zig~(w.asked_in == server.pictures or w.sent.items.len > 0)~(w.sent.items.len > 0)
window.zig~(w.asked_in == server.pictures or w.sent.items.len > 0)~(w.asked_in == server.pictures)
window.zig~if (w.leads == null) goal.place else at:~if (w.leads == null or w.leads != null) goal.place else at:
window.zig~if ((goal.mode == .fullscreen) != (was.mode == .fullscreen))~if (false)
pair.zig~if (!pair.framed or w.leads == pair.page) pair.want~if (!pair.framed or (w.leads == pair.page and pair.until == 0)) pair.want
pair.zig~std.meta.eql(s.size(), want)) return null;~(std.meta.eql(s.size(), want) and s.size() == null)) return null;
surface.zig~if (next != null) s.painted = s.solid;~s.painted = s.solid;
surface.zig~if (s.picture == null) w.meet() else w.pageCame();~w.pageCame();
surface.zig~if (at.window) |w| if (w.leads == s) w.meet();~
server.zig~            v.pictures += 1;~
scene.zig~r.area() * 6 < Rect~r.area() * 0 > Rect
scene.zig~if (!same) x.quiet = now;~if (!same) x.quiet = @min(x.quiet, now);
scene.zig~ or now -| x.since >= most;~;
scene.zig~if (w.dress.swap) |x| if (!x.open) return;~
scene.zig~over.opacity = 1 - mix;~over.opacity = 1 - mix * 0;
scene.zig~if (w.kind == .window and w.goal.mode == .normal and !r.empty()~if (w.kind == .popup and w.goal.mode == .normal and !r.empty()
server.zig~(w.goal.mode == .fullscreen or w.dress.swap != null)~(w.goal.mode == .fullscreen)
capture.zig~if (c.way == .window and c.face == null) c.way = .screen;~
capture.zig~if (v.focus.drag != null or v.focus.walking != null or v.focus.killing or c.wanted != null) return true;~if (c.wanted != null) return true;
capture.zig~@max(a[0], b[0]) + 1~@max(a[0], b[0])
capture.zig~if (!d.moved and d.sides.none()) c.area = null;~
capture.zig~if (c.pointer) if (c.arrow) |*a| over(out, r, &a.plate, a.at);~
capture.zig~if (w.shown and w.surface.client.is_panel and std~if (w.shown and std
capture.zig~const far = if (m.shift) 1 else c.px(step);~const far = c.px(step);
capture.zig~        v.focus.captureEnded(v);~
shortcuts.zig~if (is(m, .{ .shift = true })) return .{ .capture = .{ .way = .screen, .at_once = true } };~
server.zig~.capture = .read(c.keys.capture)~.capture = .read(c.keys.clipboard)
capture.zig~if (!shell.captures()) return false;~if (!shell.captures() and false) return false;
capture.zig~if (goes == stays) return~if (goes == stays and false) return
capture.zig~c.area = if (d.start.empty()) null else d.start;~c.area = if (d.start.empty()) null else c.area;
capture.zig~            if (v.in_use == w) c.face = c.faces.items.len - 1;~            c.face = c.faces.items.len - 1;
capture.zig~if (c.close and c.way == .area) try~if (c.close and false) try
capture.zig~if (c.close and c.way == .area) try~if (c.close) try
capture.zig~if (p[0] + gap + side <= all.x1) p[0] + gap else p[0] - gap - side~p[0] + gap
rest.zig~if (r.asleep) return false;\n        if (r.state == .dark) {~if (r.state == .dark) {
rest.zig~if (v.time -% p.since > nudge_within) p.* = .{ .since = v.time };~
rest.zig~if (p.way < nudge) return false;~
rest.zig~if (r.asleep) return true;\n        const was~const was
rest.zig~        r.calm = 0;\n        r.asked~        r.asked
rest.zig~if (w.told == on) return;~
rest.zig~k.computer = k.computer or k.screen;~
rest.zig~if (r.elsewhere) return;\n~
rest.zig~r.quiet = if (k.screen) 0 else~r.quiet = if (false) 0 else
rest.zig~r.calm = if (k.computer) 0 else~r.calm = if (k.screen) 0 else
rest.zig~if (now < w.from) w.from = 0;~
rest.zig~const now = if (w.hands) r.still else r.quiet;\n            // Something~const now = r.quiet;\n            // Something
rest.zig~if (r.state != .awake) r.wake(v);\n        } else if~{}\n        } else if
rest.zig~if (r.state == .awake) v.changed();\n            r.state = .dimming;~r.state = .dimming;
rest.zig~if (r.asked) |at| if (r.calm - at < ask_again) return;~if (r.asked != null) return;
rest.zig~if (r.asked) |at| if (r.calm - at < ask_again) return;~
rest.zig~if (r.elsewhere) return null;~
rest.zig~(w.hands or !k.screen)) {~true) {
rest.zig~if (after > 0 and !k.screen) switch~if (after > 0) switch
rest.zig~.dimming => least = @min(least, after + dimming -| r.quiet),~.dimming => {},
rest.zig~if (late > 0 and !k.computer) least~if (late > 0) least
rest.zig~(if (r.asked) |at| at + ask_again else late)~late
rest.zig~v.focus.letGo(v, v.time);~
rest.zig~v.capture.end(v);~
rest.zig~r.sleep = false;\n        r.state = .dark;~r.state = .dark;
rest.zig~r.woke = v.time;~
rest.zig~r.stir(v);\n        if (v.shell)~if (v.shell)
rest.zig~if (v.shell) |*s| s.woke();~
rest.zig~s.moving = true;~
rest.zig~.from = if (hands) r.still else r.quiet~.from = 0
rest.zig~if (x.surface == s) {\n            x.surface = null;~if (x.surface == s) {
rest.zig~if (r.asleep) return true;~if (r.asleep and false) return true;
rest.zig~r.stir(v);\n        return was;~r.stir(v);\n        return was and false;
rest.zig~        r.asked = null;\n~
rest.zig~v.changed();\n    }\n    fn tell~_ = v;\n    }\n    fn tell
rest.zig~if (v.time -% at < deaf) return;~if (v.time -% at < deaf and false) return;
seat.zig~if (seat.hold < 0) seat.hold~seat.hold
seat.zig~if (seat.hold >= 0) sys.close(seat.hold);~
seat.zig~.sleeps else .woke~.woke else .sleeps
rest.zig~if (v.visible(w)) break true;~if (v.visible(w) or true) break true;
rest.zig~(id == null or id.? == w.id)~(id == null or id.? == w.id or true)
=~
server.zig~            ready = true;~            ready = false;
server.zig~.go => ready = true,~.go => {},
pair.zig~|ch| if (ch.waitsFor()) |fd| return .{ .fd = fd };~|ch| if (ch.waitsFor()) |_| return .{ .millis = left };
pair.zig~|ch| if (ch.waitsFor()) |fd| return .{ .fd = fd };~|_| {}
client.zig~if (!card.takes(fourcc, it.planes.modifier)) return~if (false) return
client.zig~if (least > size) return~if (false) return
client.zig~.buffer => |b| {\n                    b.destroyed = true;\n                    b.unref();\n                },\n                else~else
client.zig~point.* = null;\n            }~}
client.zig~if (s.sync_id != 0) return c.conn.fail~if (false) return c.conn.fail
objects.zig~if (b.uses == 0 and !b.destroyed)~if (!b.destroyed)
objects.zig~from.fresh or from.texture.generation != card.generation~from.fresh
objects.zig~if (!sync.done(fd)) return sync.dup(fd);~if (false) return sync.dup(fd);
surface.zig~if (s.waiting.items.len == 0 and ch.waitsFor() == null) return s.apply(ch);~if (ch.waitsFor() == null) return s.apply(ch);
surface.zig~for (ch.parts.items) |*of| if (of.changes.waitsFor()) |fd| return fd;~
surface.zig~if (std.mem.findScalar(*Surface, list.items, s)) |i| _ = list.swapRemove(i);~if (std.mem.findScalar(*Surface, list.items, s)) |i| std.mem.doNotOptimizeAway(i);
surface.zig~const part = pic.buffer != null and !all~const part = pic.buffer != null and false and !all
card.zig~const fence = card.busyWith(frame) orelse return buffer.finished();~if (true) return buffer.finished();\n        const fence = card.busyWith(frame) orelse return buffer.finished();
card.zig~if (!sync.done(l.fence)) {~if (false) {
server.zig~linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING~linux.MFD.CLOEXEC
sync.zig~const fd = try sys.eventFd();\n    errdefer~const fd = try sys.eventFd();\n    if (point > 1) try sys.writeAll(fd, &.{ 1, 0, 0, 0, 0, 0, 0, 0 });\n    errdefer
server.zig~        if (v.lock.on) return if (v.lock.window) |w| if (w.pick(x, y)) |hit| .{ .app = hit } else null else null;~
focus.zig~if (v.lock.on) (if (v.lock.window) |w| w.surface else null) else ~
focus.zig~ and !v.lock.on) f.tap = v.time;~) f.tap = v.time;
focus.zig~                else => return false,\n            }\n            return true;\n        }\n        if (s == shortcuts.escape)~                else => {},\n            }\n        }\n        if (s == shortcuts.escape)
focus.zig~        if (s.topWindow()) |w| if (w.kind == .lock) return null;\n~
share.zig~        if (c.server.lock.on) return;~
capture.zig~        if (v.lock.on) return true;~
focus.zig~        v.capture.end(v);\n        v.capture.drop();\n        f.cancelDrag(v);~        f.cancelDrag(v);
focus.zig~        f.cancelDrag(v);\n        f.endWalk(v, false);\n        f.killing~        f.killing
shell.zig~if (!v.lock.on) {\n                v.leaving = true;\n            }~v.leaving = true
rest.zig~if (!k.screen and !v.lock.on)~if (!k.screen)
scene.zig~        if (v.lock.covered) {~        if (v.lock.covered and v.lock.window != null) {
lock.zig~        if (l.drawn) l.safe = true;~        l.safe = true;
lock.zig~        l.holder = null;\n        l.ours = true;~        l.holder = null; l.end(c.server);
lock.zig~(c.is_lock or !l.own_program)~true
lock.zig~else !c.is_lock;~else true;
lock.zig~        if (unseen) l.safe = true;~
lock.zig~(unseen or l.window~(l.window
lock.zig~if (!l.ours) l.end(v);~l.end(v);
lock.zig~        if (h.client != w.surface.client or h.id != w.lock_id) return;~
server.zig~        v.lock.resized(v);~
panel.zig~if (now -| r.since >= hangs) spawn~if (now -| r.since > hangs + 99) spawn
panel.zig~        if (q.is == .lock) {\n            if (!server.lock.alone()) return null;\n            if (q.running) |r| if~        if (q.is == .lock) {\n            if (q.running) |r| if
server.zig~        if (v.lock.due(now)) |left| least = @min(least orelse left, left);~
rest.zig~        v.lock.work(v);~
lock.zig~        // If nobody sees the screen now, the next one to look finds it covered: also when that is before the next turn.\n        l.work(v);~
rest.zig~        if (v.lock.wants.sleep) _ = v.lock.want(v);~
rest.zig~if (r.quiet - after - dimming >=~if (r.quiet - after >=
rest.zig~.dark => if (!v.lock.on and v.lock.own_program)~.dark => if (v.lock.own_program)
lock.zig~.wants = l.wants, ~
seat.zig~if (seat.path_len == 0 or !std.mem.eql(u8, m.path, seat.path())) return null;~
seat.zig~ and !m.is(session_interface, "Unlock")) return;~) return;
focus.zig~        if (it == .lock) return v.lock.want(v);~        if (it == .lock) { _ = v.lock.want(v); return true; }
lock.zig~            l.drop(v, w);\n        };~        };
surface.zig~        if (ch.opacity) |v| s.opacity = v;~
paint.zig~.opacity = s.opacity~.opacity = 1
client.zig~            s.opacity_id = 0;\n            s.pending.opacity = 1;~            s.opacity_id = 0;
lock.zig~l.window != null and l.drawn and !v.rest.dark()~l.window != null and l.drawn
lock.zig~!v.rest.elsewhere) v.scene.unlock(v);~!v.rest.elsewhere) {}
L
