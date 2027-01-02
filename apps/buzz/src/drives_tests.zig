//! The drives, with a made-up disk service on a bus of its own. No test ever talks to the real one.

const std = @import("std");
const zui = @import("zui");
const drives = @import("drives.zig");
const jobs = @import("jobs.zig");
const shared = @import("shared");
const sys = zui.os.sys;
const dbus = zui.dbus;
const linux = std.os.linux;
const t = std.testing;
const Bus = shared.bus.Bus;

const Disks = shared.udisks.testing.Disks;

var units = [_]Disks.Unit{ .{ .name = "stick" }, .{ .name = "inner", .bus = "", .removable = false, .powers_off = false }, .{ .name = "dvd", .bus = "sata", .optical = true, .powers_off = false }, .{ .name = "sd", .bus = "sdio", .powers_off = false }, .{ .name = "live" }, .{ .name = "safe" } };

fn some() [15]Disks.Block {
    return .{
        // The computer's own disk: its start, the system, and one with other files.
        .{ .name = "sda", .drive = "inner", .parts = true, .files = false },
        .{ .name = "sda1", .drive = "inner", .size = 512 << 20 },
        .{ .name = "sda2", .drive = "inner", .mount = "/" },
        .{ .name = "sda3", .drive = "inner", .label = "Games", .size = 500_000_000_000 },
        .{ .name = "sda4", .drive = "inner", .usage = "other", .files = false },
        .{ .name = "zram0", .usage = "other", .files = false },
        .{ .name = "loop0", .label = "Image" },
        // A stick with two parts, one open.
        .{ .name = "sdb", .drive = "stick", .parts = true, .files = false },
        .{ .name = "sdb1", .drive = "stick", .label = "Backup", .mount = "/run/media/anna/Backup" },
        .{ .name = "sdb2", .drive = "stick", .size = 4_000_000_000, .to = "/run/media/anna/second" },
        .{ .name = "sr0", .drive = "dvd", .label = "Film", .to = "/run/media/anna/Film" },
        .{ .name = "mmc", .drive = "sd", .size = 64_000_000_000 },
        // The stick the computer was started from.
        .{ .name = "sdc1", .drive = "live", .mount = "/run/live/medium" },
        .{ .name = "sdd", .drive = "safe", .usage = "crypto", .files = false, .crypt = true, .label = "" },
        // An empty card reader.
        .{ .name = "sde", .drive = "sd", .size = 0, .files = false },
    };
}

fn wait(w: *drives.Watcher) !void {
    var fds = [_]linux.pollfd{.{ .fd = w.fd, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 5 * std.time.ns_per_s);
    try t.expect(fds[0].revents != 0);
    sys.drain(w.fd);
}

test "the drives worth showing: sticks first, nothing of the system's" {
    var blocks = some();
    const d: *Disks = try .start(&blocks, &units);
    defer d.deinit();
    var w: drives.Watcher = try .init(t.allocator, d.env());
    w.usb = "/nowhere";
    defer w.deinit();
    w.begin();
    try wait(&w);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    for (try w.now(a)) |x| try out.writer.print("{s} {t}{s}{s}{s}{s}\n", .{ x.name, x.kind, if (x.leaves) ", leaves" else "", if (x.locked) ", locked" else "", if (x.path != null) " at " else "", x.path orelse "" });
    try t.expectEqualStrings(
        \\64 GB card card, leaves
        \\Backup usb, leaves at /run/media/anna/Backup
        \\4 GB drive usb, leaves
        \\32 GB drive usb, leaves, locked
        \\Film disc, leaves
        \\Games disk
        \\
    , out.written());
    // One is taken out.
    d.mutex.lock();
    d.blocks = d.blocks[0..8];
    d.mutex.unlock();
    d.changed.store(true, .release);
    try wait(&w);
    const left = try w.now(a);
    try t.expectEqual(1, left.len);
    const address = try left[0].address(a);
    try t.expect(drives.isAddress(address) and !drives.isAddress("/home/x:") and !drives.isAddress("drive/x"));
    try t.expectEqualStrings(left[0].block, drives.blockOf(address));
}

test "without a disk service there is nothing, and nothing waits" {
    const vars = [_:null]?[*:0]const u8{"DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nowhere"};
    var w: drives.Watcher = try .init(t.allocator, .{ .block = &vars });
    w.usb = "/nowhere";
    w.begin();
    try t.expectEqual(0, (try w.now(t.allocator)).len);
    w.deinit();
}

const Ordered = struct {
    d: *Disks,
    arena: std.heap.ArenaAllocator,
    bus: Bus,
    progress: shared.fs.Progress = .{},
    out: drives.Out = .{},

    fn init(blocks: []Disks.Block) !Ordered {
        const d: *Disks = try .start(blocks, &units);
        return .{ .d = d, .arena = .init(t.allocator), .bus = .{ .gpa = t.allocator, .env = d.env(), .which = .system } };
    }
    fn deinit(o: *Ordered) void {
        o.bus.close();
        o.arena.deinit();
        o.d.deinit();
    }
    fn mount(o: *Ordered, comptime name: []const u8, password: ?[]const u8) drives.Error![:0]const u8 {
        return drives.mount(o.arena.allocator(), &o.bus, "/org/freedesktop/UDisks2/block_devices/" ++ name, password);
    }
    fn eject(o: *Ordered, comptime name: []const u8) drives.Error!void {
        return drives.eject(o.arena.allocator(), &o.bus, "/org/freedesktop/UDisks2/block_devices/" ++ name, &o.progress, &o.out);
    }
    fn told(o: *Ordered, want: []const u8) !void {
        o.d.mutex.lock();
        defer o.d.mutex.unlock();
        try t.expectEqualStrings(want, o.d.told.items);
        o.d.told.clearRetainingCapacity();
    }
};

test "a drive is opened, also one that somebody opened just before" {
    var blocks = some();
    var o: Ordered = try .init(&blocks);
    defer o.deinit();
    try t.expectEqualStrings("/run/media/anna/second", try o.mount("sdb2", null));
    // They may be asked for a password.
    try o.told("Mount sdb2, ");
    try t.expectEqualStrings("/run/media/anna/second", try o.mount("sdb2", null));
    for ([_]struct { []const u8, drives.Error }{
        .{ "UDisks2.Error.NotAuthorizedDismissed", error.GivenUp },
        .{ "UDisks2.Error.NotAuthorizedCanObtain", error.Denied },
        .{ "UDisks2.Error.NotAuthorized", error.Denied },
        .{ "UDisks2.Error.Failed", error.Unreadable },
        .{ "DBus.Error.UnknownObject", error.Gone },
        .{ "DBus.Error.ServiceUnknown", error.NoService },
    }) |c| {
        o.d.no = c[0];
        try t.expectError(c[1], o.mount("sr0", null));
    }
}

test "a locked drive opens with its password only" {
    var blocks: [2]Disks.Block = .{ .{ .name = "sdd", .drive = "safe", .usage = "crypto", .files = false, .crypt = true }, .{ .name = "dm0", .backing = "sdd", .label = "Papers", .to = "/run/media/anna/Papers", .size = 0 } };
    var o: Ordered = try .init(&blocks);
    defer o.deinit();
    try t.expectError(error.Password, o.mount("sdd", "wrong"));
    try o.told("Unlock sdd, ");
    try t.expectEqualStrings("/run/media/anna/Papers", try o.mount("sdd", "right"));
    try o.told("Unlock sdd, Mount dm0, ");
    // The password is nowhere in what is sent next.
    for ([_][]const u8{ o.bus.buffers.scratch, o.bus.buffers.out }) |x| try t.expectEqual(null, std.mem.find(u8, x, "right"));
    // Let go of, it is locked again.
    try o.eject("dm0");
    try o.told("Unmount dm0, Lock sdd, PowerOff safe, ");
    try t.expect(o.out.leaves);
}

test "a stick goes with all its parts, a disk inside stays, and the one the system runs from is left on" {
    var blocks = some();
    blocks[9].mount = "/run/media/anna/second";
    var o: Ordered = try .init(&blocks);
    defer o.deinit();
    try o.eject("sdb1");
    try o.told("Unmount sdb1, Unmount sdb2, PowerOff stick, ");
    try t.expect(o.out.leaves);
    blocks[3].mount = "/run/media/anna/Games";
    o.out = .{};
    try o.eject("sda3");
    try o.told("Unmount sda3, ");
    try t.expect(!o.out.leaves);
    blocks[10].mount = "/run/media/anna/Film";
    try o.eject("sr0");
    try o.told("Unmount sr0, Eject dvd, ");
    try t.expectError(error.Gone, o.eject("sdz"));
}

test "something that is busy for a moment is waited for, and then told" {
    var blocks = some();
    var o: Ordered = try .init(&blocks);
    defer o.deinit();
    o.d.busy = 2;
    try o.eject("sdb1");
    try o.told("Unmount sdb1, Unmount sdb1, Unmount sdb1, PowerOff stick, ");
    blocks[8].mount = "/run/media/anna/Backup";
    o.d.busy = 100;
    o.out = .{};
    try t.expectError(error.Busy, o.eject("sdb1"));
    try t.expect(!o.out.leaves);
}

test "who still uses a folder is found by name" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [linux.PATH_MAX]u8 = undefined;
    const path = buf[0..try tmp.dir.realPathFile(t.io, ".", &buf)];
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("", try shared.udisks.users(a, path));
    var child = try std.process.spawn(t.io, .{ .argv = &.{ "sleep", "30" }, .cwd = .{ .path = path } });
    defer child.kill(t.io);
    // It has its own name only once it runs.
    for (0..100) |_| {
        if (std.mem.eql(u8, try shared.udisks.users(a, path), "sleep")) break;
        sys.sleepNs(10 * std.time.ns_per_ms);
    }
    try t.expectEqualStrings("sleep", try shared.udisks.users(a, path));
}

test "an ejected drive waits for the copy that goes to it, and holds up nothing else" {
    var w: jobs.Worker = .{ .gpa = t.allocator, .trash = undefined, .wake = -1, .io = t.io };
    defer w.held.deinit(t.allocator);
    const disks = [_]u64{1};
    var copy: jobs.Worker.Held = .{ .id = 1, .arena = undefined, .job = .{ .copy = .{ .from = &.{}, .to = "/run/media/a/B" } }, .paths = &.{ "/home/a/film", "/run/media/a/B/film" }, .reads = 1, .disks = &disks, .since = 1 };
    var out: jobs.Worker.Held = .{ .id = 2, .arena = undefined, .job = .{ .eject = .{ .block = "/b", .name = "B", .path = "/run/media/a/B" } }, .paths = &.{"/run/media/a/B"}, .disks = &.{} };
    var name: jobs.Worker.Held = .{ .id = 3, .arena = undefined, .job = .{ .rename = .{ .path = "/home/a/x", .name = "y" } }, .paths = &.{ "/home/a/x", "/home/a/y" }, .disks = &.{} };
    for ([_]*jobs.Worker.Held{ &copy, &out, &name }) |h| try w.held.append(t.allocator, h);
    try t.expect(!w.may(&out) and w.may(&name));
    _ = w.held.orderedRemove(0);
    out.since = 1;
    try t.expect(w.may(&out) and w.may(&name));
}

const app_mod = @import("app.zig");
const draw_mod = @import("draw.zig");
const places = @import("places.zig");
const Room = @import("app_tests.zig").Room;

/// The window with these drives at its side.
const Plugged = struct {
    d: *Disks,
    r: Room,
    env: sys.Environ,

    fn init(p: *Plugged, blocks: []Disks.Block) !void {
        try p.r.init();
        errdefer p.r.deinit();
        p.d = try .start(blocks, &units);
        p.d.vars[1] = (try p.r.b.arena.allocator().printSentinel("HOME={s}", .{p.r.home}, 0)).ptr;
        p.env = p.r.b.app.extras.env;
        p.r.b.app.extras.env = p.d.env();
        p.r.b.app.worker.env = p.d.env();
        try p.look();
    }
    fn deinit(p: *Plugged) void {
        p.r.b.app.extras.env = p.env;
        p.r.deinit();
        p.d.deinit();
    }
    /// Asks what there is, as the window does when it is told of a change.
    fn look(p: *Plugged) !void {
        const a = p.r.b.arena.allocator();
        var bus: Bus = .{ .gpa = t.allocator, .env = p.d.env(), .which = .system };
        defer bus.close();
        p.r.b.app.placesNow(try places.all(a, p.r.home, p.r.home, &.{}, try drives.ask(a, &bus), &.{}, .empty));
        p.r.b.app.reloadAll();
    }
    fn button(p: *Plugged, how: anytype, name: []const u8) ?draw_mod.Button {
        const app = &p.r.b.app;
        var b: draw_mod.Buttons = .{};
        const l = app.layout();
        draw_mod.buttons(app, &l, &b);
        const row = for (b.all()) |x| {
            if (x.how == .place and std.mem.eql(u8, x.words, name)) break x;
        } else return null;
        for (b.all()) |x| if (x.how == how and x.r.y == row.r.y) return x;
        return null;
    }
    fn press(p: *Plugged, how: anytype, name: []const u8) void {
        const r = p.button(how, name).?.r;
        p.r.b.app.now += std.time.ns_per_s;
        _ = p.r.b.click(0x110, r.x + r.w / 2, r.y + r.h / 2);
    }
    fn note(p: *Plugged, want: []const u8) !void {
        try t.expectEqualStrings(want, p.r.b.app.note[0..p.r.b.app.note_len]);
    }
    fn at(p: *Plugged, want: []const u8) !void {
        try t.expectEqualStrings(want, p.r.b.app.here.listing.path);
    }
};

test "a click on a drive opens it and goes in, and its button lets go of it" {
    var blocks: [1]Disks.Block = .{.{ .name = "sdb", .drive = "stick", .label = "Backup" }};
    var p: Plugged = undefined;
    try p.init(&blocks);
    defer p.deinit();
    const b = &p.r.b;
    blocks[0].to = try p.r.at("docs");
    // Not open yet, it can't be let go of.
    try t.expect(p.button(.eject, "Backup") == null);
    try b.apart();
    p.press(.place, "Backup");
    try t.expect(b.app.driving("/org/freedesktop/UDisks2/block_devices/sdb"));
    try t.expect(p.button(.place, "Backup").?.off);
    b.settle();
    try p.look();
    try p.at(blocks[0].to);
    try t.expectEqualStrings("Backup", b.app.called(blocks[0].to));
    try b.apart();
    p.press(.eject, "Backup");
    b.settle();
    try p.note("Backup can be taken out now");
    try p.look();
    try t.expect(p.button(.eject, "Backup") == null);
    // They went elsewhere before it was open: nobody pulls them back.
    const home = try t.allocator.dupe(u8, p.r.home);
    defer t.allocator.free(home);
    b.app.go(home, .new);
    p.press(.place, "Backup");
    b.app.go(try p.r.at("docs"), .new);
    b.app.go("/", .new);
    b.settle();
    try p.at("/");
    try p.note("Backup is open now");
}

test "what goes wrong with a drive is told in words" {
    var blocks: [1]Disks.Block = .{.{ .name = "sdb", .drive = "stick", .label = "Backup" }};
    var p: Plugged = undefined;
    try p.init(&blocks);
    defer p.deinit();
    const b = &p.r.b;
    for ([_][2][]const u8{
        .{ "UDisks2.Error.NotAuthorizedDismissed", "" },
        .{ "UDisks2.Error.NotAuthorized", "Couldn't open Backup: you don't have permission" },
        .{ "UDisks2.Error.Failed", "Couldn't open Backup: Linux can't read it" },
        .{ "DBus.Error.UnknownObject", "Backup isn't there any more" },
    }) |c| {
        p.d.no = c[0];
        b.app.note_len = 0;
        p.press(.place, "Backup");
        b.settle();
        try p.note(c[1]);
    }
    p.d.no = null;
    blocks[0].mount = try p.r.at("docs");
    try p.look();
    p.d.busy = 100;
    p.press(.eject, "Backup");
    b.settle();
    try p.note("Couldn't eject Backup: something still uses it");
    try p.at(p.r.home);
}

test "a locked drive asks for its password on a card, and asks again when it was wrong" {
    var blocks: [2]Disks.Block = .{ .{ .name = "sdd", .drive = "safe", .usage = "crypto", .files = false, .crypt = true, .label = "Safe" }, .{ .name = "dm0", .backing = "sdd", .label = "Papers", .size = 0 } };
    var p: Plugged = undefined;
    try p.init(&blocks);
    defer p.deinit();
    const b = &p.r.b;
    const app = &b.app;
    blocks[1].to = try p.r.at("docs");
    // The lock at the end of its row does the same.
    p.press(.eject, "Safe");
    try t.expect(app.unlock != null and app.covered());
    b.key(.escape, false);
    try t.expect(app.unlock == null);
    p.press(.place, "Safe");
    // Nothing typed: nothing asked.
    b.key(.enter, false);
    try t.expect(app.unlock.?.state == .asks);
    b.write("wrong");
    try t.expectEqual(5, app.unlock.?.len);
    try t.expectEqual(0, app.here.find.text().len);
    try t.expect(app.spot().what == .password);
    b.key(.enter, false);
    try t.expect(app.unlock.?.state == .opening);
    b.settle();
    try t.expect(app.unlock.?.state == .wrong and app.unlock.?.len == 0);
    app.pasteText("right\n");
    _ = b.clickOn(.unlock_go);
    b.settle();
    try t.expect(app.unlock == null);
    try p.at(blocks[1].to);
}

test "the folders where drives are opened are nowhere to stay" {
    for ([_][]const u8{ "/run", "/run/media", "/run/media/anna", "/media", "/media/anna", "/mnt" }) |x| try t.expect(drives.between(x));
    for ([_][]const u8{ "/", "/run/media/anna/Backup", "/home/anna", "/mnt/x", "/run/user/1000" }) |x| try t.expect(!drives.between(x));
}

test "a drive that is plugged in comes into view, where the window is too low for all places" {
    var blocks: [2]Disks.Block = .{ .{ .name = "sdb", .drive = "stick", .label = "Backup" }, .{ .name = "sda3", .drive = "safe", .label = "New", .size = 0 } };
    var p: Plugged = undefined;
    try p.init(&blocks);
    defer p.deinit();
    const app = &p.r.b.app;
    app.sized(.{ 958, 240 });
    app.drives_told = false;
    // One that was there before is no news.
    try p.look();
    try t.expectEqual(0, app.here.side_top);
    p.d.mutex.lock();
    blocks[1].size = 8_000_000_000;
    p.d.mutex.unlock();
    try p.look();
    const r = p.button(.place, "New").?.r;
    const l = app.layout();
    try t.expect(app.here.side_top > 0 and r.y >= l.side.y and r.bottom() <= l.side.bottom());
}
