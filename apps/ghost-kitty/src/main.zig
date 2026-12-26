//! ghost-kitty, an experiment: a terminal with Ghostty's library behind it and zui in front. This file
//! is the window: its loop, the keys and the mouse. `tab.zig` is a program and what it printed,
//! `look.zig` draws.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const look_mod = @import("look.zig");
const tab_mod = @import("tab.zig");
const config = @import("config.zig");
const fonts_mod = @import("fonts.zig");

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
pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size, .log_level = .err };

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, over: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

const most_pasted = 1 << 24;
/// Two clicks within this are one double click.
const twice_ms = 400;
const rows_a_notch = 3;
/// While the window is pulled to another size, its programs hear of it no more often than this: each one
/// draws everything anew.
const resize_ns = 100 * std.time.ns_per_ms;
/// A selection pulled past the edge goes on by a row this often.
const pull_ns = 25 * std.time.ns_per_ms;

const Main = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: sys.Environ,
    start: tab_mod.Start,
    config: config.Config,
    file: *config.File,
    file_slot: ?usize = null,
    /// Larger or smaller than the settings say, for this window.
    zoom: f32 = 0,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    chrome: surface.Chrome = .{},
    clipboard: input.Clipboard,
    clipboard_slot: usize = 0,
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    /// The tab the paste is for.
    paste_to: u64 = 0,
    letters: *fonts_mod.Letters,
    renderer: text.Renderer,
    list: draw.List,
    damage: draw.Damage,
    look: Look,
    tabs: std.ArrayList(*Tab) = .empty,
    front: usize = 0,
    /// The tab seen last: it stays until the one in front has something to show.
    before: u64 = 0,
    next_id: u64 = 1,
    /// Programs of closed tabs, until they are gone.
    gone: std.ArrayList(spawn.pid_t) = .empty,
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
    // The mouse.
    edge: u32 = 0,
    at: [2]f32 = .{ 0, 0 },
    over: Hit = .none,
    /// Where the menu was asked for.
    menu: ?[2]f32 = null,
    ask: ?Ask = null,
    question: look_mod.Question = undefined,
    detail_buf: [160]u8 = undefined,
    notice_buf: [120]u8 = undefined,
    notice_len: usize = 0,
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

    fn tab(m: *Main) *Tab {
        return m.tabs.items[m.front];
    }

    /// What is asked before it is done.
    const Ask = union(enum) {
        close_tab: u64,
        close_window,
        /// The words, which are freed with it.
        paste: []const u8,
    };

    fn open(m: *Main) !void {
        try m.openWith(m.start);
    }

    fn openWith(m: *Main, start: tab_mod.Start) !void {
        if (m.tabs.items.len == Look.max_tabs) return m.notify("There is room for {d} tabs", .{Look.max_tabs});
        var buf: [4096]u8 = undefined;
        const folder = if (m.tabs.items.len > 0) m.tab().folder(&buf) else null;
        const new: *Tab = try .open(m.gpa, m.io, m.next_id, start, folder, m.grid, &m.config.scheme);
        errdefer new.close();
        const place = if (m.tabs.items.len > 0) m.front + 1 else 0;
        try m.tabs.insert(m.gpa, place, new);
        m.next_id += 1;
        m.show(place);
    }

    fn show(m: *Main, i: usize) void {
        m.front = i;
        if (m.tab().settled) m.before = m.tab().id;
        m.menu = null;
        m.from = null;
        m.selecting = false;
        m.changed = true;
    }

    fn close(m: *Main, loop: ?*surface.Loop, i: usize) void {
        const old = m.tabs.orderedRemove(i);
        if (old.slot) |s| if (loop) |l| l.remove(s);
        m.gone.append(m.gpa, old.pid) catch {};
        if (m.ask) |a| if (a == .close_tab and a.close_tab == old.id) m.unask();
        old.close();
        if (m.tabs.items.len == 0) {
            m.closing = true;
            return;
        }
        m.show(if (m.front > i or m.front == m.tabs.items.len) m.front - 1 else m.front);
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
        m.ask = ask;
        m.question = question;
        m.menu = null;
        m.from = null;
        m.selecting = false;
        m.over = m.look.hit(m.at[0], m.at[1], m.above());
        m.changed = true;
    }

    fn unask(m: *Main) void {
        const a = m.ask orelse return;
        if (a == .paste) m.gpa.free(a.paste);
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
            .paste => |words| m.pasteNow(words),
        }
        m.unask();
    }

    fn above(m: *Main) look_mod.Look.Above {
        return .{ .menu = m.menu, .question = if (m.ask != null) &m.question else null, .notice = if (m.notice_len > 0) m.notice_buf[0..m.notice_len] else null };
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
        if (new.trouble()) |what| m.notify("{s}", .{what});
        m.start.scrollback = new.scrollback;
        m.start.cursor = new.cursor;
        m.look.scheme = new.scheme;
        m.chrome.glass = new.blur;
        m.chrome.outline = outline(&new);
        for (m.tabs.items) |t| t.dress(&new.scheme);
        if (!std.mem.eql(u8, old.font(), new.font())) {
            if (fonts_mod.Letters.load(m.env, new.font())) |l| {
                // What was read of the old ones stays mapped: that takes no memory of its own.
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
            if (k.mods.shift and !k.mods.ctrl and !k.mods.alt) switch (k.key) {
                .insert => return m.paste(),
                .page_up => return m.scroll(-@as(isize, m.grid.rows) + 1),
                .page_down => return m.scroll(@as(isize, m.grid.rows) - 1),
                else => {},
            };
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
        m.paste_to = m.tab().id;
        switch (m.clipboard.paste(.text, most_pasted) catch .none) {
            .none => {},
            .now => |s| {
                defer m.gpa.free(s);
                m.pasteOr(s);
            },
            .reading => |r| m.pasted = r,
        }
    }

    /// Pastes, after a question if the words would run by themselves.
    fn pasteOr(m: *Main, words: []const u8) void {
        const t = for (m.tabs.items) |t| {
            if (t.id == m.paste_to) break t;
        } else return;
        if (!m.config.ask_paste or !t.wouldRun(words)) return m.pasteNow(words);
        const kept = m.gpa.dupe(u8, words) catch return;
        const lines = 1 + std.mem.countScalar(u8, std.mem.trimEnd(u8, kept, "\r\n"), '\n');
        const said = if (lines == 1) "It would run at once." else std.fmt.bufPrint(&m.detail_buf, "{d} lines, and they would run at once.", .{lines}) catch unreachable;
        const start = std.mem.trimStart(u8, kept, " \t\r\n");
        const line = start[0 .. std.mem.findAny(u8, start, "\r\n\x1b") orelse start.len];
        m.raise(.{ .paste = kept }, .{ .title = "Paste this?", .detail = said, .quote = line[0..@min(line.len, 400)], .yes = "Paste" });
    }

    fn pasteNow(m: *Main, words: []const u8) void {
        for (m.tabs.items) |t| if (t.id == m.paste_to) t.paste(words);
        m.changed = true;
    }

    fn dropPaste(m: *Main) void {
        if (m.pasted) |*r| r.deinit();
        m.pasted = null;
    }

    fn pasting(m: *Main, loop: *surface.Loop, now: u64) !void {
        if (m.paste_slot) |i| loop.remove(i);
        m.paste_slot = null;
        const r = if (m.pasted) |*r| r else return;
        if (r.step(now)) |whole| {
            if (!whole) {
                m.paste_slot = try loop.add(r.fd, POLL.IN);
                return loop.wakeAt(r.until);
            }
            m.pasteOr(r.got.items);
        } else |_| {}
        m.dropPaste();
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
        }
        const t = m.tab();
        const tells = m.ask == null and t.t.flags.mouse_event != .none and !m.seat.keyboard.mods.shift;
        const shape: input.Shape = input.Shape.forEdge(m.edge) orelse if (over == .cell and !tells) .text else .default;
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
                else => {},
            };
            m.over = m.look.hit(m.at[0], m.at[1], m.above());
            // Outside of it the click only puts it away, but a right click asks again where it is.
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
            .bar => if (code == button.left) {
                m.clicked = time;
                if (again) try m.window.setMaximized(!m.window.states.maximized) else try m.window.move(m.seat.id, m.seat.lastSerial());
            },
            .cell => {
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
            m.dress(m.file.read(m.gpa));
        };
        m.pull(loop, now);
        try m.pasting(loop, now);
        try m.listen(loop, now);
        if (m.closing) return loop.stop();
        try m.frame(loop, now);
        loop.wakeAt(m.window.surface.deadline());
        loop.wakeAt(m.seat.deadline());
    }

    /// Takes what the programs printed, and has the loop wait for more.
    fn listen(m: *Main, loop: *surface.Loop, now: u64) !void {
        var i: usize = 0;
        while (i < m.tabs.items.len) {
            const t = m.tabs.items[i];
            const ready = if (t.slot) |s| loop.ready(s) else 0;
            if (ready & POLL.OUT != 0) t.flush();
            var here = !t.closing;
            if (here and ready & ~@as(i16, POLL.OUT) != 0) {
                here = t.take();
                // Its title may have changed, wherever it is.
                m.changed = true;
            }
            if (t.look_at) |at| {
                if (now >= at) m.changed = true;
                loop.wakeAt(t.named(now));
            }
            if (!here) {
                m.close(loop, i);
                continue;
            }
            const writing = t.out.items.len > 0;
            if (t.slot == null or t.writing != writing) {
                if (t.slot) |s| loop.remove(s);
                t.slot = try loop.add(t.fd, if (writing) POLL.IN | POLL.OUT else POLL.IN);
                t.writing = writing;
            }
            i += 1;
        }
        i = 0;
        while (i < m.gone.items.len) {
            if ((spawn.tryWait(m.gone.items[i]) catch null) != null) _ = m.gone.swapRemove(i) else i += 1;
        }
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
        const glass = m.chrome.glassy(&m.window);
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
        if (t.settled) m.before = t.id;
        if (m.look.began != null or t.drawing != null) m.changed = true;
        if (ready and m.changed) {
            const shown: ?*Tab = for (m.tabs.items) |one| {
                if (one.id == m.before) break one;
            } else null;
            if (shown) |one| if (one.unfinished(now)) |at| loop.wakeAt(at) else try one.state.update(m.gpa, &one.t);
            try m.look.paint(&m.list, size, &.{ .tabs = m.tabs.items, .front = m.front, .shown = shown, .over = m.over, .above = m.above(), .active = m.active, .maximized = m.window.states.maximized, .now = now });
            s.animate(m.look.began != null);
            try m.entitle();
            const device = try s.bufferSize();
            const change = try m.damage.changes(&m.list, scale, device[0], device[1]);
            s.damageChange(&change, m.chrome.edges(&m.window));
            m.changed = false;
        }
        if (m.window.wantsFrame()) if (try m.window.begin()) |fr| {
            var canvas = fr.canvas();
            const redraw = fr.redraw.items();
            draw.replay(&canvas, &m.list, redraw, .{ .background = m.background(glass), .text = m.renderer.textRenderer() });
            m.chrome.finish(&m.window, fr.pixels, fr.width, fr.height, fr.scale, redraw);
            try m.window.present(&fr);
            if (!m.shown) {
                m.shown = true;
                if (m.trace) |from| std.debug.print("ghost-kitty: shown after {d:.1} ms, its program started at {d:.1}\n", .{ ms(sys.monoNs() - from), ms(t.born - from) });
            }
        };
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

const usage = "Usage: ghost-kitty [-e PROGRAM ARG...]\nA terminal. This is an experiment.\n";

pub fn main(init: std.process.Init) !void {
    const began = sys.monoNs();
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.minimal.environ);
    var file: config.File = .init(env);
    defer file.deinit();
    const wanted = file.read(gpa);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var argv: [:null]?[*:0]const u8 = undefined;
    if (args.len > 2 and std.mem.eql(u8, args[1], "-e")) {
        argv = try init.arena.allocator().allocSentinel(?[*:0]const u8, args.len - 2, null);
        for (argv, args[2..]) |*a, w| a.* = w.ptr;
    } else if (args.len == 1) {
        argv = try init.arena.allocator().allocSentinel(?[*:0]const u8, 1, null);
        const shell = env.get("SHELL") orelse "";
        argv[0] = if (shell.len == 0) "/bin/sh" else (try init.arena.allocator().dupeSentinel(u8, shell, 0)).ptr;
    } else return sys.writeAll(2, usage);

    // For the programs in it; what another terminal said of itself isn't true here.
    _ = setenv("TERM", "xterm-256color", 1);
    _ = setenv("COLORTERM", "truecolor", 1);
    _ = setenv("TERM_PROGRAM", "ghost-kitty", 1);
    for ([_][*:0]const u8{ "TERM_PROGRAM_VERSION", "GHOSTTY_RESOURCES_DIR", "KITTY_WINDOW_ID", "KONSOLE_VERSION" }) |old| _ = unsetenv(old);
    // The shell before everything else: it takes longest, and gets ready while the fonts are found and the
    // window is made. It hears of its true size long before it asks.
    const start: tab_mod.Start = .{ .argv = argv, .shell = args.len == 1, .scrollback = wanted.scrollback, .cursor = wanted.cursor };
    const first: *Tab = try .open(gpa, init.io, 1, start, null, .{ .cols = 98, .rows = 25, .w = 9, .h = 20 }, &wanted.scheme);

    var letters: fonts_mod.Letters = try .load(env, wanted.font());
    defer _ = letters.late.reap();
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
        while (m.tabs.pop()) |t| t.close();
        m.tabs.deinit(gpa);
        m.gone.deinit(gpa);
        m.dropPaste();
        m.unask();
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
    var loop: surface.Loop = .init(&display.conn);
    m.clipboard_slot = try loop.add(m.clipboard.fd, POLL.IN);
    if (file.fd >= 0) m.file_slot = try loop.add(file.fd, POLL.IN);
    try loop.run(&m);
}

test {
    _ = config;
    _ = @import("theme.zig");
}

test "every key has a name in the library" {
    try std.testing.expectEqual(vt.input.Key.key_c, keyOf(.c));
    try std.testing.expectEqual(vt.input.Key.numpad_7, keyOf(.kp_7));
    try std.testing.expectEqual(vt.input.Key.digit_1, keyOf(.digit_1));
    try std.testing.expectEqual(vt.input.Key.f12, keyOf(.f12));
}
