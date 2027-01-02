//! ghost-kitty, RyOS's terminal: Ghostty's library behind it and zui in front. This file
//! is the window: its loop, the keys and the mouse. `tab.zig` is a program and what it printed,
//! `look.zig` draws.

const builtin = @import("builtin");
const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const look_mod = @import("look.zig");
const tab_mod = @import("tab.zig");
const config = @import("config.zig");
const fonts_mod = @import("fonts.zig");
const Helper = @import("helper.zig").Helper;
const drop = @import("drop.zig");
const queue = @import("queue.zig");
const Find = @import("find.zig").Find;
const frost = @import("frost");

const Tab = tab_mod.Tab;
const Look = look_mod.Look;
const Hit = look_mod.Hit;
const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const POLL = std.os.linux.POLL;
const button = input.pointer.button;

/// The library tells of every sequence it doesn't know; that is nothing for the person.
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size, .log_level = .err };

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, over: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn malloc_trim(pad: usize) c_int;

const most_pasted = 1 << 24;
/// Two clicks within this are one double click.
const twice_ms = 400;
const rows_a_notch = 3;
/// While the window is pulled to another size, its programs hear of it no more often than this: each one
/// draws everything anew.
const resize_ns = 100 * std.time.ns_per_ms;
/// A selection pulled past the edge goes on by a row this often.
const pull_ns = 25 * std.time.ns_per_ms;
/// After this long without a word from any program it is tidied up: the helper goes, and the lines out of sight
/// are pressed together.
const tidy_ns = std.time.ns_per_s;
/// A new tab's prompt comes out of the letters of the tab before it in this time.
const fade_ns = 120 * std.time.ns_per_ms;
/// So long a search goes on before keys and programs are looked after again.
const find_ns = 4 * std.time.ns_per_ms;
/// So long what the programs print is taken, all tabs together, before keys and the picture have their turn.
const listen_ns = 4 * std.time.ns_per_ms;
/// How soon it is looked whether the program of a closed tab is gone: each time after twice as long, and
/// after the last time only when something else happens. A program may stay for good.
const gone_ns = [2]u64{ 5 * std.time.ns_per_ms, 5 * std.time.ns_per_s };

const Main = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: sys.Environ,
    start: tab_mod.Start,
    config: config.Config,
    file: *config.File,
    file_slot: ?usize = null,
    /// What the desktop looks like.
    desk: *zui.dbus.look.Follow,
    desk_slot: ?usize = null,
    /// Larger or smaller than the settings say, for this window.
    zoom: f32 = 0,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    chrome: surface.Chrome = .{},
    clipboard: input.Clipboard,
    clipboard_slot: usize = 0,
    /// What is being read to be pasted.
    pasting: ?Pasting = null,
    paste_slot: ?usize = null,
    letters: *fonts_mod.Letters,
    font_slot: ?usize = null,
    renderer: text.Renderer,
    list: draw.List,
    damage: draw.Damage,
    look: Look,
    tabs: std.ArrayList(*Tab) = .empty,
    front: usize = 0,
    /// The tab seen last: it stays until the one in front has something to show.
    before: u64 = 0,
    next_id: u64 = 1,
    helper: Helper = .{},
    tidy_at: ?u64 = null,
    /// Something large was given back since the memory was last handed to the system.
    freed: bool = false,
    fade: ?Fade = null,
    /// The next picture isn't made before this while a program prints without end.
    paint_at: u64 = 0,
    /// Programs of closed tabs, until they are gone; when to look for that, and how long after it again.
    gone: std.ArrayList(spawn.pid_t) = .empty,
    gone_at: u64 = 0,
    gone_wait: u64 = 0,
    grid: tab_mod.Grid = .{ .cols = 80, .rows = 24, .w = 8, .h = 17 },
    built: [3]u32 = .{ 0, 0, 0 },
    /// When the programs were last told of a new size, and whether they are to be told of one.
    told_size: u64 = 0,
    regrid: bool = false,
    title_buf: [128]u8 = undefined,
    title_len: usize = 0,
    rounded: ?bool = null,
    active: bool = false,
    changed: bool = true,
    /// When it was started, if that is to be told.
    trace: ?u64 = null,
    closing: bool = false,
    /// The window has been seen; before that it waits for the prompt.
    shown: bool = false,
    glass: ?bool = null,
    /// RyOS's window program takes this window's word for what shines through it. 0: there is none.
    frost: u32 = 0,
    /// The glass of our own that was asked for last.
    pane: ?Pane = null,
    behind: config.Behind = .settings,
    // The mouse.
    edge: u32 = 0,
    at: [2]f32 = .{ 0, 0 },
    over: Hit = .none,
    /// Where the menu was asked for.
    menu: ?[2]f32 = null,
    /// The list of themes is open, at this row.
    themes: ?usize = null,
    ask: ?Ask = null,
    question: look_mod.Question = undefined,
    detail_buf: [160]u8 = undefined,
    quote_buf: [400]u8 = undefined,
    notice_buf: [120]u8 = undefined,
    notice_len: usize = 0,
    count_buf: [48]u8 = undefined,
    /// What was looked for last, in any tab.
    sought: std.ArrayList(u8) = .empty,
    /// When the selection goes on, while the mouse holds it past the edge.
    pull_at: u64 = 0,
    /// Where the left button went down among the letters; a selection starts once it moves on.
    from: ?Tab.Spot = null,
    selecting: bool = false,
    clicks: u8 = 0,
    clicked: u32 = 0,
    /// The button the program was told of.
    told: ?vt.input.MouseButton = null,
    last_cell: ?vt.Coordinate = null,
    wheel: i32 = 0,
    fine: f32 = 0,

    /// The window as it was with the tab before, and since when it goes over into the new one.
    const Fade = struct { pixels: []u32, size: [2]u32, began: u64 };

    fn tab(m: *Main) *Tab {
        return m.tabs.items[m.front];
    }

    /// What is asked before it is done.
    const Ask = union(enum) {
        close_tab: u64,
        close_window,
        /// The words, which are freed with it, and the tab they are for.
        paste: struct { to: u64, words: []const u8 },
    };

    /// Where a paste goes: to a tab's program, or to the words that tab is looked through for.
    const Target = struct { tab: u64, find: bool };

    /// A paste on its way here. It is for one tab only, and given up once another one is in front.
    const Pasting = struct {
        reading: input.clipboard.Reading,
        to: Target,
        /// It wasn't copied but dropped here: files, or words. Whoever it is from hears once it is read.
        dropped: ?input.clipboard.Kind = null,
    };

    fn open(m: *Main) !void {
        try m.openWith(m.start);
    }

    fn openWith(m: *Main, start: tab_mod.Start) !void {
        if (m.tabs.items.len == Look.max_tabs) return m.notify("There is room for {d} tabs", .{Look.max_tabs});
        try m.tabs.ensureUnusedCapacity(m.gpa, 1);
        var buf: [4096]u8 = undefined;
        const folder = if (m.tabs.items.len > 0) m.tab().folder(&buf) else null;
        const new: *Tab = try .open(m.gpa, m.io, m.next_id, start, folder, m.grid, &m.config.scheme);
        const place = if (m.tabs.items.len > 0) m.front + 1 else 0;
        m.tabs.insertAssumeCapacity(place, new);
        m.next_id += 1;
        m.show(place);
    }

    fn show(m: *Main, i: usize) void {
        m.front = i;
        m.onlyHere();
        if (m.tab().settled) m.before = m.tab().id;
        m.menu = null;
        m.themes = null;
        m.from = null;
        m.selecting = false;
        m.changed = true;
    }

    fn close(m: *Main, loop: ?*surface.Loop, i: usize) void {
        const old = m.tabs.orderedRemove(i);
        if (old.slot) |s| if (loop) |l| l.remove(s);
        m.leave(old.pid);
        if (m.ask) |a| if (a == .close_tab and a.close_tab == old.id) m.unask();
        m.helper.leave(old.id);
        old.close();
        m.gaveBack();
        if (m.tabs.items.len == 0) {
            m.closing = true;
            return;
        }
        m.show(if (m.front > i or m.front == m.tabs.items.len) m.front - 1 else m.front);
    }

    /// A paste is for the tab in front, and so is the question about it. Whoever goes to another tab, or loses
    /// this one, must not agree to something that goes where it isn't seen.
    fn onlyHere(m: *Main) void {
        const here = m.tab().id;
        if (m.pasting) |*p| if (p.to.tab != here) m.dropPaste();
        if (m.ask) |a| if (a == .paste and a.paste.to != here) m.unask();
    }

    /// `pid` is about to end, and is waited for beside everything else.
    fn leave(m: *Main, pid: spawn.pid_t) void {
        m.gone.append(m.gpa, pid) catch return;
        m.gone_wait = gone_ns[0];
        m.gone_at = sys.monoNs() + m.gone_wait;
    }

    /// Something large was given back: once it is quiet the system gets it.
    fn gaveBack(m: *Main) void {
        m.freed = true;
        m.tidy_at = sys.monoNs() + tidy_ns;
    }

    /// Closes a tab, after a question if something runs in it. It is closed in the loop, where its place
    /// among what is waited for is known.
    fn askClose(m: *Main, i: usize) void {
        const t = m.tabs.items[i];
        const pid = if (m.config.ask_close) t.running() else null;
        if (pid == null) {
            t.closing = true;
            return;
        }
        var name: [32]u8 = undefined;
        const said = std.fmt.bufPrint(&m.detail_buf, "{s} is still running in it.", .{Tab.nameOf(pid.?, &name) orelse t.name}) catch unreachable;
        m.raise(.{ .close_tab = t.id }, .{ .title = "Close this tab?", .detail = said, .yes = "Close" });
    }

    fn askCloseAll(m: *Main) void {
        var running: usize = 0;
        var name: [32]u8 = undefined;
        var first: []const u8 = "";
        if (m.config.ask_close) for (m.tabs.items) |t| if (t.running()) |pid| {
            if (running == 0) first = Tab.nameOf(pid, &name) orelse t.name;
            running += 1;
        };
        if (running == 0) {
            m.closing = true;
            return;
        }
        const said = (if (running == 1)
            std.fmt.bufPrint(&m.detail_buf, "{s} is still running.", .{first})
        else
            std.fmt.bufPrint(&m.detail_buf, "{s} and {d} more are still running.", .{ first, running - 1 })) catch unreachable;
        m.raise(.close_window, .{ .title = "Close the window?", .detail = said, .yes = "Close" });
    }

    fn raise(m: *Main, ask: Ask, question: look_mod.Question) void {
        m.unask();
        // Nor may a paste that comes only now take this question's place while one answers it.
        m.dropPaste();
        m.ask = ask;
        m.question = question;
        m.menu = null;
        m.themes = null;
        m.from = null;
        m.selecting = false;
        m.over = m.look.hit(m.at[0], m.at[1], m.above());
        m.changed = true;
    }

    fn unask(m: *Main) void {
        const a = m.ask orelse return;
        if (a == .paste) m.gpa.free(a.paste.words);
        m.ask = null;
        m.over = .none;
        m.changed = true;
    }

    fn agree(m: *Main) void {
        const a = m.ask orelse return;
        switch (a) {
            .close_tab => |id| for (m.tabs.items) |t| {
                if (t.id == id) t.closing = true;
            },
            .close_window => m.closing = true,
            .paste => |p| for (m.tabs.items) |t| {
                if (t.id == p.to) m.pasteNow(t, p.words);
            },
        }
        m.unask();
    }

    fn above(m: *Main) look_mod.Look.Above {
        return .{ .menu = m.menu, .themes = if (m.themes) |i| .{ .own = &m.config.own, .now = m.themeNow(), .at = i } else null, .question = if (m.ask != null) &m.question else null, .notice = if (m.notice_len > 0) m.notice_buf[0..m.notice_len] else null, .finder = m.finder() };
    }

    // ── Themes ──

    /// The row in use: 0 is what the settings say.
    fn themeNow(m: *const Main) usize {
        return if (m.config.picked) |i| 1 + @as(usize, i) else 0;
    }

    fn openThemes(m: *Main) void {
        m.menu = null;
        m.themes = m.themeNow();
        m.changed = true;
    }

    fn closeThemes(m: *Main) void {
        m.themes = null;
        m.over = m.look.hit(m.at[0], m.at[1], m.above());
        m.changed = true;
    }

    fn pickTheme(m: *Main, row: usize) void {
        m.closeThemes();
        m.file.pick(&m.config, if (row == 0) null else @intCast(row - 1)) catch return m.notify("The theme couldn’t be saved", .{});
        m.dress(m.file.read(m.gpa, m.desk.now));
    }

    fn finder(m: *Main) ?look_mod.Finder {
        const f = if (m.tab().find) |*f| f else return null;
        return .{ .field = &f.words, .typing = f.typing, .count = f.count(&m.count_buf), .low = f.low };
    }

    /// Says something at the lower edge, until it is clicked away.
    fn notify(m: *Main, comptime words: []const u8, args: anytype) void {
        m.notice_len = if (std.fmt.bufPrint(&m.notice_buf, words, args)) |said| said.len else |_| m.notice_buf.len;
        m.changed = true;
    }

    // ── Settings ──

    /// Takes the settings as they are now. What only counts for new tabs waits for one.
    fn dress(m: *Main, new: config.Config) void {
        const old = m.config;
        if (std.meta.eql(old, new)) return;
        m.config = new;
        m.notice_len = 0;
        if (new.trouble()) |what| m.notify("{s}", .{what}) else if (new.asleep > 0 and new.asleep_sum != old.asleep_sum)
            m.notify("Line {d} of the settings starts with #, so it doesn’t count", .{new.asleep});
        m.start.scrollback = new.scrollback;
        m.start.cursor = new.cursor;
        m.look.scheme = new.scheme;
        m.chrome.glass = new.blur;
        m.chrome.outline = outline(&new);
        for (m.tabs.items) |t| t.dress(&new.scheme);
        if (!std.mem.eql(u8, old.font(), new.font()) or old.font_style != new.font_style) {
            if (fonts_mod.Letters.load(m.env, new.font(), weightOf(&new))) |l| {
                for (m.letters.late.pids[0..m.letters.late.count]) |pid| m.leave(pid);
                m.letters.close();
                m.letters.* = l;
                m.renderer.cache.clear();
                m.checkFont();
            } else |_| m.notify("The font couldn't be read", .{});
        }
        m.measure();
    }

    fn checkFont(m: *Main) void {
        const asked = m.config.font();
        if (asked.len > 0 and m.notice_len == 0 and !std.ascii.startsWithIgnoreCase(m.letters.name(), asked))
            m.notify("There is no font \"{s}\"; this is {s}", .{ asked, m.letters.name() });
    }

    /// The letters have another size, or there are others.
    fn measure(m: *Main) void {
        m.look.measure(std.math.clamp(m.config.font_size + m.zoom, config.sizes[0], config.sizes[1]));
        m.built = .{ 0, 0, 0 };
        m.changed = true;
    }

    fn enlarge(m: *Main, by: f32) void {
        const now = m.config.font_size + m.zoom;
        m.zoom = std.math.clamp(now + by, config.sizes[0], config.sizes[1]) - m.config.font_size;
        m.measure();
    }

    /// Opens the settings in an editor, in a tab of their own.
    fn openSettings(m: *Main) !void {
        const path = m.file.make() orelse return m.notify("There is no folder for settings", .{});
        const edit = "for e in \"$VISUAL\" \"$EDITOR\" nano vim vi; do [ -n \"$e\" ] && command -v ${e%% *} > /dev/null && exec $e \"$1\"; done; echo \"No editor was found. The settings are in $1\"; read -r _";
        const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", edit, "settings", path };
        try m.openWith(.{ .argv = &argv, .shell = false, .scrollback = 0, .cursor = m.config.cursor });
    }

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.askCloseAll(),
            else => {},
        };
        if (try m.seat.handle(msg)) |event| try m.take(event);
        m.commit();
        try m.clipboard.handle(msg);
        try m.visited();
    }

    fn take(m: *Main, event: input.Event) !void {
        if (m.tabs.items.len == 0) return;
        switch (event) {
            .key => |*k| if (k.surface == m.window.surface.id) try m.key(k),
            .pointer => |*p| try m.pointer(p),
            else => {},
        }
    }

    // ── Keys ──

    /// Letters that came without a key of their own: "é" from "´" and "e".
    fn commit(m: *Main) void {
        const c = m.seat.takeCommit() orelse return;
        if (m.tabs.items.len == 0 or c.surface != m.window.surface.id or m.ask != null) return;
        if (m.finding()) |f| return m.seek(f, .{ .typed = c.text() });
        m.typed(c.text());
    }

    /// What is typed goes to the program, and the end comes into view.
    fn typed(m: *Main, bytes: []const u8) void {
        const t = m.tab();
        t.send(bytes);
        _ = t.selectNone();
        t.t.scrollViewport(.bottom);
        m.changed = true;
    }

    fn key(m: *Main, k: *const input.KeyEvent) !void {
        const t = m.tab();
        const written = m.seat.takeCommit();
        if (m.ask != null) {
            if (k.state == .pressed) switch (k.key) {
                .enter, .kp_enter => m.agree(),
                .escape => m.unask(),
                else => {},
            };
            return;
        }
        if (k.down()) {
            if (m.themes) |i| {
                const n = look_mod.Themes.rows;
                switch (k.key) {
                    .up => m.themes = (i + n - 1) % n,
                    .down => m.themes = (i + 1) % n,
                    .enter, .kp_enter => m.pickTheme(i),
                    else => m.closeThemes(),
                }
                m.changed = true;
                switch (k.key) {
                    .up, .down, .enter, .kp_enter, .escape => return,
                    else => {},
                }
            }
            if (m.menu != null) {
                m.menu = null;
                m.changed = true;
                if (k.key == .escape) return;
            }
            if (k.mods.ctrl and k.mods.shift and !k.mods.alt) {
                if (k.isKey(.c)) return m.copy();
                if (k.isKey(.v)) return m.paste();
                if (k.isKey(.t)) return m.open();
                if (k.isKey(.w)) return m.askClose(m.front);
                if (k.isKey(.f)) return m.openFind();
            }
            if (k.mods.ctrl and !k.mods.alt) {
                // With Shift it is "+" on many keyboards; "_" is something programs know.
                if (k.isKey(.equal) or k.key == .kp_plus) return m.enlarge(1);
                if (k.isKey(.minus) and !k.mods.shift or k.key == .kp_minus) return m.enlarge(-1);
                if ((k.isKey(.digit_0) or k.key == .kp_0) and !k.mods.shift) return m.enlarge(-m.zoom);
                if (k.isKey(.comma) and !k.mods.shift) return if (k.state == .pressed) m.openSettings();
            }
            if (k.mods.ctrl and !k.mods.alt and k.key == .tab) {
                const n = m.tabs.items.len;
                return m.show((m.front + if (k.mods.shift) n - 1 else 1) % n);
            }
            // With one tab there is nowhere to go, and the program gets the key as before.
            if (k.mods.alt and !k.mods.ctrl and !k.mods.shift and m.tabs.items.len > 1) {
                if (tabOf(k, m.tabs.items.len)) |n| return m.show(n);
            }
            if (k.mods.shift and !k.mods.ctrl and !k.mods.alt) switch (k.key) {
                .insert => return m.paste(),
                .page_up => return m.scroll(-@as(isize, m.grid.rows) + 1),
                .page_down => return m.scroll(@as(isize, m.grid.rows) - 1),
                else => {},
            };
        }
        if (m.finding()) |f| {
            if (k.down()) m.findKey(f, k, if (written) |*c| c.text() else "");
            return;
        }
        const physical = keyOf(k.key);
        const label: u21 = if (k.label >= ' ' and k.label < 0x7f) @intCast(k.label) else 0;
        const plain: u21 = if (label >= 'a' and label <= 'z') label else physical.codepoint() orelse label;
        // With Ctrl or Alt nothing is typed, but which letter it was is what the program asks for.
        var one: [1]u8 = undefined;
        var words: []const u8 = if (written) |*c| c.text() else "";
        const own = words.len > 0;
        if (!own and label != 0 and (k.mods.ctrl or k.mods.alt)) {
            one[0] = if (k.mods.shift) std.ascii.toUpper(@intCast(label)) else @intCast(label);
            words = &one;
        }
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        vt.input.encodeKey(&w, .{
            .action = switch (k.state) {
                .pressed => .press,
                .repeated => .repeat,
                .released => .release,
            },
            .key = physical,
            .mods = modsOf(k.mods),
            .consumed_mods = .{ .shift = k.mods.shift and own },
            .utf8 = words,
            .unshifted_codepoint = plain,
        }, .fromTerminal(&t.t)) catch return;
        if (w.end == 0) return;
        if (k.down()) m.typed(w.buffered()) else t.send(w.buffered());
    }

    // ── Finding ──

    /// The search what is typed goes to, if it goes to one.
    fn finding(m: *Main) ?*Find {
        const f = if (m.tab().find) |*f| f else return null;
        return if (f.typing) f else null;
    }

    /// Opens the box, with the words of last time in it for more of the same. They are marked, but nothing
    /// moves until one asks for a hit.
    fn openFind(m: *Main) void {
        const t = m.tab();
        m.changed = true;
        if (t.find == null) {
            t.find = .{};
            t.find.?.words.set(m.gpa, m.sought.items, m.sought.items.len);
            t.find.?.begin(m.gpa, &t.t, null);
        }
        t.find.?.typing = true;
        t.find.?.words.pickAll();
    }

    /// Puts the box away. The hit it was at stays selected.
    fn closeFind(m: *Main) void {
        const t = m.tab();
        if (t.find) |*f| f.select(&t.t);
        t.endFind();
        m.over = m.look.hit(m.at[0], m.at[1], m.above());
        // The lines it looked at are pressed together again.
        m.gaveBack();
        m.changed = true;
    }

    /// What is done to the words; other words are looked for at once.
    fn seek(m: *Main, f: *Find, what: union(enum) { typed: []const u8, pasted: []const u8, key: *const input.KeyEvent }) void {
        const was = f.words.changes;
        switch (what) {
            // A key like Enter may come with a letter that isn't one.
            .typed => |s| if (s.len > 0 and s[0] >= ' ' and s[0] != 0x7f) f.words.put(m.gpa, s),
            .pasted => |s| f.words.paste(m.gpa, s),
            .key => |k| _ = zui.runner.fieldKey(&f.words, m.gpa, k),
        }
        m.changed = true;
        if (f.words.changes == was) return;
        f.begin(m.gpa, &m.tab().t, .older);
        m.sought.clearRetainingCapacity();
        m.sought.appendSlice(m.gpa, f.words.text()) catch {};
    }

    fn findKey(m: *Main, f: *Find, k: *const input.KeyEvent, written: []const u8) void {
        m.changed = true;
        switch (k.key) {
            .escape => return m.closeFind(),
            .enter, .kp_enter => return f.go(if (k.mods.shift) .newer else .older),
            .up => return f.go(.older),
            .down => return f.go(.newer),
            else => {},
        }
        if (k.mods.ctrl and !k.mods.alt and k.isKey(.v)) return m.paste();
        m.seek(f, if (written.len > 0 and !k.mods.ctrl and !k.mods.alt) .{ .typed = written } else .{ .key = k });
    }

    fn findPress(m: *Main, part: look_mod.Finder.Part, again: bool) void {
        const f = if (m.tab().find) |*f| f else return;
        m.changed = true;
        switch (part) {
            .box => {},
            .field => {
                f.typing = true;
                if (again) f.words.pickAll() else f.words.place(m.look.caretAt(&m.finder().?, m.at[0]), false);
            },
            .older => f.go(.older),
            .newer => f.go(.newer),
            .close => m.closeFind(),
        }
    }

    /// Goes on with the search in the tab in front.
    fn findMore(m: *Main, loop: *surface.Loop, now: u64) void {
        const t = m.tab();
        const f = if (t.find) |*f| f else return;
        f.clear = m.look.clear();
        if (!f.busy) return;
        f.step(&t.t, find_ns);
        m.changed = true;
        if (f.busy) loop.wakeAt(now);
    }

    fn scroll(m: *Main, rows: isize) void {
        m.tab().t.scrollViewport(.{ .delta = rows });
        m.changed = true;
    }

    fn copy(m: *Main) void {
        const words = m.tab().selected() orelse return;
        defer m.gpa.free(words);
        m.clipboard.copy(.{ .text = words }, m.seat.lastSerial()) catch {};
    }

    fn paste(m: *Main) void {
        m.dropPaste();
        const to: Target = .{ .tab = m.tab().id, .find = m.finding() != null };
        switch (m.clipboard.paste(.text, most_pasted) catch return m.notPasted(error.Unread)) {
            .none => {},
            .now => |s| {
                defer m.gpa.free(s);
                m.pasteOr(to, s);
            },
            .reading => |r| m.pasting = .{ .reading = r, .to = to },
        }
    }

    /// Pastes, after a question if the words would run by themselves.
    fn pasteOr(m: *Main, to: Target, words: []const u8) void {
        const t = m.tab();
        // Another tab in front would have ended it.
        if (t.id != to.tab) return;
        if (to.find) {
            if (m.finding()) |f| m.seek(f, .{ .pasted = words });
            return;
        }
        if (!m.config.ask_paste or !t.wouldRun(words)) return m.pasteNow(t, words);
        const kept = m.gpa.dupe(u8, words) catch return m.notPasted(error.OutOfMemory);
        const about = preview(&m.quote_buf, kept);
        const said = if (about.lines == 1) "It would run at once." else std.fmt.bufPrint(&m.detail_buf, "This is the first of {d} lines. They would run at once.", .{about.lines}) catch unreachable;
        m.raise(.{ .paste = .{ .to = t.id, .words = kept } }, .{ .title = "Paste this?", .detail = said, .quote = about.line, .yes = "Paste" });
    }

    fn pasteNow(m: *Main, t: *Tab, words: []const u8) void {
        t.paste(words) catch |err| return m.notPasted(err);
        m.changed = true;
    }

    fn notPasted(m: *Main, why: error{ Full, OutOfMemory, TooBig, Unread }) void {
        m.notify("{s}", .{switch (why) {
            error.Full => "Not pasted: the program is still taking in the last paste",
            error.OutOfMemory => "Not pasted: there isn't enough memory",
            error.TooBig => "Not pasted: it is larger than 16 MB",
            error.Unread => "Not pasted: the other app didn't send it",
        }});
    }

    fn dropPaste(m: *Main) void {
        const p = if (m.pasting) |*p| p else return;
        p.reading.deinit();
        // Without a word that app would wait for ever.
        if (p.dropped != null) m.clipboard.finishIncoming(false) catch {};
        m.pasting = null;
    }

    fn readPaste(m: *Main, loop: *surface.Loop, now: u64) !void {
        if (m.paste_slot) |i| loop.remove(i);
        m.paste_slot = null;
        const p = if (m.pasting) |*p| p else return;
        const whole = p.reading.step(now) catch |err| {
            m.dropPaste();
            return m.notPasted(switch (err) {
                error.TooBig, error.OutOfMemory => |same| same,
                else => error.Unread,
            });
        };
        if (!whole) {
            m.paste_slot = m.wait(loop, p.reading.fd, now);
            return loop.wakeAt(p.reading.until);
        }
        // From here on it is no longer on its way, so that a question about it doesn't end it.
        var done = p.*;
        m.pasting = null;
        defer done.reading.deinit();
        if (done.dropped != null) try m.clipboard.finishIncoming(true);
        if (done.dropped != .uris) return m.pasteOr(done.to, done.reading.got.items);
        var words: std.Io.Writer.Allocating = .init(m.gpa);
        defer words.deinit();
        const system = std.posix.uname();
        drop.write(&words.writer, done.reading.got.items, std.mem.sliceTo(&system.nodename, 0)) catch return m.notPasted(error.OutOfMemory);
        m.pasteOr(done.to, words.written());
    }

    /// Has the loop wait for `fd` too. With every tab open there may be no place left for it: then it looks
    /// again soon.
    fn wait(_: *Main, loop: *surface.Loop, fd: sys.fd_t, now: u64) ?usize {
        return loop.add(fd, POLL.IN) catch {
            loop.wakeAt(now + 10 * std.time.ns_per_ms);
            return null;
        };
    }

    /// What another app drags over the window. Files are written as their paths, as if they were typed.
    fn visited(m: *Main) !void {
        const kind: ?input.clipboard.Kind = if (m.ask != null) null else for ([_]input.clipboard.Kind{ .uris, .text }) |k| {
            if (m.clipboard.incomingHas(k)) break k;
        } else null;
        switch (m.clipboard.takeIncoming() orelse return) {
            .over => try m.clipboard.acceptIncoming(if (kind) |k| .{ .kind = k } else null),
            .dropped => {
                m.dropPaste();
                const reading = if (kind) |k| m.clipboard.readIncoming(k, most_pasted) catch null else null;
                if (reading) |r| {
                    m.pasting = .{ .reading = r, .to = .{ .tab = m.tab().id, .find = false }, .dropped = kind };
                } else m.clipboard.finishIncoming(false) catch {};
            },
            .action, .out => {},
        }
    }

    // ── Mouse ──

    fn spot(m: *const Main) Tab.Spot {
        const p = m.look.inside(m.at[0], m.at[1]);
        return .{
            .x = @intFromFloat(std.math.clamp(@floor(p[0] / m.look.w), 0, @as(f32, @floatFromInt(m.grid.cols - 1)))),
            .y = @intFromFloat(std.math.clamp(@floor(p[1] / m.look.h), 0, @as(f32, @floatFromInt(m.grid.rows - 1)))),
        };
    }

    fn pointer(m: *Main, p: *const input.Frame) !void {
        const own = m.window.surface.id;
        if (p.left != 0) m.edge = 0;
        if (p.target() != own and p.surface != own) return;
        m.at = .{ p.x, p.y };
        if (p.surface == own) m.edge = m.chrome.edgeAt(&m.window, p.x, p.y);
        if (m.edge != 0 and p.pressed(button.left)) return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
        const over: Hit = if (p.surface != own) .none else m.look.hit(p.x, p.y, m.above());
        if (!std.meta.eql(over, m.over)) {
            m.over = over;
            m.changed = true;
            if (over == .theme and m.themes != null) m.themes = over.theme;
        }
        const t = m.tab();
        const tells = m.ask == null and t.t.flags.mouse_event != .none and !m.seat.keyboard.mods.shift;
        const shape: input.Shape = input.Shape.forEdge(m.edge) orelse if (over == .cell and !tells or over == .finder and over.finder == .field) .text else .default;
        if (p.surface == own or p.entered) _ = try m.seat.setCursor(shape);

        for (p.buttons()) |b| if (b.pressed) try m.press(b.code, p.time, tells) else m.release(b.code);
        if (p.moved) {
            if (m.selecting or m.from != null) {
                const here = m.spot();
                // From where it went down, once it has left that letter; then from where the selection starts.
                if (m.selecting) t.selectTo(null, here) else if (!std.meta.eql(m.from.?, here)) {
                    t.selectTo(m.from.?, here);
                    m.selecting = true;
                }
                m.changed = true;
            } else if (m.told != null or (tells and over == .cell)) m.tell(.motion, m.told);
        }
        if (p.cancelled) {
            m.from = null;
            m.selecting = false;
        }
        if (over == .cell) m.turn(&p.scroll, tells);
    }

    /// The mouse holds a selection past the edge: more of what was printed comes into view, and into it.
    fn pull(m: *Main, loop: *surface.Loop, now: u64) void {
        if (!m.selecting) return;
        const y = m.look.inside(0, m.at[1])[1];
        const rows: isize = if (y < 0) -1 else if (y >= m.look.h * @as(f32, @floatFromInt(m.grid.rows))) 1 else return;
        if (now >= m.pull_at) {
            m.scroll(rows);
            m.tab().selectTo(null, m.spot());
            m.pull_at = now + pull_ns;
        }
        loop.wakeAt(m.pull_at);
    }

    fn press(m: *Main, code: u32, time: u32, tells: bool) !void {
        if (m.ask != null) {
            if (code == button.left) switch (m.over) {
                .yes => m.agree(),
                .no => m.unask(),
                else => {},
            };
            return;
        }
        if (m.menu != null) {
            const over = m.over;
            m.menu = null;
            m.changed = true;
            if (code == button.left) switch (over) {
                .copy => m.copy(),
                .paste => m.paste(),
                .find => m.openFind(),
                else => {},
            };
            m.over = m.look.hit(m.at[0], m.at[1], m.above());
            // Outside of it the click only puts it away, but a right click asks again where it is.
            if (code != button.right or over != .none) return;
        }
        if (m.themes != null) {
            const over = m.over;
            if (over == .theme and code == button.left) return m.pickTheme(over.theme);
            if (over == .menu) return;
            m.closeThemes();
            if (code != button.right or over != .none) return;
        }
        const again = code == button.left and time -% m.clicked < twice_ms;
        switch (m.over) {
            .button => |b| if (code == button.left) switch (b) {
                .minimize => try m.window.minimize(),
                .maximize => try m.window.setMaximized(!m.window.states.maximized),
                .close => m.askCloseAll(),
            },
            .notice => {
                m.notice_len = 0;
                m.over = .none;
                m.changed = true;
            },
            .tab => |i| if (code == button.left) m.show(i) else if (code == button.middle) m.askClose(i),
            .tab_close => |i| if (code == button.left) m.askClose(i),
            .plus => if (code == button.left) try m.open(),
            .themes => if (code == button.left) m.openThemes(),
            .finder => |part| if (code == button.left) {
                m.clicked = time;
                m.findPress(part, again);
            },
            .bar => if (code == button.left) {
                m.clicked = time;
                if (again) try m.window.setMaximized(!m.window.states.maximized) else try m.window.move(m.seat.id, m.seat.lastSerial());
            },
            .cell => {
                // The box stays, but what is typed is the program's again.
                if (m.finding()) |f| {
                    f.typing = false;
                    m.changed = true;
                }
                if (tells) {
                    m.told = switch (code) {
                        button.left => .left,
                        button.right => .right,
                        button.middle => .middle,
                        else => return,
                    };
                    return m.tell(.press, m.told);
                }
                if (code == button.right) {
                    m.menu = m.at;
                    m.over = m.look.hit(m.at[0], m.at[1], m.above());
                    m.changed = true;
                }
                if (code != button.left) return;
                m.clicks = if (again and m.clicks < 3) m.clicks + 1 else 1;
                m.clicked = time;
                const here = m.spot();
                _ = m.tab().selectNone();
                m.changed = true;
                if (m.clicks == 1) m.from = here else m.tab().selectAt(here, m.clicks == 3);
            },
            else => {},
        }
    }

    fn release(m: *Main, code: u32) void {
        if (m.told) |b| {
            m.told = null;
            m.tell(.release, b);
        }
        if (code == button.left) {
            m.from = null;
            m.selecting = false;
        }
    }

    /// Tells the program of the mouse, if it asked for that.
    fn tell(m: *Main, action: vt.input.MouseAction, which: ?vt.input.MouseButton) void {
        const t = m.tab();
        const p = m.look.inside(m.at[0], m.at[1]);
        var o: vt.input.MouseEncodeOptions = .fromTerminal(&t.t, .{
            .screen = .{ .width = @as(u32, m.grid.w) * m.grid.cols, .height = @as(u32, m.grid.h) * m.grid.rows },
            .cell = .{ .width = m.grid.w, .height = m.grid.h },
            .padding = .{},
        });
        o.any_button_pressed = m.told != null;
        o.last_cell = &m.last_cell;
        var buf: [64]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        vt.input.encodeMouse(&w, .{ .action = action, .button = which, .mods = modsOf(m.seat.keyboard.mods), .pos = .{ .x = p[0], .y = p[1] } }, o) catch return;
        if (w.end > 0) t.send(w.buffered());
    }

    fn turn(m: *Main, s: *const input.pointer.Scroll, tells: bool) void {
        // Whole rows; what is left of one waits for the next.
        const rows: i32 = if (s.steps120[1] != 0) blk: {
            m.wheel += s.steps120[1] * rows_a_notch;
            defer m.wheel = @rem(m.wheel, 120);
            break :blk @divTrunc(m.wheel, 120);
        } else blk: {
            m.fine += s.dy / m.look.h;
            defer m.fine -= @trunc(m.fine);
            break :blk @intFromFloat(@trunc(std.math.clamp(m.fine, -1000, 1000)));
        };
        if (rows == 0) return;
        const t = m.tab();
        if (tells) {
            const n = @max(@divTrunc(@abs(rows), rows_a_notch), 1);
            for (0..n) |_| m.tell(.press, if (rows < 0) .four else .five);
        } else if (t.t.screens.active_key == .alternate) {
            // A program over the whole window (less, a manual page) has nothing to scroll back to: it gets arrows.
            if (!t.t.modes.get(.mouse_alternate_scroll)) return;
            const app = t.t.modes.get(.cursor_keys);
            for (0..@abs(rows)) |_| t.send(if (rows < 0) (if (app) "\x1bOA" else "\x1b[A") else if (app) "\x1bOB" else "\x1b[B");
        } else m.scroll(rows);
    }

    // ── The loop ──

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const now = sys.monoNs();
        if (loop.ready(m.clipboard_slot) != 0) m.clipboard.step(now);
        while (m.seat.repeat(now)) |event| {
            try m.take(event);
            m.commit();
        }
        if (m.file_slot) |i| if (loop.ready(i) != 0) {
            m.file.heard();
            m.dress(m.file.read(m.gpa, m.desk.now));
        };
        if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) m.dress(m.file.read(m.gpa, m.desk.now));
        m.pull(loop, now);
        try m.readPaste(loop, now);
        try m.listen(loop, now);
        if (m.closing) return loop.stop();
        m.findMore(loop, now);
        if (m.letters.step(now)) m.changed = true;
        try m.frame(loop, now);
        if (m.font_slot) |i| loop.remove(i);
        m.font_slot = null;
        if (m.letters.search) |*s| {
            m.font_slot = m.wait(loop, s.fd, now);
            loop.wakeAt(s.until);
        }
        loop.wakeAt(m.window.surface.deadline());
        loop.wakeAt(m.seat.deadline());
    }

    /// Takes what the programs printed, and has the loop wait for more.
    fn listen(m: *Main, loop: *surface.Loop, now: u64) !void {
        // Each tab that has something gets as much of the time: many busy ones take no longer than one.
        var busy: u64 = 0;
        for (m.tabs.items) |t| busy += @intFromBool(m.speaks(loop, t));
        const each = listen_ns / @max(busy, 1);
        var i: usize = 0;
        while (i < m.tabs.items.len) {
            const t = m.tabs.items[i];
            const ready = if (t.slot) |s| loop.ready(s) else 0;
            if (ready & POLL.OUT != 0) t.flush();
            var here = !t.closing;
            if (here and m.speaks(loop, t)) {
                here = t.take(&m.helper, each);
                if (m.seen(t.id)) m.changed = true;
                m.tidy_at = now + tidy_ns;
            }
            loop.wakeAt(t.named(now));
            // Of the others only what their tab says is seen.
            if (t.renamed) m.changed = true;
            t.renamed = false;
            if (!here) {
                m.close(loop, i);
                continue;
            }
            const writing = t.out.len() > 0;
            if (t.slot == null or t.writing != writing) {
                if (t.slot) |s| loop.remove(s);
                t.slot = try loop.add(t.fd, if (writing) POLL.IN | POLL.OUT else POLL.IN);
                t.writing = writing;
            }
            i += 1;
        }
        // What the helper read meanwhile doesn't wake the loop.
        if (m.helper.tab != 0) loop.wakeAt(now);
        m.tidy(loop, now);
        m.reap(loop, now);
    }

    /// Whether there is something to take from a tab's program.
    fn speaks(m: *const Main, loop: *const surface.Loop, t: *const Tab) bool {
        const ready = if (t.slot) |s| loop.ready(s) else 0;
        return ready & ~@as(i16, POLL.OUT) != 0 or m.helper.tab == t.id;
    }

    /// Whether a tab's letters are in the picture, or about to be.
    fn seen(m: *const Main, id: u64) bool {
        return id == m.tabs.items[m.front].id or id == m.before;
    }

    /// Lets go of the programs that are gone.
    fn reap(m: *Main, loop: *surface.Loop, now: u64) void {
        var i: usize = 0;
        while (i < m.gone.items.len) {
            // One that can't be waited for is gone too.
            const still = if (spawn.tryWait(m.gone.items[i])) |exit| exit == null else |_| false;
            if (still) i += 1 else _ = m.gone.swapRemove(i);
        }
        if (m.gone.items.len == 0 or m.gone_wait > gone_ns[1]) return;
        if (now >= m.gone_at) {
            m.gone_wait *= 2;
            m.gone_at = now + m.gone_wait;
        }
        loop.wakeAt(m.gone_at);
    }

    /// Once it is quiet: a little at a time, so that a key never waits for it.
    fn tidy(m: *Main, loop: *surface.Loop, now: u64) void {
        const at = m.tidy_at orelse return;
        const loose = for (m.tabs.items) |t| {
            if (t.loose()) break t;
        } else null;
        const nothing = loose == null and m.helper.shared == null;
        // A few letters leave nothing to tidy up, and then nothing wakes for it either.
        if (nothing and !m.freed) {
            m.tidy_at = null;
            return;
        }
        if (now < at) return loop.wakeAt(at);
        if (nothing) {
            m.tidy_at = null;
            m.freed = false;
            // What was given back lies in pieces between the rest, and is only then the system's again.
            if (comptime builtin.abi.isGnu()) _ = malloc_trim(0);
            return;
        }
        m.helper.stop();
        if (loose) |t| _ = t.press();
        m.freed = true;
        loop.wakeAt(now);
    }

    /// Keeps the window as it is, to go over from it into what comes.
    fn startFade(m: *Main, now: u64) !void {
        m.endFade();
        const size = try m.window.surface.bufferSize();
        const pixels = m.gpa.alloc(u32, @as(usize, size[0]) * size[1]) catch return;
        var canvas: draw.Canvas = .init(pixels, size[0], size[1], .argb8888, m.window.surface.wanted());
        draw.replay(&canvas, &m.list, &.{.whole(size[0], size[1])}, .{ .background = m.background(m.chrome.glassy(&m.window)), .text = m.renderer.textRenderer() });
        m.fade = .{ .pixels = pixels, .size = size, .began = now };
    }

    fn endFade(m: *Main) void {
        if (m.fade) |*f| m.gpa.free(f.pixels);
        m.fade = null;
    }

    /// Mixes the letters of the tab before into the picture: less of them each time.
    fn mixFade(m: *Main, fr: *const surface.Frame, now: u64) void {
        const f = m.fade orelse return;
        if (f.size[0] != fr.width or f.size[1] != fr.height) return;
        const t = 1 - @as(f32, @floatFromInt(now -| f.began)) / fade_ns;
        const old: u32 = @intFromFloat(256 * std.math.clamp(t * t, 0, 1));
        const from = @as(usize, @intFromFloat(fr.scale.snap(look_mod.bar))) * fr.width;
        if (from < fr.pixels.len) mix(fr.pixels[from..], f.pixels[from..], old);
    }

    fn frame(m: *Main, loop: *surface.Loop, now: u64) !void {
        _ = m.window.surface.check(now);
        const s = &m.window.surface;
        const scale = s.wanted();
        const size = m.window.size();
        const round = surface.Chrome.rounded(&m.window);
        if (m.rounded != round) {
            m.rounded = round;
            s.damageAll();
        }
        if (m.active != m.window.states.activated) {
            m.active = m.window.states.activated;
            m.changed = true;
        }
        if (try m.chrome.blur(&m.window)) s.damageAll();
        if (m.frost != 0 and m.behind != m.config.behind) {
            m.behind = m.config.behind;
            try frost.ryo_frost_v1.set_source(&m.display.conn, m.frost, @backingInt(m.behind));
            s.damageAll();
        }
        const glass = m.chrome.glassy(&m.window);
        const pane: ?Pane = if (!m.config.blur and m.config.behind == .wallpaper and m.background(glass).a < 1) .{ .size = size, .round = round } else null;
        if (m.frost != 0 and !std.meta.eql(m.pane, pane)) {
            m.pane = pane;
            try m.putPane();
            s.damageAll();
        }
        try m.chrome.markOpaque(&m.window, m.background(glass).a == 1);
        if (m.glass != glass) {
            m.glass = glass;
            s.damageAll();
        }
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        const ready = s.configured and size[0] > 0 and size[1] > 0 and !m.window.states.suspended and !s.waiting();
        if (ready and fresh) {
            m.damage.invalidate();
            s.damageAll();
            m.built = .{ size[0], size[1], scale.per120 };
            m.regrid = true;
            m.changed = true;
        }
        if (m.regrid) {
            const next = m.told_size + resize_ns;
            if (m.window.states.resizing and now < next) loop.wakeAt(next) else {
                m.regrid = false;
                m.told_size = now;
                const grid = m.look.grid(size);
                if (!std.meta.eql(grid, m.grid)) {
                    m.grid = grid;
                    for (m.tabs.items) |t| t.resize(grid);
                    m.changed = true;
                }
            }
        }
        const t = m.tab();
        if (!t.settled) {
            if (t.settle(now)) |at| {
                loop.wakeAt(at);
                // The window comes with its prompt in it. A new tab is there at once, and has the letters of
                // the one before until its own are whole.
                if (!m.shown) return;
            } else m.changed = true;
        }
        if (t.settled and m.before != t.id) {
            if (m.shown and ready) try m.startFade(now);
            m.before = t.id;
        }
        if (m.fade) |*f| {
            // To the end, and then once more without it.
            if (now >= f.began + fade_ns) m.endFade();
            s.damageAll();
            m.changed = true;
        }
        if (m.look.began != null or t.drawing != null) m.changed = true;
        // Printing goes before looking then: pictures take a quarter of the time at most.
        const later = m.helper.tab != 0 and m.seen(m.helper.tab) and now < m.paint_at;
        if (later) loop.wakeAt(m.paint_at);
        const began = sys.monoNs();
        if (ready and m.changed and !later) {
            const shown: ?*Tab = for (m.tabs.items) |one| {
                if (one.id == m.before) break one;
            } else null;
            if (shown) |one| if (one.unfinished(now)) |at| loop.wakeAt(at) else try one.picture();
            try m.look.paint(&m.list, size, &.{ .tabs = m.tabs.items, .front = m.front, .shown = shown, .over = m.over, .above = m.above(), .active = m.active, .maximized = m.window.states.maximized, .now = now });
            // For letters no font here has. The window goes on, and shows them once there is one.
            const found = m.letters.step(now);
            if (found) loop.wakeAt(now);
            if (m.letters.waits(now)) |at| return loop.wakeAt(at);
            s.animate(m.look.began != null or m.fade != null);
            try m.entitle();
            const device = try s.bufferSize();
            const change = try m.damage.changes(&m.list, scale, device[0], device[1]);
            s.damageChange(&change, m.chrome.edges(&m.window));
            m.changed = found;
        }
        if (m.window.wantsFrame()) if (try m.window.begin()) |fr| {
            var canvas = fr.canvas();
            const redraw = fr.redraw.items();
            draw.replay(&canvas, &m.list, redraw, .{ .background = m.background(glass), .text = m.renderer.textRenderer() });
            m.mixFade(&fr, now);
            m.chrome.finish(&m.window, fr.pixels, fr.width, fr.height, fr.scale, redraw);
            try m.window.present(&fr);
            const end = sys.monoNs();
            m.paint_at = end + 3 * (end - began);
            if (!m.shown) {
                m.shown = true;
                if (m.trace) |from| std.debug.print("ghost-kitty: shown after {d:.1} ms, its program started at {d:.1}\n", .{ ms(sys.monoNs() - from), ms(t.born - from) });
            }
        };
    }

    /// Without blur nothing is asked for, and every window behind this one is seen. For the wallpaper alone the window
    /// asks for glass of its own, which softens nothing.
    fn putPane(m: *Main) !void {
        const conn = &m.display.conn;
        const F = frost.ryo_frost_v1;
        const pane = m.pane orelse return F.set_shape(conn, m.frost, 0, 0, 0, 0, .fromInt(0), .fromInt(2));
        try F.set_shape(conn, m.frost, 0, 0, @intCast(pane.size[0]), @intCast(pane.size[1]), .fromFloat(if (pane.round) m.chrome.radius else 0), .fromFloat(m.chrome.exponent));
        try F.set_glass(conn, m.frost, .fromInt(0), .fromInt(1), .fromInt(1), desktop_only);
    }

    /// What lies behind everything. Without blur it is solid, unless the settings say how solid.
    fn background(m: *const Main, glass: bool) draw.Color {
        const c: draw.Color = .hex(m.config.scheme.background);
        return c.withAlpha(m.config.opacity orelse if (glass) look_mod.solid else 1);
    }

    /// The window's title, for the panel.
    fn entitle(m: *Main) !void {
        const title = m.tab().title();
        const n = @min(title.len, m.title_buf.len);
        if (std.mem.eql(u8, title[0..n], m.title_buf[0..m.title_len])) return;
        @memcpy(m.title_buf[0..n], title[0..n]);
        m.title_len = n;
        // Only what is text, and never half a letter.
        var end = n;
        while (end > 0 and !std.unicode.utf8ValidateSlice(title[0..end])) end -= 1;
        try m.window.setTitle(title[0..end]);
    }
};

const Pane = struct { size: [2]u32, round: bool };
/// `desktop` of the sources in ryo-frost-v1.xml.
const desktop_only = 1;

/// The first line of `words` that isn't empty, as it would be pasted, and how many lines there are.
fn preview(buf: []u8, words: []const u8) struct { line: []const u8, lines: usize } {
    const all = std.mem.trimEnd(u8, words, "\r\n");
    var lines: usize = 1;
    // Programs end lines in three ways: "\n", "\r" and both.
    for (all, 0..) |c, i| lines += @intFromBool(c == '\n' or c == '\r' and all[i + 1] != '\n');
    const start = std.mem.trimStart(u8, all, " \t\r\n");
    const line = start[0 .. std.mem.findAny(u8, start, "\r\n") orelse start.len];
    const n = @min(line.len, buf.len);
    // What isn't a letter becomes a space, as in the paste. Nothing after it may be hidden by it.
    for (buf[0..n], line[0..n]) |*to, c| to.* = if (std.ascii.isControl(c)) ' ' else c;
    return .{ .line = buf[0..n], .lines = lines };
}

/// `old` of 256 parts of `before`, and the rest of what is there.
fn mix(pixels: []u32, before: []const u32, old: u32) void {
    const odd = 0x00ff00ff;
    for (pixels, before) |*p, b| {
        const even = ((p.* >> 8 & odd) * (256 - old) + (b >> 8 & odd) * old) & ~@as(u32, odd);
        p.* = even | (((p.* & odd) * (256 - old) + (b & odd) * old) >> 8 & odd);
    }
}

fn weightOf(c: *const config.Config) ?u16 {
    return if (c.font_style) |s| @backingInt(s) else null;
}

/// The faint line around the window, which must be seen on either ground.
fn outline(c: *const config.Config) draw.Color {
    return if (c.scheme.light()) draw.Color.black.withAlpha(0.14) else draw.Color.white.withAlpha(0.09);
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

fn modsOf(m: input.Mods) vt.input.KeyMods {
    return .{ .shift = m.shift, .ctrl = m.ctrl, .alt = m.alt, .super = m.super, .caps_lock = m.caps_lock, .num_lock = m.num_lock };
}

/// zui's name of a key as Ghostty has it: the same, but for these.
fn keyOf(k: input.Key) vt.input.Key {
    return switch (k) {
        .left_bracket => .bracket_left,
        .right_bracket => .bracket_right,
        .left_ctrl => .control_left,
        .right_ctrl => .control_right,
        .left_shift => .shift_left,
        .right_shift => .shift_right,
        .left_alt => .alt_left,
        .right_alt => .alt_right,
        .left_super => .meta_left,
        .right_super => .meta_right,
        .apostrophe => .quote,
        .grave => .backquote,
        .dot => .period,
        .menu => .context_menu,
        .print => .print_screen,
        .up => .arrow_up,
        .down => .arrow_down,
        .left => .arrow_left,
        .right => .arrow_right,
        .kp_multiply => .numpad_multiply,
        .kp_minus => .numpad_subtract,
        .kp_plus => .numpad_add,
        .kp_dot => .numpad_decimal,
        .kp_enter => .numpad_enter,
        .kp_divide => .numpad_divide,
        _ => .unidentified,
        inline else => |same| comptime blk: {
            const name = @tagName(same);
            if (name.len == 1) break :blk @field(vt.input.Key, "key_" ++ name);
            if (std.mem.startsWith(u8, name, "kp_")) break :blk @field(vt.input.Key, "numpad_" ++ name[3..]);
            break :blk @field(vt.input.Key, name);
        },
    };
}

const version = @import("build_options").version ++ "";
const usage = "Usage: ghost-kitty [-e PROGRAM ARG...]\nA terminal. This is version " ++ version ++ ".\n";

pub fn main(init: std.process.Init) !void {
    const began = sys.monoNs();
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.minimal.environ);
    var file: config.File = .init(env);
    defer file.deinit();
    // Without a theme in the settings the colours follow the desktop.
    var desk: zui.dbus.look.Follow = .init(gpa, env);
    defer desk.deinit();
    file.renew(gpa);
    var wanted = file.read(gpa, desk.now);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var argv: [:null]?[*:0]const u8 = undefined;
    if (args.len > 2 and std.mem.eql(u8, args[1], "-e")) {
        argv = try init.arena.allocator().allocSentinel(?[*:0]const u8, args.len - 2, null);
        for (argv, args[2..]) |*a, w| a.* = w.ptr;
    } else if (args.len == 1) {
        argv = try init.arena.allocator().allocSentinel(?[*:0]const u8, 1, null);
        const shell = env.get("SHELL") orelse "";
        argv[0] = if (shell.len == 0) "/bin/sh" else (try init.arena.allocator().dupeSentinel(u8, shell, 0)).ptr;
    } else if (args.len == 2 and std.mem.eql(u8, args[1], "--version")) {
        return sys.writeAll(1, "ghost-kitty " ++ version ++ "\n");
    } else return sys.writeAll(2, usage);

    // For the programs in it; what another terminal said of itself isn't true here.
    _ = setenv("TERM", "xterm-256color", 1);
    _ = setenv("COLORTERM", "truecolor", 1);
    _ = setenv("TERM_PROGRAM", "ghost-kitty", 1);
    _ = setenv("TERM_PROGRAM_VERSION", version, 1);
    for ([_][*:0]const u8{ "GHOSTTY_RESOURCES_DIR", "KITTY_WINDOW_ID", "KONSOLE_VERSION" }) |old| _ = unsetenv(old);
    // The shell before everything else: it takes longest, and gets ready while the fonts are found and the
    // window is made. It hears of its true size long before it asks.
    const start: tab_mod.Start = .{ .argv = argv, .shell = args.len == 1, .scrollback = wanted.scrollback, .cursor = wanted.cursor };
    const first: *Tab = try .open(gpa, init.io, 1, start, null, .{ .cols = 98, .rows = 25, .w = 9, .h = 20 }, &wanted.scheme);

    var letters: fonts_mod.Letters = try .load(env, wanted.font(), weightOf(&wanted));
    defer letters.close();
    // RyOS has answered by now.
    desk.settle(zui.dbus.look.limit_ns);
    if (desk.ours) {
        wanted = file.read(gpa, desk.now);
        first.dress(&wanted.scheme);
    }
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus, .compose = .of(env) });
    defer seat.deinit();

    var m: Main = .{
        .trace = if (env.get("GHOST_KITTY_TRACE") != null) began else null,
        .gpa = gpa,
        .io = init.io,
        .env = env,
        .start = start,
        .config = wanted,
        .file = &file,
        .desk = &desk,
        .letters = &letters,
        .chrome = .{ .glass = wanted.blur, .outline = outline(&wanted) },
        .display = &display,
        .seat = &seat,
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .renderer = .{ .fonts = &letters.fonts, .cache = &cache },
        .list = .init(gpa),
        .damage = .init(gpa),
        .look = .init(&letters, wanted.scheme, wanted.font_size),
    };
    defer {
        m.helper.leave(m.helper.tab);
        m.helper.stop();
        m.endFade();
        while (m.tabs.pop()) |t| t.close();
        m.tabs.deinit(gpa);
        m.gone.deinit(gpa);
        m.dropPaste();
        m.unask();
        m.sought.deinit(gpa);
        m.clipboard.deinit();
        m.damage.deinit();
        m.list.deinit();
    }
    const size: [2]u32 = .{ 900, 560 };
    m.grid = m.look.grid(size);
    first.resize(m.grid);
    try m.tabs.append(gpa, first);
    m.next_id = 2;
    if (wanted.trouble()) |what| m.notify("{s}", .{what}) else m.checkFont();
    try m.window.init(&display, .{ .title = "ghost-kitty", .app_id = "ghost-kitty", .size = size, .min_size = .{ 320, 160 }, .decorations = .client, .surface = .{ .format = .argb8888 } });
    defer m.window.deinit();
    if (try display.bindRange(frost.ryo_frost_manager_v1, 3, 3)) |manager| m.frost = try frost.ryo_frost_manager_v1.get_frost(&display.conn, manager, m.window.surface.id);
    var loop: surface.Loop = .init(&display.conn);
    m.clipboard_slot = try loop.add(m.clipboard.fd, POLL.IN);
    if (file.fd >= 0) m.file_slot = try loop.add(file.fd, POLL.IN);
    if (desk.fd >= 0) m.desk_slot = try loop.add(desk.fd, POLL.IN);
    // After the window is on its way: whoever looks for the settings finds the file, without asking for it first.
    _ = file.make();
    try @import("shared").ended.by("ghost-kitty", env, loop.run(&m));
}

test {
    _ = config;
    _ = @import("theme.zig");
    _ = @import("helper.zig");
    _ = queue;
    _ = tab_mod;
    _ = drop;
    _ = @import("find.zig");
    _ = fonts_mod;
    _ = look_mod;
}

/// The tab that Alt and a number go to, as in browsers: 1 to 8, and 9 is the last one. Null: there is no such tab.
fn tabOf(k: *const input.KeyEvent, many: usize) ?usize {
    const keys = [_]input.Key{ .digit_1, .digit_2, .digit_3, .digit_4, .digit_5, .digit_6, .digit_7, .digit_8 };
    if (k.isKey(.digit_9)) return many - 1;
    for (keys, 0..) |one, i| if (k.isKey(one)) return if (i < many) i else null;
    return null;
}

test "Alt and a number go to that tab, 9 to the last one, and nowhere where there is none" {
    const press = struct {
        fn press(key: input.Key) input.KeyEvent {
            var k: input.KeyEvent = std.mem.zeroes(input.KeyEvent);
            k.key = key;
            return k;
        }
    }.press;
    try std.testing.expectEqual(0, tabOf(&press(.digit_1), 3));
    try std.testing.expectEqual(2, tabOf(&press(.digit_3), 3));
    try std.testing.expectEqual(null, tabOf(&press(.digit_4), 3));
    try std.testing.expectEqual(2, tabOf(&press(.digit_9), 3));
    try std.testing.expectEqual(null, tabOf(&press(.q), 3));
}

test mix {
    var some = [_]u32{ 0xff102030, 0x80402010, 0 };
    const before = [_]u32{ 0xffffffff, 0, 0xff00ff00 };
    mix(&some, &before, 0);
    try std.testing.expectEqualSlices(u32, &.{ 0xff102030, 0x80402010, 0 }, &some);
    mix(&some, &before, 128);
    try std.testing.expectEqualSlices(u32, &.{ 0xff878f97, 0x40201008, 0x7f007f00 }, &some);
    mix(&some, &before, 256);
    try std.testing.expectEqualSlices(u32, &before, &some);
}

test "the preview of a paste says how much there is, and hides nothing of the line it shows" {
    const t = std.testing;
    const Case = struct { []const u8, []const u8, usize };
    for ([_]Case{
        .{ "ls\n", "ls", 1 },
        .{ "\n\n  one\r\ntwo\rthree\n\n", "one", 5 },
        .{ "true \x1b[2K; rm x\n", "true  [2K; rm x", 1 },
        .{ "\r\n", "", 1 },
        .{ "", "", 1 },
        .{ &@as([90]u8, @splat('y')) ++ "\nb", &@as([64]u8, @splat('y')), 2 },
    }) |c| {
        var buf: [64]u8 = undefined;
        const about = preview(&buf, c[0]);
        try t.expectEqualStrings(c[1], about.line);
        try t.expectEqual(c[2], about.lines);
    }
}

test "every key has a name in the library" {
    try std.testing.expectEqual(vt.input.Key.key_c, keyOf(.c));
    try std.testing.expectEqual(vt.input.Key.numpad_7, keyOf(.kp_7));
    try std.testing.expectEqual(vt.input.Key.digit_1, keyOf(.digit_1));
    try std.testing.expectEqual(vt.input.Key.f12, keyOf(.f12));
}
