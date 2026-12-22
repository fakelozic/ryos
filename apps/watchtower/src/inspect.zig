//! The window about one app or process: what it is, its files and connections, what Linux counts
//! of it, and its controls. What it shows is read by `detail.zig`, on another thread.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const columns = @import("columns.zig");
const detail = @import("detail.zig");
const facts = @import("facts.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const table = @import("table.zig");
const words = @import("words.zig");

const draw = zui.draw;
const Ui = zui.Ui;
const Rect = draw.Rect;
const App = app_mod.App;
const Item = model_mod.Item;
const Pal = look.Pal;
const put = look.put;
const style = look.style;
const nan = std.math.nan(f32);

/// The same for every tab: nothing moves when another is chosen.
pub const height = 560;
/// Where the part that scrolls begins.
const body_top = 112;

const mono: zui.text.Style = .{ .face = look.Face.mono.id(), .size = 12 };

/// Draws it on its sheet `r`; `close` is where the close button begins.
pub fn view(ui: *Ui, app: *App, pal: *const Pal, r: Rect, close: f32) void {
    const it = app.inspected() orelse return;
    const w = &app.inspect;
    const x = r.x + 22;
    const clip: Rect = .{ .x = r.x + 1, .y = r.y + body_top, .w = r.w - 2, .h = r.h - body_top - 1 };
    w.body = clip;
    w.scroll = look.onPixel(ui.info.scale, std.math.clamp(w.scroll, 0, w.scroll_most));
    var b: Body = .{ .ui = ui, .app = app, .pal = pal, .it = it, .d = app.learnt(), .x = x, .right = r.right() - 22, .y = clip.y - w.scroll, .clip = clip };

    // What is above first: a press on it is a press on it, wherever the rest is scrolled to.
    ui.list.pushClip(clip) catch |e| ui.fail(e);
    switch (w.tab) {
        .overview => b.overview(),
        .files => b.files(),
        .sockets => b.sockets(),
        .linux => b.kernel(),
        .control => b.control(),
    }
    ui.list.popClip() catch |e| ui.fail(e);
    const tall = b.y + w.scroll - clip.y + 14;
    const most = @max(0, tall - clip.h);
    if (most != w.scroll_most) {
        w.scroll_most = most;
        if (w.scroll > most) ui.refresh();
    }
    if (b.bring) |bottom| {
        // The last of it, or as much as there is room for.
        const to = std.math.clamp(w.scroll + bottom - clip.bottom() + 14, 0, most);
        if (to != w.scroll) ui.refresh();
        w.scroll = to;
    }
    if (w.scroll > 0) {
        look.element(ui, "above");
        look.hair(ui, clip.x, clip.y, clip.w, pal.hair);
    }
    bar(ui, app, pal, clip, tall);

    head(ui, app, pal, it, r, x, close);
    if (b.act) |a| {
        switch (a) {
            .into => |id| app.goInto(id),
            .fold => {
                w.open = !w.open;
                w.reveal = w.open;
            },
            .copy => |s| app.copy(s),
            .unlock => app.unlock_asked = true,
            .nice => w.choosing = !w.choosing,
            .change => |c| app.ask(c),
            .end => |force| app.askFor(it, force),
        }
        ui.refresh();
    }
    if (w.choosing and w.tab == .control) choices(ui, app, pal, &b, r);
}

/// The way back, the picture, the name, and the tabs.
fn head(ui: *Ui, app: *App, pal: *const Pal, it: *const Item, r: Rect, x: f32, close: f32) void {
    const w = &app.inspect;
    const mid = r.y + 36;
    var at = x;
    if (w.from) |id| {
        const br: Rect = .{ .x = x - 7, .y = mid - 15.5, .w = 31, .h = 31 };
        const p = look.press(ui, pal, "inspect back", br, 6);
        look.symbol(ui, .left, br.x + 6.5, mid, 18, if (p.over) pal.ink else pal.sub);
        if (p.hit) {
            app.goBack();
            ui.refresh();
        }
        if (p.over) if (app.model.byId(id)) |a| {
            // Where it leads, in place of nothing: the tabs' row has room at its end.
            _ = put(ui, style(.text, 12), app.fmt("Back to {s}", .{a.name}), r.right() - 22, r.y + 86.5, .right, 120, pal.sub);
        };
        at += 31;
    }
    look.element(ui, "inspect name");
    table.icon(ui, app, pal, it, at, mid, 33);
    _ = put(ui, .{ .face = look.Face.title.id(), .size = 18, .spacing = -0.5 }, it.name, at + 42, mid - 1, .left, close - at - 52, pal.ink);

    const st = style(.medium, 12.5);
    const tabs = std.enums.values(app_mod.Tab);
    var wide: [tabs.len]f32 = undefined;
    var all: f32 = 6 + 2 * (tabs.len - 1);
    for (tabs, &wide) |t, *v| {
        v.* = @ceil(look.wide(ui, st, t.title())) + 20;
        all += v.*;
    }
    const tm = r.y + 86.5;
    look.element(ui, "inspect tabs");
    look.box(ui, .{ .x = x, .y = tm - 16.5, .w = all, .h = 33 }, .{ .radius = 8, .fill = pal.fade });
    var tx = x + 3;
    for (tabs, wide, 0..) |t, tw, n| {
        const tr: Rect = .{ .x = tx, .y = tm - 13.5, .w = tw, .h = 27 };
        const h = look.handleN(ui, "inspect tab", n, tr);
        if (look.clicked(ui, h, tr)) {
            app.setTab(t);
            ui.refresh();
        }
        const on = w.tab == t;
        if (on) look.box(ui, tr, .{ .radius = 6, .fill = pal.elev.mix(pal.ink, 0.06) });
        _ = put(ui, st, t.title(), tx + tw / 2, tm, .middle, null, if (on or h.hovered) pal.ink else pal.sub);
        tx += tw + 2;
    }
}

/// The strip that moves it.
fn bar(ui: *Ui, app: *App, pal: *const Pal, clip: Rect, tall: f32) void {
    const w = &app.inspect;
    if (w.scroll_most <= 0) return;
    const track: Rect = .{ .x = clip.right() - 8, .y = clip.y + 4, .w = 5, .h = clip.h - 14 };
    const size = @max(28, track.h * clip.h / tall);
    const grip = ui.handle("inspect bar", .{ .x = clip.right() - 13, .y = track.y, .w = 13, .h = track.h });
    while (ui.dragged(grip)) |d| switch (d.phase) {
        .grab, .move => {
            w.scroll = std.math.clamp((d.y - size / 2 - track.y) / @max(1, track.h - size), 0, 1) * w.scroll_most;
            ui.refresh();
        },
        else => {},
    };
    look.element(ui, "inspect bar");
    const y = track.y + (track.h - size) * w.scroll / w.scroll_most;
    look.box(ui, .{ .x = track.x, .y = y, .w = 5, .h = size }, .{ .radius = 2.5, .exponent = draw.circle_exponent, .fill = if (grip.hovered or grip.held) pal.dim else pal.track });
}

/// What couldn't be read, in the one place that says so.
fn kept(b: *Body, r: detail.Refused) void {
    if (!r.any()) return;
    const fixed = b.app.inspect.tab == .control;
    const say = if (fixed)
        (if (r.all()) "Another user’s process: only an admin can change it." else b.app.fmt("Only an admin can change {d} of its {d} processes.", .{ r.count, r.of }))
    else if (!r.all())
        b.app.fmt("{d} of its {d} processes are locked.", .{ r.count, r.of })
    else if (r.other)
        "Another user’s process: this is locked."
    else
        "This process guards itself: this is locked.";
    b.y += 4;
    const mid = b.y + 17;
    var end = b.right;
    if (!fixed) switch (b.app.rights) {
        .off, .refused => end = b.key("inspect unlock", "Show with password", mid, .unlock) - 12,
        .asking => if (b.shows(34)) {
            b.element();
            end -= put(b.ui, style(.text, 12.5), "Waiting for your password …", b.right, mid, .right, null, b.pal.sub) + 12;
        },
        .on, .missing => {},
    };
    if (b.shows(34)) {
        b.element();
        look.symbol(b.ui, if (fixed) .info else .lock, b.x, mid, 15, b.pal.sub);
        _ = put(b.ui, style(.text, 12.5), say, b.x + 23, mid, .left, end - b.x - 23, b.pal.txt);
    }
    b.y += 38;
}

const Act = union(enum) {
    into: u64,
    fold,
    copy: []const u8,
    /// Ask for the password.
    unlock,
    nice,
    change: @FieldType(app_mod.Change, "what"),
    end: bool,
};

/// The part under the tabs, drawn from the top down.
const Body = struct {
    ui: *Ui,
    app: *App,
    pal: *const Pal,
    it: *Item,
    /// Null until it is read, and for a second gone by.
    d: ?*const detail.Detail,
    x: f32,
    right: f32,
    /// Where the next thing goes.
    y: f32,
    clip: Rect,
    n: u64 = 0,
    act: ?Act = null,
    /// Bring what ends here into sight.
    bring: ?f32 = null,

    /// Whether any of the next `h` is in sight.
    fn shows(b: *const Body, h: f32) bool {
        return b.y < b.clip.bottom() and b.y + h > b.clip.y;
    }
    fn element(b: *Body) void {
        look.elementN(b.ui, "inspect", b.n);
        b.n += 1;
    }

    const Touch = struct { hit: bool = false, over: bool = false, held: bool = false };
    /// Something to press, as far as it is in sight.
    fn touch(b: *Body, name: []const u8, n: u64, r: Rect) Touch {
        const top = @max(r.y, b.clip.y);
        const end = @min(r.bottom(), b.clip.bottom());
        if (end <= top) return .{};
        const part: Rect = .{ .x = r.x, .y = top, .w = r.w, .h = end - top };
        const h = look.handleN(b.ui, name, n, part);
        const hit = look.clicked(b.ui, h, part);
        return .{ .hit = hit, .over = h.hovered or h.held, .held = h.held };
    }
    fn plate(b: *Body, t: Touch, r: Rect) void {
        if (t.over) look.box(b.ui, r, .{ .radius = 6, .fill = if (t.held) b.pal.track.withAlpha(0.55) else b.pal.fade });
    }

    /// A button at the right end, as far as it is in sight. Gives back its left edge.
    fn key(b: *Body, id: []const u8, w: []const u8, mid: f32, does: Act) f32 {
        const st = style(.medium, 12.5);
        const wide = @ceil(look.wide(b.ui, st, w)) + 22;
        const r: Rect = .{ .x = b.right - wide, .y = mid - 14, .w = wide, .h = 28 };
        const t = b.touch(id, 0, r);
        if (t.hit) b.act = does;
        if (r.y < b.clip.bottom() and r.bottom() > b.clip.y) {
            b.element();
            look.box(b.ui, r, .{ .radius = 7, .fill = if (t.held) b.pal.track.withAlpha(0.55) else if (t.over) b.pal.fade else b.pal.track.withAlpha(0), .border = .{ .width = 1, .color = if (t.over) b.pal.track else b.pal.hair } });
            _ = put(b.ui, st, w, r.x + wide / 2, mid, .middle, null, if (t.over) b.pal.ink else b.pal.txt);
        }
        return r.x;
    }

    /// Small words with a big one under each, three in a row.
    fn specs(b: *Body, list: []const [2][]const u8) void {
        const each = (b.right - b.x + 22) / 3;
        for (list, 0..) |s, i| {
            const col = i % 3;
            if (b.shows(60)) {
                if (col == 0) b.element();
                const x = b.x + each * @as(f32, @floatFromInt(col));
                _ = put(b.ui, style(.text, 12), s[0], x, b.y + 17, .left, each - 22, b.pal.sub);
                _ = put(b.ui, style(.medium, 14), s[1], x, b.y + 40, .left, each - 22, b.pal.ink);
            }
            if (col == 2 or i + 1 == list.len) b.y += 60;
        }
    }

    fn title(b: *Body, w: []const u8, aside: []const u8) void {
        if (b.shows(32)) {
            b.element();
            const tw = put(b.ui, style(.strong, 13.5), w, b.x, b.y + 17, .left, null, b.pal.ink);
            _ = put(b.ui, style(.text, 12), aside, b.right, b.y + 17, .right, b.right - b.x - tw - 16, b.pal.sub);
        }
        b.y += 32;
    }

    fn say(b: *Body, w: []const u8) void {
        const st = style(.text, 12);
        var lines: [4][]const u8 = undefined;
        const n = zui.text.layout.wrap(b.ui.fonts, st, w, b.right - b.x, &lines);
        for (lines[0..n]) |l| {
            if (b.shows(18)) {
                b.element();
                _ = put(b.ui, st, std.mem.trim(u8, l, " "), b.x, b.y + 9, .left, b.right - b.x, b.pal.sub);
            }
            b.y += 18;
        }
    }

    fn rule(b: *Body) void {
        b.element();
        look.hair(b.ui, b.x, b.y, b.right - b.x, b.pal.hair);
        b.y += 10;
    }

    /// Words at the left, what they are at the right.
    fn line(b: *Body, name: []const u8, value: []const u8) void {
        if (b.shows(30)) {
            b.element();
            const nw = put(b.ui, style(.text, 13), name, b.x, b.y + 15, .left, null, b.pal.sub);
            _ = put(b.ui, style(.medium, 13), if (value.len > 0) value else "—", b.right, b.y + 15, .right, b.right - b.x - nw - 16, b.pal.ink);
        }
        b.y += 30;
    }

    /// The same for an address: a press copies it.
    fn place(b: *Body, name: []const u8, value: []const u8, n: u64) void {
        if (b.shows(26)) {
            const room = b.right - b.x - 66;
            const vw = @min(room, look.wide(b.ui, mono, value));
            const r: Rect = .{ .x = b.right - vw - 8, .y = b.y + 1, .w = vw + 16, .h = 24 };
            const t = b.touch(name, n, r);
            if (t.hit) b.act = .{ .copy = value };
            b.element();
            b.plate(t, r);
            _ = put(b.ui, style(.text, 13), name, b.x, b.y + 13, .left, null, b.pal.sub);
            _ = put(b.ui, mono, value, b.right, b.y + 13, .right, room, if (t.over) b.pal.ink else b.pal.txt);
        }
        b.y += 26;
    }

    /// Words from a machine, all of them, in a frame. A press copies `copied`.
    fn path(b: *Body, name: []const u8, w: []const u8, copied: []const u8) void {
        var lines: [240][]const u8 = undefined;
        const room = b.right - b.x - 20;
        const n = zui.text.layout.wrap(b.ui.fonts, mono, w, room, &lines);
        const step = 20;
        const r: Rect = .{ .x = b.x, .y = b.y, .w = b.right - b.x, .h = @as(f32, @floatFromInt(@max(1, n))) * step + 16 };
        const t: Touch = if (copied.len > 0) b.touch(name, 0, r) else .{};
        if (t.hit) b.act = .{ .copy = copied };
        if (b.shows(r.h)) {
            b.element();
            look.box(b.ui, r, .{ .radius = 6, .fill = if (t.held) b.pal.track.withAlpha(0.55) else b.pal.fade, .border = .{ .width = 1, .color = if (t.over) b.pal.track else b.pal.track.withAlpha(0) } });
            const from: usize = @intFromFloat(@max(0, (b.clip.y - r.y - 8) / step));
            for (lines[@min(from, n)..n], @min(from, n)..) |l, i| {
                const mid = r.y + 8 + step * (@as(f32, @floatFromInt(i)) + 0.5);
                if (mid - step > b.clip.bottom()) break;
                _ = put(b.ui, mono, std.mem.trim(u8, l, " "), b.x + 10, mid, .left, room, b.pal.txt);
            }
            if (n == 0) _ = put(b.ui, mono, "—", b.x + 10, r.y + 18, .left, room, b.pal.sub);
        }
        b.y += r.h;
    }

    // ── overview ────────────────────────────────────────────────────────────────────────────

    /// A command line is shown this far; past that nobody reads.
    const most_shown = 4000;

    fn overview(b: *Body) void {
        const app = b.app;
        const it = b.it;
        const eyes = app.eyes();
        const back = app.pin != null;
        const main = app.main(it) orelse it;
        const parts = app.parts(it);
        var n: [4][48]u8 = undefined;
        b.specs(&.{
            .{ "Process ID", app.fmt("{d}", .{main.pid}) },
            .{ "User", if (it.user.len > 0) it.user else "—" },
            .{ "Status", if (back) "—" else it.state.words() },
            .{ "CPU", app.hold(words.amount(.cpu, eyes.part(it, .cpu), &n[0])) },
            .{ "Memory", app.hold(words.amount(.mem, eyes.part(it, .mem), &n[0])) },
            .{ "Threads", app.fmt("{d:.0}", .{eyes.part(it, .threads)}) },
        });

        b.y += 8;
        if (b.shows(20)) {
            b.element();
            _ = put(b.ui, style(.text, 12), "Command line", b.x, b.y + 8, .left, null, b.pal.sub);
        }
        b.y += 23;
        const known = if (b.d) |d| d.cmd.len > 0 else false;
        const cmd = if (known) b.d.?.cmd else main.cmd;
        const all = if (known) b.d.?.cmd_len else cmd.len;
        const show = cmd[0..until(cmd, most_shown)];
        // The list keeps only the start of a long one.
        const more = all > show.len or (!known and cmd.len >= 1000);
        b.path("command line", if (more) app.fmt("{s} …", .{show}) else show, cmd);
        if (all > show.len) {
            b.y += 5;
            b.say(app.fmt("And {s} more letters.", .{words.whole(all - show.len, &n[0])}));
        }
        b.y += 14;

        const parent = app.model.byPid(main.parent, app.at());
        const by = if (parent) |p| p.name else if (b.d) |d| d.parent else "";
        b.line("Parent", if (main.parent == 0) "Linux itself" else if (by.len > 0) app.fmt("{s} · {d}", .{ by, main.parent }) else app.fmt("{d}", .{main.parent}));
        const now = if (back) app.model.wall(app.at()) else app.wall();
        b.line("Started", app.fmt("{s} · {s} {s}", .{ words.clock(it.started, app.wall(), app.twelve, &n[0]), words.ago(now - it.started, &n[1]), if (back) "before" else "ago" }));
        b.line("Priority", if (back) "" else app.fmt("Nice {d}", .{it.nice}));
        const moves = eyes.number(it, .read);
        b.line("Read / write", if (std.math.isNan(moves)) "" else app.fmt("{s} / {s}", .{ words.amount(.disk, moves, &n[0]), words.amount(.disk, eyes.number(it, .write), &n[1]) }));
        b.line("Control group", columns.shortGroup(it.group));
        if (it.app != null or parts == 1) if (b.d) |d| kept(b, d.refused);

        if (parts > 1) b.processes(parts) else if (!back) b.threads(main);
    }

    /// The line that unfolds what is under it.
    fn fold(b: *Body, w: []const u8) bool {
        const open = b.app.inspect.open;
        b.y += 4;
        b.element();
        look.hair(b.ui, b.x, b.y, b.right - b.x, b.pal.hair);
        b.y += 9;
        const r: Rect = .{ .x = b.x - 7, .y = b.y + 1, .w = look.wide(b.ui, style(.medium, 13), w) + 14 + 20, .h = 28 };
        const t = b.touch("inspect fold", 0, r);
        if (t.hit) b.act = .fold;
        if (b.shows(30)) {
            b.element();
            b.plate(t, r);
            look.symbol(b.ui, if (open) .down else .right, b.x - 2, b.y + 15, 14, if (t.over) b.pal.ink else b.pal.sub);
            _ = put(b.ui, style(.medium, 13), w, b.x + 18, b.y + 15, .left, null, if (t.over) b.pal.ink else b.pal.txt);
        }
        b.y += 32;
        return open;
    }

    /// After what was unfolded: into sight with it.
    fn unfolded(b: *Body, top: f32) void {
        if (!b.app.inspect.reveal) return;
        b.app.inspect.reveal = false;
        b.bring = @min(b.y, top + b.clip.h - 24);
    }

    const row_high = 28;

    fn processes(b: *Body, count: usize) void {
        const app = b.app;
        const top = b.y;
        if (!b.fold(app.fmt("Processes ({d})", .{count}))) return;
        for (app.inspect.order.items) |id| {
            defer b.y += row_high;
            if (!b.shows(row_high)) continue;
            const p = app.model.byId(id) orelse continue;
            const r: Rect = .{ .x = b.x - 7, .y = b.y + 1, .w = b.right - b.x + 14, .h = row_high - 2 };
            const t = b.touch("inspect process", id, r);
            if (t.hit) b.act = .{ .into = id };
            b.row(t, r, p.name, p.pid, app.eyes().part(p, .cpu), true);
        }
        b.unfolded(top);
    }

    fn threads(b: *Body, main: *const Item) void {
        const app = b.app;
        const list: []const detail.Thread = if (b.d) |d| d.threads else &.{};
        const count: usize = if (list.len > 0) list.len else @intFromFloat(main.v[@backingInt(model_mod.Part.threads)]);
        const top = b.y;
        if (!b.fold(app.fmt("Threads ({d})", .{count}))) return;
        // Of the whole processor, as everywhere.
        const cores: f32 = @floatFromInt(@max(1, app.model.machine.threads));
        for (list) |t| {
            defer b.y += row_high;
            if (b.shows(row_high)) b.row(.{}, .{ .x = 0, .y = 0, .w = 0, .h = 0 }, t.name, t.id, t.cpu / cores, false);
        }
        if (list.len > 0) b.unfolded(top);
    }

    fn row(b: *Body, t: Touch, r: Rect, name: []const u8, id: u32, cpu: f32, leads: bool) void {
        const mid = b.y + row_high / 2;
        var n: [24]u8 = undefined;
        b.element();
        b.plate(t, r);
        const end = b.right - @as(f32, if (leads) 22 else 0);
        _ = put(b.ui, style(.text, 13), name, b.x + 18, mid, .left, b.right - b.x - 180, if (t.over) b.pal.ink else b.pal.txt);
        _ = put(b.ui, style(.text, 12), b.app.fmt("{d}", .{id}), end - 62, mid, .right, null, b.pal.sub);
        _ = put(b.ui, style(.medium, 13), b.app.hold(words.amount(.cpu, cpu, &n)), end, mid, .right, null, b.pal.ink);
        if (leads) look.symbol(b.ui, .right, b.right - 13, mid, 13, if (t.over) b.pal.ink else b.pal.sub);
    }

    /// Of a second gone by only what the list keeps is known.
    fn gone(b: *Body) bool {
        if (b.app.pin == null) return false;
        b.say("This is only known live.");
        return true;
    }

    // ── files ───────────────────────────────────────────────────────────────────────────────

    fn files(b: *Body) void {
        const app = b.app;
        b.y += 4;
        const d = b.d orelse {
            b.title("Open files", if (app.pin != null) "—" else "");
            _ = b.gone();
            return;
        };
        const one = app.parts(b.it) == 1;
        var n: [3][32]u8 = undefined;
        const count = d.files.len + d.more_files;
        b.title("Open files", if (d.refused.all()) "—" else app.fmt("{s} file{s}  ·  {s} pipe{s}  ·  {s} socket{s}", .{ words.whole(count, &n[0]), plural(count), words.whole(d.pipes, &n[1]), plural(d.pipes), words.whole(d.sockets, &n[2]), plural(d.sockets) }));
        kept(b, d.refused);
        for (d.files, 0..) |f, i| {
            const high = 26;
            defer b.y += high;
            if (!b.shows(high)) continue;
            const r: Rect = .{ .x = b.x - 8, .y = b.y + 1, .w = b.right - b.x + 16, .h = high - 2 };
            const t = b.touch("inspect file", i, r);
            if (t.hit) b.act = .{ .copy = f.path };
            b.element();
            b.plate(t, r);
            const mid = b.y + high / 2;
            var from = b.x;
            if (one) {
                _ = put(b.ui, mono, app.fmt("{d}", .{f.fd}), b.x + 30, mid, .right, null, b.pal.sub);
                from += 42;
            }
            var end = b.right;
            if (f.times > 1) end -= put(b.ui, style(.text, 12), app.fmt("× {d}", .{f.times}), end, mid, .right, null, b.pal.sub) + 12;
            _ = put(b.ui, mono, b.tail(f.path, end - from), from, mid, .left, end - from, if (t.over) b.pal.ink else b.pal.txt);
        }
        if (d.more_files > 0) {
            b.y += 6;
            b.say(app.fmt("And {s} more.", .{words.whole(d.more_files, &n[0])}));
        }
    }

    /// The end of a path says what it is: a long one loses its start.
    fn tail(b: *Body, s: []const u8, room: f32) []const u8 {
        if (look.wide(b.ui, mono, s) <= room) return s;
        const left = room - look.wide(b.ui, mono, "…");
        var low: usize = 0;
        var high = s.len;
        while (low < high) {
            var mid = (low + high) / 2;
            while (mid < high and s[mid] & 0xc0 == 0x80) mid += 1;
            if (look.wide(b.ui, mono, s[mid..]) <= left) {
                if (mid == high) break;
                high = mid;
            } else low = mid + 1;
        }
        while (high < s.len and s[high] & 0xc0 == 0x80) high += 1;
        return b.app.fmt("…{s}", .{s[high..]});
    }

    // ── sockets ─────────────────────────────────────────────────────────────────────────────

    fn sockets(b: *Body) void {
        const app = b.app;
        const eyes = app.eyes();
        const back = app.pin != null;
        var n: [2][32]u8 = undefined;
        const link = app.model.machine.link;
        b.specs(&.{
            .{ "Received", app.hold(words.amount(.net, eyes.number(b.it, .down), &n[0])) },
            .{ "Sent", app.hold(words.amount(.net, eyes.number(b.it, .up), &n[0])) },
            .{ "Interface", if (back or link.len == 0) "—" else link },
        });
        b.y += 8;
        const d = b.d orelse {
            b.title("Connections", if (back) "—" else "");
            _ = b.gone();
            return;
        };
        const all = d.links.len + d.more_links;
        b.title("Connections", if (d.refused.all()) "—" else words.whole(all, &n[0]));
        kept(b, d.refused);
        if (d.refused.all()) return;
        if (all == 0) {
            b.say("No network connections.");
            b.y += 10;
        }
        for (d.links, 0..) |l, i| {
            const high: f32 = if (l.remote.len > 0) 88 else 62;
            if (!b.shows(high)) {
                b.y += high;
                continue;
            }
            const y = b.y;
            if (i > 0) {
                b.element();
                look.hair(b.ui, b.x, y, b.right - b.x, b.pal.hair);
            }
            b.y += 3;
            b.line("Protocol", app.fmt("{s} · {s}", .{ if (l.udp) "UDP" else "TCP", l.state.words() }));
            b.y -= 2;
            b.place("Local", l.local, l.inode);
            if (l.remote.len > 0) b.place("Remote", l.remote, l.inode);
            b.y = y + high;
        }
        if (d.more_links > 0) {
            b.y += 6;
            b.say(app.fmt("And {s} more.", .{words.whole(d.more_links, &n[0])}));
            b.y += 8;
        }
        if (d.unix > 0) {
            b.rule();
            b.title("UNIX sockets", app.fmt("{d} between programs on this PC", .{d.unix}));
            for (d.unix_names, 0..) |w, i| {
                const r: Rect = .{ .x = b.x - 8, .y = b.y + 1, .w = b.right - b.x + 16, .h = 24 };
                if (b.shows(26)) {
                    const t = b.touch("inspect unix", i, r);
                    if (t.hit) b.act = .{ .copy = w };
                    b.element();
                    b.plate(t, r);
                    _ = put(b.ui, mono, b.tail(w, b.right - b.x), b.x, b.y + 13, .left, b.right - b.x, if (t.over) b.pal.ink else b.pal.txt);
                }
                b.y += 26;
            }
        }
    }

    // ── linux ───────────────────────────────────────────────────────────────────────────────

    fn kernel(b: *Body) void {
        const app = b.app;
        const none: detail.Linux = .{};
        const l = if (b.d) |d| &d.linux else &none;
        const many = app.parts(b.it) > 1;
        b.y += 4;
        b.title("Memory accounting", "");
        b.specs(&.{
            .{ "Resident · RSS", b.bytes(l.rss) },
            .{ "Proportional · PSS", b.bytes(l.pss) },
            .{ "Swap", b.bytes(l.swap) },
        });
        b.y += 2;
        b.say(if (many) "RSS counts each mapping in full. PSS splits shared pages between the processes using them. The values here cover the entire app." else "RSS counts each mapping in full. PSS splits shared pages between the processes using them.");
        b.y += 6;
        if (b.d) |d| kept(b, d.refused);
        if (app.pin != null) {
            _ = b.gone();
            b.y += 6;
        }

        b.y += 6;
        b.rule();
        b.title("Scheduling and files", "");
        const read = b.d != null;
        b.line("Policy", if (l.policy.len > 0 or !read) l.policy else "Differs");
        var c: [120]u8 = undefined;
        b.line("Allowed CPUs", if (l.cpus.len > 0 or !read) app.hold(ranges(l.cpus, &c)) else "Differs");
        if (!many) b.line("Wait channel", l.wait);
        b.line("Open descriptors", b.whole(if (l.fds) |n| n else null));
        if (!many) {
            b.line("File limit · soft / hard", if (l.limit) |v| app.fmt("{s} / {s}", .{ b.whole(v[0]), b.whole(v[1]) }) else "");
            b.line("Context switches · voluntary", b.whole(if (l.switches) |v| v[0] else null));
            b.line("Context switches · forced", b.whole(if (l.switches) |v| v[1] else null));
        }

        b.y += 6;
        b.rule();
        b.title("Control group · cgroup v2", "");
        const group = if (l.group.len > 0) l.group else b.it.group;
        b.path("control group", group, group);
        b.y += 8;
        if (l.groups > 1) {
            b.say(app.fmt("Its processes are in {d} groups. This is the first one’s.", .{l.groups}));
            b.y += 4;
        }
        b.line("CPU quota", if (l.quota) |q| (if (q == detail.Linux.unlimited) "Unlimited" else app.fmt("{d}% of one thread", .{q})) else "");
        b.line("CPU weight", b.whole(l.weight));
        b.line("Memory in group", b.bytes(l.group_memory));
        b.line("Memory limit", b.bytes(l.group_limit));
        b.line("Tasks in group", b.whole(l.tasks));
        b.line("Out-of-memory kills", b.whole(l.kills));
    }

    fn bytes(b: *Body, v: ?u64) []const u8 {
        const n = v orelse return "—";
        if (n == detail.Linux.unlimited) return "Unlimited";
        var s: [32]u8 = undefined;
        return b.app.hold(words.amount(.mem, @floatCast(@as(f64, @floatFromInt(n)) / facts.gib), &s));
    }
    fn whole(b: *Body, v: ?u64) []const u8 {
        const n = v orelse return "—";
        if (n == detail.Linux.unlimited) return "Unlimited";
        var s: [32]u8 = undefined;
        return b.app.hold(words.whole(n, &s));
    }

    // ── control ─────────────────────────────────────────────────────────────────────────────

    /// Where the field for the priority is, from the top of the body.
    const field_mid = 48;

    fn control(b: *Body) void {
        const app = b.app;
        const it = b.it;
        const pal = b.pal;
        const st = style(.text, 13);
        b.y += 15;
        b.element();
        const why: ?[]const u8 = if (app.pin != null)
            "Go live first to change anything."
        else if (!app.closable(it))
            "This has to keep running."
        else
            null;
        if (why) |w| {
            _ = put(b.ui, st, w, b.x, b.y, .left, b.right - b.x, pal.sub);
            b.y += 15;
            return;
        }
        const parts = app.parts(it);
        _ = put(b.ui, st, if (it.app == null and parts > 1) app.fmt("Applies to all {d} processes of {s}.", .{ parts, it.name }) else app.fmt("Applies to process {d}.", .{(app.main(it) orelse it).pid}), b.x, b.y, .left, b.right - b.x, pal.sub);

        const refused = if (b.d) |d| d.refused else detail.Refused{};
        const free = !refused.all();
        const mid = b.clip.y + field_mid;
        _ = put(b.ui, style(.strong, 13), "CPU priority", b.x, mid, .left, null, pal.ink);
        const r = field(b);
        const on = free and b.d != null and b.d.?.nice != null;
        const t: Touch = if (on) b.touch("inspect priority", 0, r) else .{};
        if (t.hit) b.act = .nice;
        const nice = if (b.d) |d| d.nice orelse it.nice else it.nice;
        b.element();
        const lit = t.over or app.inspect.choosing;
        look.box(b.ui, r, .{ .radius = 7, .fill = if (lit) pal.elev else pal.flat, .border = .{ .width = 1, .color = if (lit) pal.track else pal.hair } });
        _ = put(b.ui, style(.medium, 12.5), levelWords(app, nice), r.x + 14, mid, .left, r.w - 44, if (on) (if (lit) pal.ink else pal.txt) else pal.dim);
        look.symbol(b.ui, .down, r.right() - 24, mid, 14, if (lit) pal.ink else pal.sub);

        b.y = mid + 24;
        if (free) {
            if (b.d) |d| if (d.lowest > levels[0].nice) {
                _ = put(b.ui, style(.text, 12), "You can lower it, but only an admin can raise it again.", b.right, b.y + 9, .right, null, pal.sub);
            };
        }
        if (!free) kept(b, refused);

        // The buttons stay where they are, whatever is said above them.
        const y = mid + 78;
        const holdable = app.holdable(it);
        const held = app.isHeld(it);
        var x = b.right;
        x = b.button("inspect force", "Force stop", x, y, pal.bad, free, .{ .end = true }) - 7;
        x = b.button("inspect end", "End task", x, y, pal.txt, free, .{ .end = false }) - 7;
        _ = b.button("inspect hold", if (held) "Resume" else "Suspend", x, y, pal.txt, free and holdable, .{ .change = if (held) .wake else .pause });
        b.y = y + 16;
        if (free) kept(b, refused);
        if (!holdable) {
            b.y += 12;
            _ = put(b.ui, style(.text, 12), "Watchtower can’t suspend itself.", b.right, b.y + 9, .right, null, pal.sub);
            b.y += 18;
        }
    }

    fn field(b: *const Body) Rect {
        return .{ .x = b.right - 166, .y = b.clip.y + field_mid - 16, .w = 166, .h = 32 };
    }

    /// Dim, and nothing to press, where it can't be done.
    fn button(b: *Body, id: []const u8, name: []const u8, x: f32, mid: f32, ink: draw.Color, can: bool, does: Act) f32 {
        if (can) {
            var hit = false;
            const left = look.button(b.ui, b.pal, id, name, x, mid, 32, ink, &hit);
            if (hit) b.act = does;
            return left;
        }
        const s = style(.medium, 12.5);
        const w = @ceil(look.wide(b.ui, s, name)) + 24;
        b.element();
        look.box(b.ui, .{ .x = x - w, .y = mid - 16, .w = w, .h = 32 }, .{ .radius = 7, .border = .{ .width = 1, .color = b.pal.hair } });
        _ = put(b.ui, s, name, x - w / 2, mid, .middle, null, b.pal.dim.withAlpha(0.6));
        return x - w;
    }
};

const Level = struct { name: []const u8, nice: i8 };
const levels = [_]Level{
    .{ .name = "High", .nice = -10 },
    .{ .name = "Above normal", .nice = -5 },
    .{ .name = "Normal", .nice = 0 },
    .{ .name = "Below normal", .nice = 5 },
    .{ .name = "Low", .nice = 10 },
    .{ .name = "Idle", .nice = 19 },
};

fn levelWords(app: *App, nice: i8) []const u8 {
    for (levels) |l| if (l.nice == nice) return app.fmt("{s} ({d})", .{ l.name, nice });
    return app.fmt("Nice {d}", .{nice});
}

/// The priorities to choose from, over the rest.
fn choices(ui: *Ui, app: *App, pal: *const Pal, b: *const Body, sheet: Rect) void {
    const d = b.d orelse return;
    const w = &app.inspect;
    const f = b.field();
    const each = 33;
    const r: Rect = .{ .x = f.x, .y = f.bottom() + 5, .w = f.w, .h = each * levels.len + 10 };
    const away = ui.handle("inspect away", sheet);
    while (ui.dragged(away)) |x| if (x.phase == .grab) {
        w.choosing = false;
        ui.refresh();
    };
    const plate = ui.handle("inspect choices", r);
    while (ui.dragged(plate)) |_| {}
    look.element(ui, "inspect choices");
    look.sheet(ui, pal, r, 10);
    for (levels, 0..) |l, i| {
        const lr: Rect = .{ .x = r.x + 5, .y = r.y + 5.5 + each * @as(f32, @floatFromInt(i)), .w = r.w - 10, .h = 32 };
        const on = d.nice != null and d.nice.? == l.nice;
        const can = l.nice >= d.lowest;
        var over = false;
        if (can) {
            const h = look.handleN(ui, "inspect level", i, lr);
            over = h.hovered or h.held;
            if (look.clicked(ui, h, lr)) {
                w.choosing = false;
                if (!on) app.ask(.{ .nice = l.nice });
                ui.refresh();
            }
            look.elementN(ui, "inspect level", i);
            if (over) look.box(ui, lr, .{ .radius = 6, .fill = if (h.held) pal.track.withAlpha(0.55) else pal.fade });
        } else look.elementN(ui, "inspect level", i);
        _ = put(ui, style(.medium, 12.5), levelWords(app, l.nice), lr.x + 9, lr.y + 16, .left, lr.w - 34, if (!can) pal.dim.withAlpha(0.6) else if (over) pal.ink else pal.txt);
        if (on) look.symbol(ui, .check, lr.right() - 8 - 14, lr.y + 16, 14, pal.ink);
    }
}

fn plural(n: usize) []const u8 {
    return if (n == 1) "" else "s";
}

/// "0-3,8-11" with the signs people write: "0–3, 8–11".
fn ranges(s: []const u8, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (s) |c| (switch (c) {
        '-' => w.writeAll("–"),
        ',' => w.writeAll(", "),
        else => w.writeByte(c),
    }) catch return s;
    return w.buffered();
}

/// The first `most` bytes, but no half letter.
fn until(s: []const u8, most: usize) usize {
    if (s.len <= most) return s.len;
    var n = most;
    while (n > 0 and s[n] & 0xc0 == 0x80) n -= 1;
    return n;
}

test "a long command line is cut between letters" {
    try std.testing.expectEqual(@as(usize, 3), until("abc", 9));
    try std.testing.expectEqual(@as(usize, 2), until("abcd", 2));
    try std.testing.expectEqual(@as(usize, 1), until("aéd", 2));
    var b: [40]u8 = undefined;
    try std.testing.expectEqualStrings("0–3, 8", ranges("0-3,8", &b));
}
