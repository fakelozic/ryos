//! Older apps, as an X11 server sees them. The server here is a pretend one: it reads our real requests,
//! answers them, and says what apps would make a real one say. Its other line, with the pictures, is that
//! of an app like in tests.zig. No clock, no desktop, no Xwayland.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const more = @import("more");
const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const x11 = @import("x11.zig");
const op = x11.op;
const ev = x11.ev;
const atom = x11.atom;
const two = x11.two;
const Manager = @import("x11_wm.zig").Manager;
const Host = @import("x11_host.zig").Host;
const Window = @import("window.zig").Window;
const Rect = @import("region.zig").Rect;
const share = @import("share.zig");
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Paper = t.Paper;
const Person = @import("input_tests.zig").Person;
const Hands = @import("input_tests.zig").Hands;
const go = @import("input_tests.zig").go;
const wt = @import("window_tests.zig");
const key = wt.key;
const fuzz_rounds = @import("build_options").fuzz_rounds;
const seed = @import("build_options").seed;

const root = 77;
const res = 140;
const fixes = 141;
const composite = 142;
const sync = 143;
const shape = 144;
/// The first events of the two that have some.
const fixes_event = 87;
const sync_event = 83;
const shape_event = 64;

/// The bar over a window that has none of its own, in units.
const bar = 34;

const Said = struct { code: u8, beside: u8, words: []const u32, bytes: []const u8 };
const Value = struct { kind: u32, format: u8, bytes: []const u8 };
const Where = struct { window: u32, name: u32 };

const Fake = struct {
    d: *Desk,
    m: *Manager,
    app: App,
    shell: u32,
    fd: sys.fd_t,
    /// What it heard, and all it was given. Freed at the end.
    arena: std.heap.ArenaAllocator,
    in: std.ArrayList(u8) = .empty,
    said: std.ArrayList(Said) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    props: std.AutoHashMapUnmanaged(Where, Value) = .empty,
    /// The number of the last request it read.
    number: u32 = 0,
    greeted: bool = false,
    serial: u64 = 0,
    shaped: bool = false,
    /// Extensions it doesn't have.
    poor: bool = false,

    fn init(f: *Fake, d: *Desk) !void {
        return f.initWith(d, false);
    }

    fn initWith(f: *Fake, d: *Desk, poor: bool) !void {
        const pair = try sys.socketPair();
        try sys.setNonblocking(pair[1], true);
        f.* = .{ .d = d, .m = undefined, .app = try .init(d), .shell = 0, .fd = pair[1], .arena = .init(testing.allocator), .poor = poor };
        f.m = try .create(&d.server, f.app.client, pair[0]);
        f.shell = try f.app.bind(more.xwayland_shell_v1, 1);
        try f.run();
        try testing.expect(f.m.ready);
        f.clear();
    }

    fn deinit(f: *Fake) void {
        f.app.deinit();
        if (f.d.server.x11) |m| m.destroy();
        sys.close(f.fd);
        f.arena.deinit();
    }

    fn clear(f: *Fake) void {
        f.said.clearRetainingCapacity();
    }

    /// Both work until neither has anything to say.
    fn run(f: *Fake) !void {
        for (0..100) |_| {
            _ = if (f.d.server.x11) |m| m.work();
            try f.app.sync(f.d);
            if (!try f.serve()) return;
        }
        return error.NeverQuiet;
    }

    fn serve(f: *Fake) !bool {
        const a = f.arena.allocator();
        while (true) {
            var buf: [65536]u8 = undefined;
            const n = sys.read(f.fd, &buf) catch break;
            if (n == 0) break;
            try f.in.appendSlice(a, buf[0..n]);
        }
        var any = false;
        if (!f.greeted) {
            if (f.in.items.len < 12) return false;
            f.greeted = true;
            any = true;
            f.in.replaceRangeAssumeCapacity(0, 12, &.{});
            // One screen, no formats, no name.
            var hello: [8 + 32 + 40]u8 = @splat(0);
            hello[0] = 1;
            hello[2] = 11;
            put16(&hello, 6, (hello.len - 8) / 4);
            put(&hello, 12, 0x200000);
            put(&hello, 16, 0x1fffff);
            hello[28] = 1;
            put(&hello, 40, root);
            put16(&hello, 60, 1000);
            put16(&hello, 62, 600);
            try sys.writeAll(f.fd, &hello);
        }
        var at: usize = 0;
        while (f.in.items.len - at >= 4) {
            const b = f.in.items[at..];
            const len = @as(usize, std.mem.readInt(u16, b[2..4], .little)) * 4;
            try testing.expect(len >= 4);
            if (b.len < len) break;
            const words = try a.alloc(u32, len / 4 - 1);
            for (words, 1..) |*w, i| w.* = std.mem.readInt(u32, b[i * 4 ..][0..4], .little);
            const s: Said = .{ .code = b[0], .beside = b[1], .words = words, .bytes = try a.dupe(u8, b[4..len]) };
            try f.said.append(a, s);
            f.number += 1;
            at += len;
            any = true;
            try f.answer(s);
        }
        f.in.replaceRangeAssumeCapacity(0, at, &.{});
        return any;
    }

    fn answer(f: *Fake, s: Said) !void {
        const a = f.arena.allocator();
        var r: [32]u8 = @splat(0);
        switch (s.code) {
            op.intern_atom => {
                put(&r, 8, try f.atomOf(s.bytes[4..][0..@as(u16, @truncate(s.words[0]))]));
                try f.reply(&r, "");
            },
            op.get_atom_name => {
                const name = if (s.words[0] >= 100 and s.words[0] - 100 < f.names.items.len) f.names.items[s.words[0] - 100] else return f.refuse(5);
                put16(&r, 8, @intCast(name.len));
                try f.reply(&r, name);
            },
            op.query_extension => {
                const name = s.bytes[4..][0..@as(u16, @truncate(s.words[0]))];
                for ([_][]const u8{ "X-Resource", "XFIXES", "Composite", "SYNC", "SHAPE" }, [_]u8{ res, fixes, composite, sync, shape }, [_]u8{ 0, fixes_event, 0, sync_event, shape_event }) |known, code, first| if (std.mem.eql(u8, name, known) and !f.poor) {
                    r[8] = 1;
                    r[9] = code;
                    r[10] = first;
                };
                try f.reply(&r, "");
            },
            op.get_property => {
                const where: Where = .{ .window = s.words[0], .name = s.words[1] };
                const v = f.props.get(where) orelse return f.reply(&r, "");
                const from = @min(v.bytes.len, s.words[3] * 4);
                const part = v.bytes[from..][0..@min(v.bytes.len - from, s.words[4] * 4)];
                r[1] = v.format;
                put(&r, 8, v.kind);
                put(&r, 12, @intCast(v.bytes.len - from - part.len));
                put(&r, 16, @intCast(part.len / (v.format / 8)));
                try f.reply(&r, part);
                if (s.beside != 0 and from + part.len == v.bytes.len) try f.drop(where);
            },
            op.change_property => {
                const each: usize = s.words[3] / 8;
                try f.props.put(a, .{ .window = s.words[0], .name = s.words[1] }, .{ .kind = s.words[2], .format = @intCast(s.words[3]), .bytes = s.bytes[20..][0 .. s.words[4] * each] });
                try f.event(.{ ev.property, s.words[0], s.words[1], 0, 0, 0, 0, 0 });
            },
            op.delete_property => try f.drop(.{ .window = s.words[0], .name = s.words[1] }),
            op.get_geometry => {
                put(&r, 16, two(30, 20));
                try f.reply(&r, "");
            },
            op.get_input_focus => try f.reply(&r, ""),
            res => if (s.beside == 0) try f.reply(&r, "") else if (s.beside == 4) {
                put(&r, 8, 1);
                var ids: [16]u8 = @splat(0);
                put(&ids, 0, s.words[1]);
                put(&ids, 4, 2);
                put(&ids, 8, 4);
                put(&ids, 12, 4242);
                try f.reply(&r, &ids);
            },
            fixes, composite, sync => if (s.beside == 0) try f.reply(&r, ""),
            shape => if (s.beside == 5) {
                r[8] = @intFromBool(f.shaped);
                try f.reply(&r, "");
            },
            else => {},
        }
    }

    fn reply(f: *Fake, r: *[32]u8, rest: []const u8) !void {
        r[0] = 1;
        put16(r, 2, @truncate(f.number));
        put(r, 4, @intCast((rest.len + 3) / 4));
        try f.write(r);
        try f.write(rest);
        try f.write(@as([3]u8, @splat(0))[0 .. (4 - rest.len % 4) % 4]);
    }

    fn refuse(f: *Fake, why: u8) !void {
        var r: [32]u8 = @splat(0);
        r[1] = why;
        put16(&r, 2, @truncate(f.number));
        try f.write(&r);
    }

    fn write(f: *Fake, bytes: []const u8) !void {
        var rest = bytes;
        while (rest.len > 0) {
            const n = sys.check(linux.write(f.fd, rest.ptr, rest.len)) catch |err| switch (err) {
                // The other side reads in between.
                error.WouldBlock => {
                    _ = if (f.d.server.x11) |m| m.work() else return;
                    continue;
                },
                // It hung up.
                else => return,
            };
            rest = rest[n..];
        }
    }

    /// The first word has the event's number, and what else is in there.
    fn event(f: *Fake, words: [8]u32) !void {
        var b: [32]u8 = undefined;
        for (words, 0..) |w, i| put(&b, i * 4, w);
        if (words[0] >> 16 == 0) put16(&b, 2, @truncate(f.number));
        try f.write(&b);
    }

    fn drop(f: *Fake, where: Where) !void {
        if (f.props.remove(where)) try f.event(.{ ev.property, where.window, where.name, 0, 1, 0, 0, 0 });
    }

    fn atomOf(f: *Fake, name: []const u8) !u32 {
        if (std.mem.eql(u8, name, "STRING")) return atom.string;
        for (f.names.items, 100..) |known, i| if (std.mem.eql(u8, known, name)) return @intCast(i);
        try f.names.append(f.arena.allocator(), try f.arena.allocator().dupe(u8, name));
        return @intCast(99 + f.names.items.len);
    }

    // ── what apps do ─────────────────────────────────────────────────────────────────────────

    fn set(f: *Fake, window: u32, name: u32, kind: u32, comptime T: type, values: []const T) !void {
        const bytes = try f.arena.allocator().dupe(u8, std.mem.sliceAsBytes(values));
        try f.props.put(f.arena.allocator(), .{ .window = window, .name = name }, .{ .kind = kind, .format = @bitSizeOf(T), .bytes = bytes });
        try f.event(.{ ev.property, window, name, 0, 0, 0, 0, 0 });
    }

    fn setWords(f: *Fake, window: u32, name: []const u8, values: []const u32) !void {
        try f.set(window, try f.atomOf(name), atom.cardinal, u32, values);
    }

    fn setAtoms(f: *Fake, window: u32, name: []const u8, values: []const []const u8) !void {
        var list: [8]u32 = undefined;
        for (values, list[0..values.len]) |v, *to| to.* = try f.atomOf(v);
        try f.set(window, try f.atomOf(name), atom.atom, u32, list[0..values.len]);
    }

    fn create(f: *Fake, id: u32, r: Rect, free: bool) !void {
        try f.event(.{ ev.create, root, id, two(r.x0, r.y0), two(r.width(), r.height()), two(0, @intFromBool(free)), 0, 0 });
    }

    /// Joins the window with a new surface, as Xwayland does when it is on the screen.
    fn join(f: *Fake, id: u32) !X {
        f.serial += 1;
        const s = try p.wl_compositor.create_surface(&f.app.conn, f.app.compositor);
        const xs = try more.xwayland_shell_v1.get_xwayland_surface(&f.app.conn, f.shell, s);
        try more.xwayland_surface_v1.set_serial(&f.app.conn, xs, @truncate(f.serial), @truncate(f.serial >> 32));
        try p.wl_surface.commit(&f.app.conn, s);
        try f.event(.{ ev.client_message | 32 << 8, id, try f.atomOf("WL_SURFACE_SERIAL"), @truncate(f.serial), @truncate(f.serial >> 32), 0, 0, 0 });
        return .{ .f = f, .id = id, .surface = s };
    }

    /// A window that wants to be shown, up to its first picture.
    fn show(f: *Fake, id: u32, w: i32, h: i32, color: u32) !X {
        try f.create(id, .of(0, 0, w, h), false);
        return f.map(id, color);
    }

    fn map(f: *Fake, id: u32, color: u32) !X {
        try f.event(.{ ev.map_request, root, id, 0, 0, 0, 0, 0 });
        try f.run();
        try testing.expect(f.find(op.map_window, &.{id}) != null);
        try f.event(.{ ev.map, root, id, 0, 0, 0, 0, 0 });
        const x = try f.join(id);
        try f.run();
        try x.draw(x.size(), color);
        return x;
    }

    /// A window that asks nobody: menus and the like.
    fn loose(f: *Fake, id: u32, r: Rect, color: u32) !X {
        try f.create(id, r, true);
        try f.event(.{ ev.map, root, id, 1, 0, 0, 0, 0 });
        const x = try f.join(id);
        try f.run();
        try x.draw(.{ r.width(), r.height() }, color);
        return x;
    }

    fn message(f: *Fake, id: u32, name: []const u8, data: [5]u32) !void {
        try f.event([_]u32{ ev.client_message | 32 << 8, id, try f.atomOf(name) } ++ data);
        try f.run();
    }

    // ── what we said ─────────────────────────────────────────────────────────────────────────

    /// The last request that begins like that.
    fn find(f: *Fake, code: u8, begins: []const u32) ?Said {
        var i = f.said.items.len;
        while (i > 0) {
            i -= 1;
            const s = f.said.items[i];
            if (s.code == code and s.words.len >= begins.len and std.mem.eql(u32, s.words[0..begins.len], begins)) return s;
        }
        return null;
    }

    fn property(f: *Fake, window: u32, name: []const u8) ![]const u32 {
        const v = f.props.get(.{ .window = window, .name = try f.atomOf(name) }) orelse return &.{};
        const out = try f.arena.allocator().alloc(u32, v.bytes.len / 4);
        for (out, 0..) |*w, i| w.* = std.mem.readInt(u32, v.bytes[i * 4 ..][0..4], .little);
        return out;
    }

    fn expectAtoms(f: *Fake, window: u32, name: []const u8, wanted: []const []const u8) !void {
        const list = try f.property(window, name);
        errdefer for (list) |n| std.debug.print("it has {s}\n", .{f.names.items[n - 100]});
        try testing.expectEqual(wanted.len, list.len);
        for (wanted) |w| try testing.expect(std.mem.findScalar(u32, list, try f.atomOf(w)) != null);
    }

    /// The last message of this kind to the app of a window: its words.
    fn told(f: *Fake, id: u32, name: []const u8) !?[]const u32 {
        const about = try f.atomOf(name);
        const protocols = try f.atomOf("WM_PROTOCOLS");
        var i = f.said.items.len;
        while (i > 0) {
            i -= 1;
            const s = f.said.items[i];
            if (s.code != op.send_event) continue;
            // As long as the server wants it, and to the window itself.
            try testing.expectEqual(10, s.words.len);
            if (s.words[0] != id or s.words[2] & 0xff != ev.client_message or s.words[4] != protocols or s.words[5] != about) continue;
            try testing.expectEqual(id, s.words[3]);
            return s.words[5..10];
        }
        return null;
    }
};

/// One window of an X11 app.
const X = struct {
    f: *Fake,
    id: u32,
    surface: u32,

    fn window(x: X) *Window {
        return x.f.app.client.conn.get(x.surface).?.data.surface.window.?;
    }

    /// The size the server gives it.
    fn size(x: X) [2]i32 {
        return x.f.m.windows.get(x.id).?.size;
    }

    fn draw(x: X, s: [2]i32, color: u32) !void {
        var paper: Paper = try .init(&x.f.app, s[0], s[1], t.xrgb, color);
        defer paper.deinit();
        try t.present(&x.f.app, x.surface, &paper);
        try x.f.run();
        try testing.expect(!x.f.app.broken);
    }

    fn expectPlace(x: X, r: Rect) !void {
        try testing.expectEqual(r, x.window().place());
    }

    /// The app counts on when it has drawn.
    fn counts(x: X, value: u32) !void {
        const alarm = x.f.m.windows.get(x.id).?.sync.alarm;
        try x.f.event(.{ sync_event + 1, alarm, 0, value, 0, value + 1, 0, 0 });
        try x.f.run();
    }

    fn frozen(x: X) !bool {
        return (try x.f.property(x.id, "_XWAYLAND_ALLOW_COMMITS"))[0] == 0;
    }
};

fn put(b: []u8, at: usize, value: u32) void {
    std.mem.writeInt(u32, b[at..][0..4], value, .little);
}

fn put16(b: []u8, at: usize, value: u16) void {
    std.mem.writeInt(u16, b[at..][0..2], value, .little);
}

test "an X11 window is one like all others, with its name and our bar" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const id = 0x400001;
    try f.create(id, .of(5, 5, 300, 200), false);
    try f.set(id, atom.wm_class, atom.string, u8, "xterm\x00XTerm\x00");
    try f.set(id, atom.wm_name, atom.string, u8, "caf\xe9");
    try f.setAtoms(id, "WM_PROTOCOLS", &.{ "WM_DELETE_WINDOW", "WM_TAKE_FOCUS" });
    const x = try f.map(id, 0x00ff0000);
    const w = x.window();
    try testing.expectEqualStrings("XTerm", w.app_id);
    try testing.expectEqualStrings("café", w.title);
    // In the middle, though it began at 5, 5: it didn't say that it means that.
    try x.expectPlace(.of(350, 183, 300, 200 + bar));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(350, 183 + bar));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(649, 416));
    try testing.expectEqual(w, d.server.in_use.?);
    // The server has it where it is seen, and its app knows about the bar.
    try testing.expectEqual([2]i32{ 350, 183 + bar }, f.m.windows.get(id).?.at);
    try testing.expectEqualSlices(u32, &.{ id, 3, 350, 183 + bar }, f.find(op.configure_window, &.{ id, 3 }).?.words);
    try testing.expectEqualSlices(u32, &.{ 0, 0, bar, 0 }, try f.property(id, "_NET_FRAME_EXTENTS"));
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, try f.property(id, "WM_STATE"));
    try testing.expectEqualSlices(u32, &.{id}, try f.property(root, "_NET_CLIENT_LIST"));
    try testing.expectEqualSlices(u32, &.{id}, try f.property(root, "_NET_ACTIVE_WINDOW"));
    try f.expectAtoms(id, "_NET_WM_STATE", &.{"_NET_WM_STATE_FOCUSED"});
    // It has the keys, and was told to take them.
    try testing.expect(f.find(op.set_input_focus, &.{id}) != null);
    try testing.expect(try f.told(id, "WM_TAKE_FOCUS") != null);

    // The longer name counts more, and stays.
    try f.set(id, try f.atomOf("_NET_WM_NAME"), try f.atomOf("UTF8_STRING"), u8, "हिन्दी\x00\xe0\xa4");
    try f.set(id, atom.wm_name, atom.string, u8, "other");
    try f.run();
    try testing.expectEqualStrings("हिन्दी", w.title);

    // Closing is asked for. One that can't be asked is ended.
    wt.press(&d, &.{ key.alt, key.f4 });
    try f.run();
    try testing.expect(try f.told(id, "WM_DELETE_WINDOW") != null);
    try testing.expect(f.find(op.kill_client, &.{id}) == null);
    try f.setAtoms(id, "WM_PROTOCOLS", &.{});
    try f.run();
    wt.press(&d, &.{ key.alt, key.f4 });
    try f.run();
    try testing.expect(f.find(op.kill_client, &.{id}) != null);

    try f.event(.{ ev.unmap, root, id, 0, 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual(@as(usize, 0), d.server.windows.items.len);
    try testing.expectEqualSlices(u32, &.{ 0, 0 }, try f.property(id, "WM_STATE"));
    try testing.expectEqualSlices(u32, &.{0}, try f.property(root, "_NET_ACTIVE_WINDOW"));
    // The same window once more, with another surface.
    _ = try f.map(id, 0x000000ff);
    try testing.expectEqual(@as(usize, 1), d.server.windows.items.len);
    try f.event(.{ ev.destroy, root, id, 0, 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual(@as(usize, 0), d.server.windows.items.len);
    try testing.expectEqual(@as(usize, 0), f.m.windows.count());
    try d.checkRedraw();
}

test "size and picture of an X11 window come together" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const id = 0x400001;
    try f.create(id, .of(0, 0, 300, 200), false);
    try f.setAtoms(id, "WM_PROTOCOLS", &.{"_NET_WM_SYNC_REQUEST"});
    try f.setWords(id, "_NET_WM_SYNC_REQUEST_COUNTER", &.{ 0x400005, 0x400006 });
    const x = try f.map(id, 0x00ff0000);
    try testing.expectEqual(@as(u32, 0x400005), f.find(sync, &.{0x400005}).?.words[0]);
    try testing.expect(!try x.frozen());
    f.clear();

    wt.press(&d, &.{ key.meta, key.left });
    try f.run();
    // It hears of the size it is to draw, and of the number to count to. Until then nothing of it changes.
    try testing.expectEqualSlices(u32, &.{ id, 15, 0, bar, 500, 600 - bar }, f.find(op.configure_window, &.{id}).?.words);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 0, 0 }, (try f.told(id, "_NET_WM_SYNC_REQUEST")).?[1..]);
    try testing.expect(try x.frozen());
    try x.expectPlace(.of(350, 183, 300, 200 + bar));
    // While it draws, nothing more is asked of it.
    f.clear();
    wt.press(&d, &.{ key.meta, key.right });
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try testing.expect(f.find(op.configure_window, &.{id}) == null);
    // Only the sign on its button is another one already.
    try d.checkRedraw();
    try x.counts(1);
    // Now it hears of the last one, at once.
    try testing.expectEqualSlices(u32, &.{ id, 15, 0, bar, 1000, 600 - bar }, f.find(op.configure_window, &.{ id, 15 }).?.words);
    try testing.expect(try x.frozen());
    try x.counts(2);
    try testing.expect(!try x.frozen());
    try x.expectPlace(.of(350, 183, 300, 200 + bar));
    try x.draw(.{ 1000, 600 - bar }, 0x000000ff);
    try x.expectPlace(.of(0, 0, 1000, 600));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, bar));

    // One that doesn't answer is waited for a second, and then not any more.
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try testing.expect(try x.frozen());
    try testing.expectEqual(@as(?u32, 1000), f.m.due(d.server.time));
    d.server.time +%= 1001;
    try f.run();
    try testing.expect(!try x.frozen());
    f.clear();
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try testing.expect(f.find(op.configure_window, &.{id}) != null);
    try testing.expect(!try x.frozen());
    try testing.expectEqual(@as(?u32, null), f.m.due(d.server.time));
    // It wakes up: from now on it is waited for again.
    try x.counts(3);
    try x.draw(x.size(), 0x000000ff);
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try testing.expect(try x.frozen());
}

test "an X11 window is pulled, and the other side stays" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const id = 0x400001;
    try f.create(id, .of(0, 0, 300, 200), false);
    // It grows by 10 and 20 from 100 by 100, and is never less than that.
    try f.set(id, atom.wm_normal_hints, atom.wm_normal_hints, u32, &.{ 16 | 64, 0, 0, 0, 0, 100, 100, 0, 0, 10, 20, 0, 0, 0, 0, 0, 0, 0 });
    const x = try f.map(id, 0x00ff0000);
    go(&d, 349, 300);
    wt.down(&d, 0x110);
    go(&d, 324, 300);
    try f.run();
    // 325 isn't possible: 320, and the right side stays where it is.
    try testing.expectEqualSlices(u32, &.{ id, 15, 330, 183 + bar, 320, 200 }, f.find(op.configure_window, &.{ id, 15 }).?.words);
    try x.expectPlace(.of(350, 183, 300, 200 + bar));
    try x.draw(.{ 320, 200 }, 0x00ff0000);
    try x.expectPlace(.of(330, 183, 320, 200 + bar));
    wt.up(&d, 0x110);
    try f.run();
    // Moving it is told when it is there.
    f.clear();
    go(&d, 450, 200);
    wt.down(&d, 0x110);
    go(&d, 350, 260);
    try f.run();
    try x.expectPlace(.of(230, 243, 320, 200 + bar));
    try testing.expectEqualSlices(u32, &.{ id, 3, 230, 243 + bar }, f.find(op.configure_window, &.{id}).?.words);
    wt.up(&d, 0x110);
    // No smaller than it can be, with the same side in place.
    go(&d, 229, 350);
    wt.down(&d, 0x110);
    go(&d, 900, 350);
    try f.run();
    try x.draw(.{ 100, 200 }, 0x00ff0000);
    try x.expectPlace(.of(450, 243, 100, 200 + bar));
    wt.up(&d, 0x110);
    try d.checkRedraw();
}

test "an X11 window with a shadow of its own" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const id = 0x400001;
    try f.create(id, .of(0, 0, 340, 260), false);
    try f.setWords(id, "_GTK_FRAME_EXTENTS", &.{ 20, 20, 10, 50 });
    const x = try f.map(id, 0x00ff0000);
    // Its bar is its own, and only what is inside the shadow counts.
    try x.expectPlace(.of(350, 200, 300, 200));
    try testing.expectEqual([2]i32{ 330, 190 }, f.m.windows.get(id).?.at);
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try testing.expectEqualSlices(u32, &.{ id, 15, @bitCast(@as(i32, -20)), @bitCast(@as(i32, -10)), 1040, 660 }, f.find(op.configure_window, &.{ id, 15 }).?.words);
    // It draws none while it fills the screen: then it has the wrong size, and gets another one.
    try f.setWords(id, "_GTK_FRAME_EXTENTS", &.{ 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual([2]i32{ 1000, 600 }, x.size());
    try x.draw(.{ 1000, 600 }, 0x00ff0000);
    try x.expectPlace(.of(0, 0, 1000, 600));
    wt.press(&d, &.{ key.meta, key.f });
    try f.run();
    try f.setWords(id, "_GTK_FRAME_EXTENTS", &.{ 20, 20, 10, 50 });
    try f.run();
    try testing.expectEqual([2]i32{ 340, 260 }, x.size());
    try x.draw(.{ 340, 260 }, 0x00ff0000);
    try x.expectPlace(.of(350, 200, 300, 200));
}

test "X11 menus lie where they want, above all, and close with a click elsewhere" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    var h: Hands = undefined;
    try h.init(&f.app, 5);
    defer h.deinit();
    const x = try f.show(0x400001, 300, 200, 0x00ff0000);
    const menu = try f.loose(0x400002, .of(360, 220, 80, 60), 0x0000ff00);
    try testing.expectEqual(@as(usize, 1), d.server.windows.items.len);
    try testing.expectEqual(@as(usize, 1), d.server.loose.items.len);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(360, 220));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(439, 279));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(440, 279));
    // The keys stay with the window.
    try testing.expectEqual(x.window(), d.server.in_use.?);
    go(&d, 370, 230);
    try f.run();
    try testing.expect(std.mem.endsWith(u8, h.buf[0..h.len], std.fmt.bufPrint(h.token_buf[0..], "on{d}:10,10 . ", .{menu.surface}) catch unreachable));
    // Another one above it, then the first one again.
    const second = try f.loose(0x400003, .of(400, 220, 80, 60), 0x000000ff);
    try f.event(.{ ev.configure, root, second.id, menu.id, two(400, 220), two(80, 60), 0, 0 });
    try f.run();
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(410, 230));
    try f.event(.{ ev.configure, root, second.id, 0, two(400, 220), two(80, 60), 0, 0 });
    try f.run();
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(410, 230));
    // It moves, by itself.
    try f.event(.{ ev.configure, root, menu.id, second.id, two(500, 400), two(80, 60), 0, 0 });
    try f.run();
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(500, 400));

    // A click on the app itself is its own business.
    f.clear();
    h.len = 0;
    go(&d, 600, 300);
    wt.down(&d, 0x110);
    wt.up(&d, 0x110);
    try f.run();
    try testing.expect(f.find(op.get_input_focus, &.{}) == null);
    // One on the desktop it hears of, though the mouse isn't there: beside everything it has.
    go(&d, 50, 50);
    try f.run();
    h.len = 0;
    wt.down(&d, 0x110);
    try f.run();
    wt.up(&d, 0x110);
    try f.run();
    try testing.expectEqualSlices(u32, &.{ f.m.nobody, 1 | 2 | 64, 0, 0, 0 }, f.find(op.configure_window, &.{f.m.nobody}).?.words);
    const lowest = d.server.loose.items[0].surface.id;
    const at = d.server.loose.items[0].xwin.?.at;
    var want: [100]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "on{d}:{d},{d} . press110 . release110 . off{d} . ", .{ lowest, -at[0], -at[1], lowest }), h.buf[0..h.len]);
    // Back on the app, our window goes out of the way.
    go(&d, 600, 300);
    try f.run();
    try testing.expectEqual(@as(u32, @bitCast(@as(i32, -10))), f.find(op.configure_window, &.{f.m.nobody}).?.words[2]);
    // Over an app that isn't X11 it hears of the click too, and that app gets it all the same.
    var k: Person = undefined;
    try k.init(&d, 20, 20, 200, 150, 0x00ffffff);
    defer k.deinit();
    go(&d, 100, 100);
    try f.run();
    h.len = 0;
    wt.down(&d, 0x110);
    wt.up(&d, 0x110);
    try f.run();
    try testing.expect(std.mem.find(u8, h.buf[0..h.len], "press110") != null);
    try wt.follow(&k, &d);
    try testing.expect(std.mem.find(u8, k.hands.buf[0..k.hands.len], "press110") != null);
    // The hand is quicker than the X11 server, and on the app again: that isn't clicked.
    wt.down(&d, 0x110);
    wt.up(&d, 0x110);
    go(&d, 600, 300);
    h.len = 0;
    try f.run();
    try testing.expect(std.mem.find(u8, h.buf[0..h.len], "press110") == null);
    // Without a menu there is nothing to close.
    for ([_]X{ menu, second }) |it| try f.event(.{ ev.unmap, root, it.id, 0, 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual(@as(usize, 0), d.server.loose.items.len);
    f.clear();
    wt.press(&d, &.{ key.meta, key.left });
    try f.run();
    try testing.expect(f.find(op.get_input_focus, &.{}) == null);
    try d.checkRedraw();
}

test "what X11 apps ask for: full screen, everything, small, another workspace" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const id = 0x400001;
    const x = try f.show(id, 300, 200, 0x00ff0000);
    const w = x.window();
    const full = try f.atomOf("_NET_WM_STATE_FULLSCREEN");
    const tall = try f.atomOf("_NET_WM_STATE_MAXIMIZED_VERT");
    const wide = try f.atomOf("_NET_WM_STATE_MAXIMIZED_HORZ");
    try f.message(id, "_NET_WM_STATE", .{ 1, full, 0, 1, 0 });
    try testing.expectEqual([2]i32{ 1000, 600 }, x.size());
    try f.expectAtoms(id, "_NET_WM_STATE", &.{ "_NET_WM_STATE_FULLSCREEN", "_NET_WM_STATE_FOCUSED" });
    try testing.expectEqualSlices(u32, &.{ 0, 0, 0, 0 }, try f.property(id, "_NET_FRAME_EXTENTS"));
    try x.draw(.{ 1000, 600 }, 0x00ff0000);
    try x.expectPlace(.of(0, 0, 1000, 600));
    try testing.expectEqual([2]i32{ 0, 0 }, f.m.windows.get(id).?.at);
    // Changed over twice: as before.
    try f.message(id, "_NET_WM_STATE", .{ 2, full, 0, 1, 0 });
    try testing.expectEqual([2]i32{ 300, 200 }, x.size());
    try x.draw(.{ 300, 200 }, 0x00ff0000);
    try x.expectPlace(.of(350, 183, 300, 200 + bar));
    // Only one way is nothing we have.
    try f.message(id, "_NET_WM_STATE", .{ 1, tall, 0, 1, 0 });
    try testing.expect(!w.want.maximized);
    try f.message(id, "_NET_WM_STATE", .{ 1, wide, tall, 1, 0 });
    try testing.expectEqual([2]i32{ 1000, 600 - bar }, x.size());
    try x.draw(x.size(), 0x00ff0000);
    // While it fills the screen it can't move itself, and hears where it is.
    f.clear();
    try f.event(.{ ev.configure_request, root, id, 0, two(10, 10), two(50, 50), two(0, 15), 0 });
    try f.run();
    try testing.expect(f.find(op.configure_window, &.{id}) == null);
    try testing.expectEqualSlices(u32, &.{ id, x11.mask.structure, ev.configure, id, id, 0, two(0, bar), two(1000, 600 - bar), 0, 0 }, f.find(op.send_event, &.{id}).?.words);
    try f.message(id, "_NET_WM_STATE", .{ 0, wide, tall, 1, 0 });
    try x.draw(.{ 300, 200 }, 0x00ff0000);

    // Now it can. The place it names is that of its bar.
    try f.event(.{ ev.configure_request, root, id, 0, two(100, 90), two(320, 210), two(0, 15), 0 });
    try f.run();
    try testing.expectEqualSlices(u32, &.{ id, 15, 100, 90 + bar, 320, 210 }, f.find(op.configure_window, &.{ id, 15 }).?.words);
    try x.draw(.{ 320, 210 }, 0x00ff0000);
    try x.expectPlace(.of(100, 90, 320, 210 + bar));

    try f.message(id, "WM_CHANGE_STATE", .{ 3, 0, 0, 0, 0 });
    try testing.expect(w.minimized);
    try testing.expectEqualSlices(u32, &.{ 3, 0 }, try f.property(id, "WM_STATE"));
    try f.expectAtoms(id, "_NET_WM_STATE", &.{"_NET_WM_STATE_HIDDEN"});
    try f.message(id, "_NET_ACTIVE_WINDOW", .{ 1, 0, 0, 0, 0 });
    try testing.expect(!w.minimized);
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, try f.property(id, "WM_STATE"));
    try f.message(id, "_NET_WM_DESKTOP", .{ 2, 0, 0, 0, 0 });
    try testing.expectEqual(@as(usize, 2), w.desk);
    try testing.expectEqualSlices(u32, &.{2}, try f.property(id, "_NET_WM_DESKTOP"));
    try f.message(id, "_NET_WM_DESKTOP", .{ 99, 0, 0, 0, 0 });
    try testing.expectEqual(@as(usize, 2), w.desk);
}

test "X11 windows that begin in another way" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    // The person said where, and it says that it means its bar. Another one means itself.
    for ([_]u32{ 1, 1 | 512 }, [_]i32{ 90, 90 - bar }, 0x400001..) |flags, y, id| {
        try f.create(@intCast(id), .of(100, 90, 300, 200), false);
        try f.set(@intCast(id), atom.wm_normal_hints, atom.wm_normal_hints, u32, &.{ flags, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10 });
        const x = try f.map(@intCast(id), 0x00ff0000);
        try x.expectPlace(.of(100, y, 300, 200 + bar));
    }
    // Full screen from the start, and back to the size it came with.
    try f.create(0x400011, .of(0, 0, 300, 200), false);
    try f.setAtoms(0x400011, "_NET_WM_STATE", &.{"_NET_WM_STATE_FULLSCREEN"});
    const big = try f.map(0x400011, 0x0000ff00);
    try big.expectPlace(.of(0, 0, 1000, 600));
    try f.message(0x400011, "_NET_WM_STATE", .{ 0, try f.atomOf("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0 });
    try testing.expectEqual([2]i32{ 300, 200 }, big.size());
    try big.draw(.{ 300, 200 }, 0x0000ff00);
    try testing.expectEqual([2]i32{ 300, 200 + bar }, .{ big.window().place().width(), big.window().place().height() });
    // Without a bar, by its own wish.
    try f.create(0x400021, .of(0, 0, 300, 200), false);
    try f.setWords(0x400021, "_MOTIF_WM_HINTS", &.{ 2, 0, 0, 0, 0 });
    const bare = try f.map(0x400021, 0x000000ff);
    try testing.expectEqual(@as(i32, 200), bare.window().place().height());
    // It changes its mind. Its picture stays as large as it is.
    try f.setWords(0x400021, "_MOTIF_WM_HINTS", &.{ 2, 0, 1, 0, 0 });
    try f.run();
    try testing.expectEqual(@as(i32, 200 + bar), bare.window().place().height());
    try testing.expectEqual([2]i32{ 300, 200 }, bare.size());
    // Larger than the screen: as large as there is room.
    const large = try f.show(0x400031, 3000, 2000, 0x00ffffff);
    try testing.expectEqual([2]i32{ 1000, 600 - bar }, large.size());
    // Small at first.
    try f.create(0x400041, .of(0, 0, 300, 200), false);
    try f.set(0x400041, atom.wm_hints, atom.wm_hints, u32, &.{ 2, 0, 3, 0, 0, 0, 0, 0, 0 });
    const small = try f.map(0x400041, 0x00ffffff);
    try testing.expect(small.window().minimized);
}

test "an X11 window that wants to be invisible is no window to the person" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const other = try f.show(0x600001, 300, 200, 0x00ff0000);
    const opacity = "_NET_WM_WINDOW_OPACITY";
    try f.create(0x400001, .of(0, 0, 400, 100), false);
    try f.setWords(0x400001, opacity, &.{0});
    const x = try f.map(0x400001, 0x0000ff00);
    const alone = struct {
        fn alone(fake: *Fake, desk: *Desk, one: X) !void {
            try testing.expectEqual(1, desk.server.windows.items.len);
            try testing.expectEqual(one.window(), desk.server.in_use.?);
            try testing.expectEqualSlices(u32, &.{one.id}, try fake.property(root, "_NET_ACTIVE_WINDOW"));
            try desk.checkRedraw();
        }
    }.alone;
    try alone(&f, &d, other);
    // To its app it is on the screen like any other, and it may go on drawing.
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, try f.property(x.id, "WM_STATE"));
    try x.draw(.{ 400, 100 }, 0x000000ff);
    // It can't take the keys, nor come to the front.
    f.clear();
    try f.event(.{ ev.focus_in | 3 << 8, x.id, 0, 0, 0, 0, 0, 0 });
    try f.message(x.id, "_NET_ACTIVE_WINDOW", .{ 1, 0, 0, 0, 0 });
    try testing.expect(f.find(op.set_input_focus, &.{other.id}) != null);
    try alone(&f, &d, other);
    // Hardly anything is still nothing.
    try f.setWords(x.id, opacity, &.{0x01010100});
    try f.run();
    try alone(&f, &d, other);
    // It fades in, with the picture it has. We show no half ones.
    for ([_]u32{ 0x01010101, 0x80000000, 0xffffffff }) |n| {
        try f.setWords(x.id, opacity, &.{n});
        try f.run();
        try testing.expectEqual(2, d.server.windows.items.len);
        try testing.expectEqual(x.window(), d.server.in_use.?);
        try testing.expectEqual([2]i32{ 400, 100 + bar }, .{ x.window().place().width(), x.window().place().height() });
    }
    // It fades out while it fills the screen, and comes back like that.
    try f.message(x.id, "_NET_WM_STATE", .{ 1, try f.atomOf("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0 });
    try x.draw(x.size(), 0x000000ff);
    try f.setWords(x.id, opacity, &.{0});
    try f.run();
    try alone(&f, &d, other);
    try f.drop(.{ .window = x.id, .name = try f.atomOf(opacity) });
    try f.run();
    try x.expectPlace(.of(0, 0, 1000, 600));
    try testing.expectEqual(x.window(), d.server.in_use.?);
    // It goes while nobody sees it, and is another time a window like all others.
    try f.setWords(x.id, opacity, &.{0});
    try f.run();
    try p.wl_surface.destroy(&f.app.conn, x.surface);
    try f.event(.{ ev.unmap, root, x.id, 0, 0, 0, 0, 0 });
    try f.run();
    try alone(&f, &d, other);
    try testing.expectEqual(0, f.m.lonely.items.len);
    try f.drop(.{ .window = x.id, .name = try f.atomOf(opacity) });
    const again = try f.map(x.id, 0x0000ff00);
    try testing.expectEqual(again.window(), d.server.in_use.?);
    try testing.expectEqual(2, d.server.windows.items.len);
}

test "X11 dialogs belong to their window, and circles don't stop us" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const a = try f.show(0x400001, 600, 400, 0x00ff0000);
    try f.create(0x400002, .of(0, 0, 200, 100), false);
    try f.set(0x400002, atom.wm_transient_for, atom.window, u32, &.{0x400001});
    const b = try f.map(0x400002, 0x0000ff00);
    try testing.expectEqual(a.window(), b.window().over.?);
    // In the middle of it.
    const pa = a.window().place();
    const pb = b.window().place();
    try testing.expectEqual(pa.x0 + 200, pb.x0);
    try testing.expectEqual(pa.y0 + 150, pb.y0);
    try f.set(0x400001, atom.wm_transient_for, atom.window, u32, &.{0x400002});
    try f.run();
    try testing.expectEqual(null, a.window().over);
    try f.set(0x400002, atom.wm_transient_for, atom.window, u32, &.{0x400002});
    try f.run();
    try testing.expectEqual(null, b.window().over);
    // Of the whole group: above the highest of them.
    for ([_]u32{ 0x400001, 0x400003 }) |id| {
        if (id == 0x400003) try f.create(id, .of(0, 0, 200, 100), false);
        try f.set(id, atom.wm_hints, atom.wm_hints, u32, &.{ 64, 0, 0, 0, 0, 0, 0, 0, 0x400001 });
    }
    try f.set(0x400003, atom.wm_transient_for, atom.window, u32, &.{root});
    try f.drop(.{ .window = 0x400001, .name = atom.wm_transient_for });
    const c = try f.map(0x400003, 0x000000ff);
    try testing.expectEqual(a.window(), c.window().over.?);
    // Its window goes, and it stays.
    try f.event(.{ ev.destroy, root, 0x400001, 0, 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual(null, c.window().over);
    try testing.expectEqual(@as(usize, 2), d.server.windows.items.len);
    // Something that only says that a program starts gets no bar and no keys.
    const before = d.server.in_use.?;
    try f.create(0x600001, .of(0, 0, 200, 100), false);
    try f.setAtoms(0x600001, "_NET_WM_WINDOW_TYPE", &.{ "UNKNOWN", "_NET_WM_WINDOW_TYPE_SPLASH" });
    const s = try f.map(0x600001, 0x00ffffff);
    try testing.expectEqual(@as(i32, 100), s.window().place().height());
    try testing.expectEqual(before, d.server.in_use.?);
    // A menu that asks to be shown like a window is a menu.
    try f.create(0x600002, .of(20, 30, 40, 50), false);
    try f.setAtoms(0x600002, "_NET_WM_WINDOW_TYPE", &.{"_NET_WM_WINDOW_TYPE_POPUP_MENU"});
    _ = try f.map(0x600002, 0x00ffff00);
    try testing.expectEqual(@as(usize, 1), d.server.loose.items.len);
    try testing.expectEqual(@as(u32, 0xffffff00), d.at(20, 30));
}

test "nobody takes the keys from another app" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const x = try f.show(0x400001, 300, 200, 0x00ff0000);
    const y = try f.show(0x600001, 300, 200, 0x0000ff00);
    try testing.expectEqual(y.window(), d.server.in_use.?);
    // The first one takes them: they are given back.
    f.clear();
    try f.event(.{ ev.focus_in | 3 << 8, x.id, 0, 0, 0, 0, 0, 0 });
    try f.run();
    try testing.expectEqual(y.window(), d.server.in_use.?);
    try testing.expect(f.find(op.set_input_focus, &.{y.id}) != null);
    // It asks to be in front instead: between X11 apps that is allowed.
    try f.message(x.id, "_NET_ACTIVE_WINDOW", .{ 1, 0, 0, 0, 0 });
    try testing.expectEqual(x.window(), d.server.in_use.?);
    // Not from a Wayland app.
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0x000000ff);
    defer k.deinit();
    try f.run();
    try testing.expect(d.server.in_use.?.xwin == null);
    try testing.expectEqualSlices(u32, &.{0}, try f.property(root, "_NET_ACTIVE_WINDOW"));
    try testing.expectEqual(f.m.nobody, f.find(op.set_input_focus, &.{}).?.words[0]);
    try f.message(x.id, "_NET_ACTIVE_WINDOW", .{ 1, 0, 0, 0, 0 });
    try testing.expect(d.server.in_use.?.xwin == null);
    // Two that fight about them don't keep us busy.
    f.clear();
    for (0..200) |_| {
        try f.event(.{ ev.focus_in | 3 << 8, x.id, 0, 0, 0, 0, 0, 0 });
        try f.run();
    }
    var given: usize = 0;
    for (f.said.items) |s| given += @intFromBool(s.code == op.set_input_focus);
    try testing.expect(given > 0 and given <= 20);
}

test "an X11 window on a screen that isn't at 100 percent is still sharp" {
    for ([_]u32{ 150, 180, 210, 240 }) |scale| {
        var d: Desk = try .init(testing.allocator, 1003, 601, scale);
        defer d.deinit();
        var f: Fake = undefined;
        try f.init(&d);
        defer f.deinit();
        const x = try f.show(0x400001, 301, 199, 0x00ff0000);
        try testing.expectEqual([2]i32{ 301, 199 }, x.size());
        // Every pixel of it is one of the screen's.
        var paper: Paper = try .init(&f.app, 301, 199, t.xrgb, 0);
        defer paper.deinit();
        for (paper.pixels(), 0..) |*to, i| to.* = @intCast(i * 7 & 0xffffff);
        try t.present(&f.app, x.surface, &paper);
        try f.run();
        const at = f.m.windows.get(x.id).?.at;
        for ([_][2]i32{ .{ 0, 0 }, .{ 299, 0 }, .{ 150, 100 }, .{ 299, 197 } }) |q|
            try testing.expectEqual(0xff000000 | paper.pixels()[@intCast(q[1] * 301 + q[0])], d.at(@intCast(at[0] + q[0]), @intCast(at[1] + q[1])));
        // All of the screen is all of it, to the last pixel.
        try f.message(x.id, "_NET_WM_STATE", .{ 1, try f.atomOf("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0 });
        try testing.expectEqual([2]i32{ 1003, 601 }, x.size());
        try x.draw(.{ 1003, 601 }, 0x000000ff);
        try testing.expectEqual(@as(u32, 0xff0000ff), d.at(0, 0));
        try testing.expectEqual(@as(u32, 0xff0000ff), d.at(1002, 600));
        // And back, to the pixel.
        try f.message(x.id, "_NET_WM_STATE", .{ 0, try f.atomOf("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0 });
        try testing.expectEqual([2]i32{ 301, 199 }, x.size());
        // Apps hear how large letters are to be.
        const v = f.props.get(.{ .window = root, .name = atom.resource_manager }).?;
        var want: [40]u8 = undefined;
        try testing.expect(std.mem.find(u8, v.bytes, try std.fmt.bufPrint(&want, "Xft.dpi:\t{d}\n", .{scale * 96 / 120})) != null);
    }
}

test "a game thinks the screen is smaller, and fills it all the same" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const x = try f.show(0x400001, 500, 300, 0x00ff0000);
    try f.setWords(x.id, "_XWAYLAND_RANDR_EMU_MONITOR_RECTS", &.{ 0, 0, 500, 300 });
    try f.message(x.id, "_NET_WM_STATE", .{ 1, try f.atomOf("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0 });
    try testing.expectEqual([2]i32{ 500, 300 }, x.size());
    // Xwayland stretches it with a viewport.
    const v = try p.wp_viewporter.get_viewport(&f.app.conn, f.app.viewporter, x.surface);
    try p.wp_viewport.set_destination(&f.app.conn, v, 1000, 600);
    try x.draw(.{ 500, 300 }, 0x000000ff);
    try x.expectPlace(.of(0, 0, 1000, 600));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(999, 599));
}

/// An app that has copied something, and one that pastes, both in X11.
fn owns(f: *Fake, which: u32, owner: u32) !void {
    try f.event(.{ fixes_event, f.m.share.window, owner, which, 1, 1, 0, 0 });
    try f.run();
}

test "what an X11 app copies can be pasted everywhere, in parts too" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const x = try f.show(0x400001, 300, 200, 0x00ff0000);
    const clip = try f.atomOf("CLIPBOARD");
    const place = try f.atomOf("_RYO_CAGE_COPIED");
    const utf8 = try f.atomOf("UTF8_STRING");
    const html = try f.atomOf("text/html");
    try owns(&f, clip, x.id);
    // Its kinds are asked for, and it answers.
    var ask = f.find(op.convert_selection, &.{}).?.words;
    try testing.expectEqualSlices(u32, &.{ clip, try f.atomOf("TARGETS"), place }, ask[1..4]);
    try testing.expectEqual(null, d.server.clipboard.source);
    try f.setAtoms(ask[0], "_RYO_CAGE_COPIED", &.{ "TARGETS", "UTF8_STRING", "text/html", "STRING", "SAVE_TARGETS" });
    try f.event(.{ ev.selection, 0, ask[0], clip, ask[2], place, 0, 0 });
    try f.run();
    const source = d.server.clipboard.source.?;
    try testing.expectEqual(@as(usize, 3), source.kinds.items.len);
    try testing.expect(source.has("text/plain;charset=utf-8") and source.has("text/html") and source.has("text/plain"));

    // Somebody pastes a little.
    var pipe: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&pipe, .{ .CLOEXEC = true, .NONBLOCK = true }));
    source.ask("text/html", pipe[1]);
    try f.run();
    ask = f.find(op.convert_selection, &.{}).?.words;
    try testing.expectEqualSlices(u32, &.{ clip, html, place }, ask[1..4]);
    try f.set(ask[0], place, html, u8, "<b>hi</b>");
    try f.event(.{ ev.selection, 0, ask[0], clip, html, place, 0, 0 });
    try f.run();
    var buf: [1 << 16]u8 = undefined;
    try testing.expectEqualStrings("<b>hi</b>", buf[0..try sys.read(pipe[0], &buf)]);
    // The pipe is closed, and the window for it is gone.
    try testing.expectEqual(@as(usize, 0), try sys.read(pipe[0], &buf));
    sys.close(pipe[0]);
    try testing.expect(f.find(op.destroy_window, &.{ask[0]}) != null);

    // And much, in parts, with a pipe that is slow.
    const much = try testing.allocator.alloc(u8, 300_001);
    defer testing.allocator.free(much);
    for (much, 0..) |*b, i| b.* = @truncate(i * 31 >> 3);
    _ = try sys.check(linux.pipe2(&pipe, .{ .CLOEXEC = true, .NONBLOCK = true }));
    defer sys.close(pipe[0]);
    source.ask("text/plain;charset=utf-8", pipe[1]);
    try f.run();
    ask = f.find(op.convert_selection, &.{}).?.words;
    try testing.expectEqual(utf8, ask[2]);
    try f.set(ask[0], place, try f.atomOf("INCR"), u32, &.{100});
    try f.event(.{ ev.selection, 0, ask[0], clip, utf8, place, 0, 0 });
    try f.run();
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var given: usize = 0;
    var ended = false;
    for (0..200) |_| {
        // The next part when the last one was taken away, and an empty one at the end.
        if (!ended and f.props.get(.{ .window = ask[0], .name = place }) == null) {
            const n = @min(70_000, much.len - given);
            try f.set(ask[0], place, utf8, u8, much[given..][0..n]);
            given += n;
            ended = n == 0;
        }
        try f.run();
        const n = sys.read(pipe[0], buf[0..20_000]) catch continue;
        if (n == 0) break;
        try got.appendSlice(testing.allocator, buf[0..n]);
    }
    try testing.expect(ended);
    try testing.expectEqualSlices(u8, much, got.items);
    try testing.expectEqual(@as(usize, 0), f.m.share.ins.items.len);

    // Its app ends, and what it had with it.
    try owns(&f, clip, 0);
    try testing.expectEqual(null, d.server.clipboard.source);
}

const Giver = struct {
    text: []const u8,
    asked: usize = 0,
    cancelled: bool = false,
    source: *share.Source = undefined,

    fn ask(data: *anyopaque, _: []const u8, fd: sys.fd_t) void {
        const g: *Giver = @ptrCast(@alignCast(data));
        g.asked += 1;
        // Beside us, as a real one: more than a pipe takes.
        const thread = std.Thread.spawn(.{}, give, .{ g.text, fd }) catch @panic("no thread");
        thread.detach();
    }

    fn give(text: []const u8, fd: sys.fd_t) void {
        sys.writeAll(fd, text) catch {};
        sys.close(fd);
    }

    fn cancel(data: *anyopaque) void {
        const g: *Giver = @ptrCast(@alignCast(data));
        g.cancelled = true;
    }

    fn copy(g: *Giver, d: *Desk, kinds: []const []const u8) !void {
        const s: *share.Source = try .create(testing.allocator, .{ .other = .{ .data = g, .ask = ask, .cancel = cancel } }, .copied);
        for (kinds) |k| try s.add(k);
        g.source = s;
        d.server.clipboard.set(&d.server, s);
    }

    fn end(g: *Giver, d: *Desk) void {
        d.server.clipboard.gone(&d.server, g.source);
        g.source.unref();
    }
};

test "what a Wayland app copied, X11 apps can paste, but only while they are used" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    const clip = try f.atomOf("CLIPBOARD");
    const utf8 = try f.atomOf("UTF8_STRING");
    const png = try f.atomOf("image/png");
    const into = try f.atomOf("INTO");
    const targets = try f.atomOf("TARGETS");
    const incr = try f.atomOf("INCR");
    var g: Giver = .{ .text = "caf\xc3\xa9" };
    try g.copy(&d, &.{ "text/plain;charset=utf-8", "image/png" });
    defer g.end(&d);
    // No X11 window is in use: they don't even hear of it.
    try f.run();
    try testing.expect(f.find(op.set_selection_owner, &.{ f.m.share.window, clip }) == null);
    const x = try f.show(0x400001, 300, 200, 0x00ff0000);
    try testing.expect(f.find(op.set_selection_owner, &.{ f.m.share.window, clip }) != null);
    try owns(&f, clip, f.m.share.window);
    const Paste = struct {
        fn ask(q: *Fake, id: u32, which: u32, kind: u32, to: u32) ![]const u32 {
            q.clear();
            try q.event(.{ ev.selection_request, 5, q.m.share.window, id, which, kind, to, 0 });
            for (0..2000) |_| {
                try q.run();
                if (q.find(op.send_event, &.{id})) |s| {
                    try testing.expectEqual(10, s.words.len);
                    try testing.expectEqualSlices(u32, &.{ ev.selection, 5, id, which, kind }, s.words[2..7]);
                    return s.words[7..8];
                }
                linux_sleep();
            }
            return error.NoAnswer;
        }
        fn linux_sleep() void {
            _ = linux.nanosleep(&.{ .sec = 0, .nsec = 1_000_000 }, null);
        }
    };
    try testing.expectEqual(into, (try Paste.ask(&f, x.id, clip, targets, into))[0]);
    const list = try f.property(x.id, "INTO");
    for ([_]u32{ targets, utf8, atom.string, png }) |a| try testing.expect(std.mem.findScalar(u32, list, a) != null);
    _ = try Paste.ask(&f, x.id, clip, utf8, into);
    try testing.expectEqualStrings("caf\xc3\xa9", f.props.get(.{ .window = x.id, .name = into }).?.bytes);
    _ = try Paste.ask(&f, x.id, clip, atom.string, into);
    try testing.expectEqualStrings("caf\xe9", f.props.get(.{ .window = x.id, .name = into }).?.bytes);
    try testing.expectEqual(@as(usize, 2), g.asked);
    // What it doesn't have.
    try testing.expectEqual(@as(u32, 0), (try Paste.ask(&f, x.id, clip, try f.atomOf("image/bmp"), into))[0]);
    try testing.expectEqual(@as(u32, 0), (try Paste.ask(&f, x.id, atom.primary, utf8, into))[0]);

    // Much, in parts: each when the last was taken away.
    const much = try testing.allocator.alloc(u8, 200_000);
    defer testing.allocator.free(much);
    for (much, 0..) |*b, i| b.* = @truncate(i * 31 >> 3);
    g.text = much;
    _ = try Paste.ask(&f, x.id, clip, png, into);
    try testing.expectEqual(incr, f.props.get(.{ .window = x.id, .name = into }).?.kind);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var over = false;
    for (0..2000) |_| {
        if (f.props.get(.{ .window = x.id, .name = into })) |v| {
            if (v.kind == png) {
                try got.appendSlice(testing.allocator, v.bytes);
                if (v.bytes.len == 0) {
                    over = true;
                    break;
                }
            }
            try f.drop(.{ .window = x.id, .name = into });
        } else Paste.linux_sleep();
        try f.run();
    }
    try testing.expect(over);
    try testing.expectEqualSlices(u8, much, got.items);
    try testing.expectEqual(@as(usize, 0), f.m.share.outs.items.len);

    // An X11 app copies something newer. We don't take that back while we ask what it is.
    f.clear();
    try owns(&f, clip, x.id);
    try testing.expect(f.find(op.set_selection_owner, &.{}) == null);
    // It has nothing after all: then the older one counts again.
    const ask = f.find(op.convert_selection, &.{}).?.words;
    try f.event(.{ ev.selection, 0, ask[0], clip, ask[2], 0, 0, 0 });
    try f.run();
    try testing.expect(f.find(op.set_selection_owner, &.{ f.m.share.window, clip }) != null);

    // A Wayland window is used: an X11 app may not look, nor put something in its place.
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0x000000ff);
    defer k.deinit();
    try f.run();
    try testing.expectEqual(@as(u32, 0), (try Paste.ask(&f, x.id, clip, utf8, into))[0]);
    const before = d.server.clipboard.source.?;
    f.clear();
    try owns(&f, clip, x.id);
    try testing.expect(f.find(op.convert_selection, &.{}) == null);
    try testing.expectEqual(before, d.server.clipboard.source.?);
    try testing.expect(!g.cancelled);
}

test "only the X11 server may join surfaces with windows" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    _ = try a.bind(more.xwayland_shell_v1, 1);
    try a.sync(&d);
    // It is out.
    try testing.expect(t.reason_len > 0);
    try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
}

test "an X11 server without extensions, one that hangs up, and one that talks nonsense" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    {
        var f: Fake = undefined;
        try f.initWith(&d, true);
        defer f.deinit();
        const x = try f.show(0x400001, 300, 200, 0x00ff0000);
        wt.press(&d, &.{ key.meta, key.f });
        try f.run();
        try x.draw(x.size(), 0x00ff0000);
        try x.expectPlace(.of(0, 0, 1000, 600));
        // It ends with windows, menus and a copy on its way.
        _ = try f.loose(0x400002, .of(1, 1, 10, 10), 0);
        try owns(&f, try f.atomOf("CLIPBOARD"), 0x400001);
    }
    d.turn();
    try testing.expectEqual(@as(usize, 0), d.server.windows.items.len + d.server.loose.items.len);
    var f: Fake = undefined;
    try f.init(&d);
    defer f.deinit();
    _ = try f.show(0x400001, 300, 200, 0x00ff0000);
    // An answer that nobody waited for is nothing. One without an end is.
    var r: [32]u8 = @splat(0);
    try f.reply(&r, "");
    try f.run();
    try testing.expect(!f.m.conn.ended);
    r[0] = 1;
    put(&r, 4, 0xffff_ffff);
    try f.write(&r);
    _ = f.m.work();
    try testing.expect(f.m.conn.ended and f.m.conn.reason.len > 0);
    d.turn();
}

test "random X11 apps" {
    var random: std.Random.DefaultPrng = .init(seed);
    const rng = random.random();
    for (0..fuzz_rounds / 10 + 1) |_| {
        var d: Desk = try .init(testing.allocator, 200, 120, ([_]u32{ 120, 150, 180, 240 })[rng.uintLessThan(usize, 4)]);
        defer d.deinit();
        var f: Fake = undefined;
        try f.initWith(&d, rng.uintLessThan(u8, 8) == 0);
        defer f.deinit();
        const known = f.names.items.len;
        var surfaces: [12]?X = @splat(null);
        for (0..120) |_| {
            const id: u32 = 0x400000 + @as(u32, rng.uintLessThan(u8, 3)) * 0x200000 + rng.uintLessThan(u8, 5);
            const any = struct {
                fn atom(r: std.Random, n: usize) u32 {
                    return if (r.boolean()) 100 + r.uintLessThan(u32, @intCast(n)) else r.uintLessThan(u32, 69);
                }
                fn number(r: std.Random) u32 {
                    return switch (r.uintLessThan(u8, 5)) {
                        0 => r.int(u32),
                        1 => r.uintLessThan(u32, 4),
                        2 => @bitCast(-@as(i32, r.uintLessThan(u8, 200))),
                        3 => 0x400000 + r.uintLessThan(u32, 5),
                        else => r.uintLessThan(u32, 300),
                    };
                }
            };
            switch (rng.uintLessThan(u8, 16)) {
                0, 1 => try f.create(id, .of(rng.int(i8), rng.int(i8), rng.uintLessThan(u8, 250), rng.uintLessThan(u8, 250)), rng.uintLessThan(u8, 4) == 0),
                2 => {
                    // Properties we read, with anything in them.
                    var words: [20]u32 = undefined;
                    for (&words) |*w| w.* = if (rng.boolean()) any.number(rng) else any.atom(rng, known);
                    try f.props.put(f.arena.allocator(), .{ .window = id, .name = any.atom(rng, known) }, .{
                        .kind = any.atom(rng, known),
                        .format = ([_]u8{ 8, 16, 32, 32, 32 })[rng.uintLessThan(usize, 5)],
                        .bytes = try f.arena.allocator().dupe(u8, std.mem.sliceAsBytes(words[0..rng.uintLessThan(usize, 21)])),
                    });
                },
                3 => {
                    const name = ([_][]const u8{ "WM_PROTOCOLS", "_NET_WM_WINDOW_TYPE", "_NET_WM_STATE", "_GTK_FRAME_EXTENTS", "_NET_WM_SYNC_REQUEST_COUNTER", "_MOTIF_WM_HINTS", "_XWAYLAND_RANDR_EMU_MONITOR_RECTS", "_NET_WM_WINDOW_OPACITY" })[rng.uintLessThan(usize, 8)];
                    var words: [6]u32 = undefined;
                    for (&words) |*w| w.* = if (name[1] == 'G' or name[1] == 'X') rng.uintLessThan(u32, 100) else any.atom(rng, known);
                    if (std.mem.endsWith(u8, name, "OPACITY") and rng.boolean()) words[0] = 0;
                    try f.setWords(id, name, words[0..rng.uintLessThan(usize, 7)]);
                },
                4 => {
                    var words: [18]u32 = undefined;
                    for (&words) |*w| w.* = any.number(rng);
                    try f.set(id, ([_]u32{ atom.wm_normal_hints, atom.wm_hints, atom.wm_transient_for })[rng.uintLessThan(usize, 3)], 1, u32, &words);
                },
                5, 6 => try f.event(.{ ev.map_request, root, id, 0, 0, 0, 0, 0 }),
                7 => try f.event(.{ @as(u32, if (rng.uintLessThan(u8, 3) == 0) ev.destroy else ev.unmap), root, id, 0, 0, 0, 0, 0 }),
                8 => try f.event(.{ ev.map, root, id, rng.uintLessThan(u32, 2), 0, 0, 0, 0 }),
                9 => surfaces[rng.uintLessThan(usize, surfaces.len)] = try f.join(id),
                10, 11 => if (surfaces[rng.uintLessThan(usize, surfaces.len)]) |x| {
                    const size: [2]i32 = if (f.m.windows.get(x.id)) |it| .{ @min(it.size[0], 400), @min(it.size[1], 400) } else .{ 1 + rng.uintLessThan(u8, 90), 1 + rng.uintLessThan(u8, 90) };
                    try x.draw(size, rng.int(u24));
                },
                12 => {
                    var e: [8]u32 = undefined;
                    for (&e) |*w| w.* = if (rng.boolean()) any.number(rng) else any.atom(rng, known);
                    e[0] = @as(u32, 2 + rng.uintLessThan(u8, 95)) | @as(u32, rng.int(u8)) << 8 | (if (rng.boolean()) @as(u32, 32 << 8) else 0) | (f.number & 0xffff) << 16;
                    e[1] = if (rng.boolean()) id else root;
                    // Longer ones say how long.
                    if (e[0] & 0x7f == ev.generic) e[1] = 0;
                    try f.event(e);
                },
                13 => {
                    const name = ([_][]const u8{ "_NET_WM_STATE", "_NET_ACTIVE_WINDOW", "_NET_CLOSE_WINDOW", "WM_CHANGE_STATE", "_NET_WM_DESKTOP", "_NET_WM_MOVERESIZE", "_NET_REQUEST_FRAME_EXTENTS", "WL_SURFACE_SERIAL" })[rng.uintLessThan(usize, 8)];
                    try f.event([_]u32{ ev.client_message | 32 << 8, id, try f.atomOf(name) } ++ [_]u32{ any.number(rng), any.atom(rng, known), any.atom(rng, known), rng.uintLessThan(u32, 12), 0 });
                },
                14 => {
                    go(&d, @floatFromInt(rng.uintLessThan(u32, 200)), @floatFromInt(rng.uintLessThan(u32, 120)));
                    wt.down(&d, 0x110);
                    if (rng.boolean()) go(&d, @floatFromInt(rng.uintLessThan(u32, 200)), @floatFromInt(rng.uintLessThan(u32, 120)));
                    if (rng.uintLessThan(u8, 4) != 0) wt.up(&d, 0x110);
                },
                else => {
                    wt.press(&d, &.{ key.meta, ([_]u32{ key.left, key.right, key.up, key.f, key.page_down, key.one, key.three })[rng.uintLessThan(usize, 7)] });
                    d.server.time +%= rng.uintLessThan(u32, 2000);
                },
            }
            if (rng.boolean()) {
                try f.run();
                try d.checkRedraw();
            }
            if (d.server.x11.?.conn.ended) break;
        }
        try f.run();
        errdefer std.debug.print("ended: {s} {s}\n", .{ f.m.conn.reason, t.reason_buf[0..t.reason_len] });
        try testing.expect(!f.app.broken);
        try testing.expect(!f.m.conn.ended);
        try t.checkWindows(&d);
        try d.checkRedraw();
    }
}

test "the door for X11 apps" {
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    var buf: [200]u8 = undefined;
    const at = try std.fmt.bufPrint(&buf, "/proc/self/fd/{d}", .{dir.dir.handle});
    const env = sys.Environ.of(testing.environ);
    var first = Host.openAt(env, at) orelse return error.SkipZigTest;
    try testing.expectEqualStrings(":0", first.name());
    // The next one takes the next number.
    var second = Host.openAt(env, at).?;
    try testing.expectEqualStrings(":1", second.name());
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    second.close(&d.server);
    // Too many failures in a row: whoever knocks is sent away at once.
    first.closed_until = 100;
    const caller: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
    defer sys.close(caller);
    const addr = try sys.unixAddress(first.door_path.slice());
    _ = try sys.check(linux.connect(caller, @ptrCast(&addr), @sizeOf(@TypeOf(addr))));
    var fds = first.polls(&d.server);
    fds[0].revents = linux.POLL.IN;
    var news: ?[]const u8 = null;
    try testing.expect(!first.work(&d.server, &fds, 50, &news));
    try testing.expectEqual(null, news);
    try testing.expectEqual(null, first.running);
    var one: [1]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), try sys.read(caller, &one));
    first.close(&d.server);
    // One whose program is gone is taken over, and nothing is left behind.
    var lock: [100]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&lock, "{s}/.X0-lock", .{at}, 0);
    const fd = try sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o444);
    try sys.writeAll(fd, " 999999999\n");
    sys.close(fd);
    var third = Host.openAt(env, at).?;
    try testing.expectEqualStrings(":0", third.name());
    third.close(&d.server);
    try testing.expectError(error.NotFound, sys.stat(path, false));
}
