//! Phones in the window, with a made-up `gio` in place of the real one: no phone is ever asked.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const archive = @import("archive.zig");
const draw_mod = @import("draw.zig");
const drives = @import("drives.zig");
const fs = @import("shared").fs;
const phones = @import("phones.zig");
const places_mod = @import("places.zig");
const Room = @import("app_tests.zig").Room;

const linux = std.os.linux;
const sys = zui.os.sys;
const t = std.testing;
const ms = std.time.ns_per_ms;

/// It knows one phone, whose files wait in "store" until it is opened. "shut": it doesn't let anybody in.
const gio =
    \\#!/bin/sh
    \\cd "$XDG_RUNTIME_DIR" || exit 1
    \\p=gvfs/mtp:host=Pixel
    \\case "$1 $2" in
    \\"mount -li") [ -e in ] && printf 'Volume(0): Pixel 8\n  activation_root=mtp://Pixel/\n'; exit 0;;
    \\"mount -u") mv $p store;;
    \\"mount mtp://Pixel/") [ ! -e shut ] && mv store $p;;
    \\"copy -p") [ ! -e full ] && cp "$4" "$5";;
    \\"rename --") mv "$3" "$(dirname "$3")/$4";;
    \\*) exit 1;;
    \\esac
;

const Rig = struct {
    r: Room,
    vars: [4:null]?[*:0]const u8,
    watcher: drives.Watcher,
    arena: std.heap.ArenaAllocator,

    fn init(g: *Rig) !void {
        try g.r.init();
        errdefer g.r.deinit();
        g.arena = .init(t.allocator);
        const a = g.r.arena.allocator();
        const home = g.r.home;
        for ([_][]const u8{ "bin", "run", "run/gvfs", "run/store", "run/store/Camera", "run/store/Music", "usb", "usb/1-3:1.0" }) |d| _ = try fs.ok(linux.mkdir(try g.r.at(d), 0o755));
        try g.r.file("bin/gio", gio);
        _ = try fs.ok(linux.chmod(try g.r.at("bin/gio"), 0o755));
        try g.r.file("run/store/Camera/one.jpg", "first");
        try g.r.file("run/store/Camera/two.jpg", "second");
        try g.r.file("run/in", "");
        try g.r.file("usb/1-3:1.0/interface", "MTP\n");
        g.vars = .{
            try a.printSentinel("PATH={s}/bin:/usr/bin:/bin", .{home}, 0),
            try a.printSentinel("HOME={s}", .{home}, 0),
            try a.printSentinel("XDG_RUNTIME_DIR={s}/run", .{home}, 0),
            "DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nowhere",
        };
        g.r.b.app.worker.env = .{ .block = &g.vars };
        phones.made_up = try g.r.at("run/gvfs");
        g.watcher = try .init(t.allocator, .{ .block = &g.vars });
        g.watcher.usb = try g.r.at("usb");
        g.watcher.begin();
        try g.places();
    }
    fn deinit(g: *Rig) void {
        g.watcher.deinit();
        phones.made_up = "";
        g.r.deinit();
        g.arena.deinit();
    }
    /// Waits for news of the phones, and takes it in as the window does.
    fn places(g: *Rig) !void {
        var fds = [_]linux.pollfd{.{ .fd = g.watcher.fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 10 * std.time.ns_per_s);
        try t.expect(fds[0].revents != 0);
        sys.drain(g.watcher.fd);
        const app = &g.r.b.app;
        const a = g.arena.allocator();
        app.placesNow(try placesOf(a, g.r.home, try g.watcher.now(a)));
        app.reloadAll();
    }
    fn placesOf(a: std.mem.Allocator, home: []const u8, all: []const drives.Drive) ![]const places_mod.Place {
        return places_mod.all(a, home, home, &.{}, all, &.{}, .empty);
    }
    /// Waits until every folder asked for has been read.
    fn read(g: *Rig) !void {
        const app = &g.r.b.app;
        for (0..5000) |_| {
            app.hear();
            const waits = for (app.tabs.items) |x| {
                if (for (x.sides) |s| {
                    if (s) |p| if (p.fetch != null) break true;
                } else false) break true;
            } else false;
            if (!waits) return;
            sys.sleepNs(ms);
        }
        return error.TooSlow;
    }
    /// Does what is under way to its end.
    fn settle(g: *Rig) !void {
        g.r.b.settle();
        const app = &g.r.b.app;
        if (app.phones_old) {
            app.phones_old = false;
            g.watcher.again();
            try g.places();
        }
        try g.read();
    }
    fn press(g: *Rig, how: anytype) !void {
        const app = &g.r.b.app;
        var b: draw_mod.Buttons = .{};
        const l = app.layout();
        draw_mod.buttons(app, &l, &b);
        const row = for (b.all()) |x| {
            if (x.how == .place and std.mem.eql(u8, x.words, "Pixel 8")) break x.r;
        } else return error.NoPhone;
        for (b.all()) |x| if (x.how == how and x.r.y == row.y) {
            app.now += std.time.ns_per_s;
            _ = g.r.b.click(0x110, x.r.x + x.r.w / 2, x.r.y + x.r.h / 2);
            return;
        };
        return error.NoButton;
    }
    fn open(g: *Rig) !void {
        try g.press(.place);
        try g.settle();
        try g.at("run/gvfs/mtp:host=Pixel");
    }
    fn at(g: *Rig, want: []const u8) !void {
        try t.expectEqualStrings(if (want.len == 0) g.r.home else try g.r.at(want), g.r.b.app.here.listing.path);
    }
    fn go(g: *Rig, to: []const u8) !void {
        g.r.b.app.go(try g.r.at(to), .new);
        try g.read();
    }
    fn note(g: *Rig, want: []const u8) !void {
        try t.expectEqualStrings(want, g.r.b.app.note[0..g.r.b.app.note_len]);
    }
};

test "a phone: a click opens it, its folders come by a thread, and its button lets go of it" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    try g.open();
    try g.r.shows("Camera|Music");
    try t.expect(app.here.slow and app.here.place != null and app.here.beside == null);
    try t.expectEqualStrings("Pixel 8", app.called(app.here.listing.path));
    try g.r.b.apart();
    // The window goes on until the folder is here, and says after a while what it waits for.
    app.go(try g.r.at("run/gvfs/mtp:host=Pixel/Camera"), .new);
    try g.at("run/gvfs/mtp:host=Pixel");
    try t.expectEqual(null, app.coming_());
    app.now += 300 * ms;
    try t.expectEqualStrings("Camera", app.coming_().?);
    try g.read();
    try g.r.shows("one.jpg|two.jpg");
    try t.expectEqualStrings("image/jpeg", app.here.listing.items[0].kind.?);
    try t.expectEqual(.places, app.layout().panes);
    // Back, and on again; back while it still reads only gives that up.
    const alt = struct {
        fn f(x: *app_mod.App, k: zui.input.Key) void {
            _ = x.key(&.{ .key = k, .state = .pressed, .mods = .{ .alt = true } }, x.now);
        }
    }.f;
    alt(app, .left);
    try g.read();
    try g.r.shows("[Camera]|Music");
    alt(app, .right);
    try g.read();
    try g.at("run/gvfs/mtp:host=Pixel/Camera");
    try t.expectEqual(0, app.here.ahead.items.len);
    alt(app, .left);
    alt(app, .left);
    try g.read();
    try g.at("run/gvfs/mtp:host=Pixel/Camera");
    try g.press(.eject);
    try g.settle();
    try g.note("Pixel 8 can be unplugged now");
    try g.at("");
}

test "a phone that is pulled out while its folder is shown: the window goes home" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    try g.open();
    try g.go("run/gvfs/mtp:host=Pixel/Camera");
    _ = linux.unlink(try g.r.at("run/in"));
    _ = linux.unlink(try g.r.at("usb/1-3:1.0/interface"));
    _ = try fs.ok(linux.rename(try g.r.at("run/gvfs/mtp:host=Pixel"), try g.r.at("run/pulled")));
    g.watcher.again();
    try g.places();
    try g.read();
    try g.at("");
    try t.expectError(error.NoPhone, g.press(.place));
}

test "a phone that is locked says what to do, and shows its files once it is open" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    try g.r.file("run/shut", "");
    try g.press(.place);
    g.r.b.settle();
    try g.note("Couldn't open Pixel 8: unlock it, and choose File transfer on it");
    try g.at("");
    // Another one opens, but is empty as long as it is locked.
    _ = linux.unlink(try g.r.at("run/shut"));
    _ = try fs.ok(linux.rename(try g.r.at("run/store"), try g.r.at("run/files")));
    _ = try fs.ok(linux.mkdir(try g.r.at("run/store"), 0o755));
    try g.open();
    try t.expect(app.shut());
    try t.expect(app.wake(app.now).? <= app.now + 2 * std.time.ns_per_s);
    _ = try fs.ok(linux.rename(try g.r.at("run/files/Music"), try g.r.at("run/gvfs/mtp:host=Pixel/Music")));
    app.catchUp();
    try t.expect(app.here.fetch == null);
    app.now += 2 * std.time.ns_per_s;
    app.catchUp();
    try g.read();
    try g.r.shows("Music");
    try t.expect(!app.shut());
}

test "files go to a phone and come from it, and nothing pretends it can be undone" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    try g.open();
    const music = "run/gvfs/mtp:host=Pixel/Music";
    const camera = "run/gvfs/mtp:host=Pixel/Camera";
    app.bring(try g.r.at(music), &.{ try g.r.at("notes.txt"), try g.r.at("docs") }, false);
    try g.settle();
    try t.expect(g.r.has(music ++ "/docs/notes.txt") and g.r.has(music ++ "/notes.txt") and g.r.has("notes.txt"));
    try t.expectEqual(0, app.undo.items.len);
    // Moved there, and moved from there.
    app.bring(try g.r.at(camera), &.{try g.r.at("photo 2.jpg")}, true);
    try g.settle();
    try t.expect(g.r.has(camera ++ "/photo 2.jpg") and !g.r.has("photo 2.jpg"));
    app.bring(g.r.home, &.{try g.r.at(camera ++ "/one.jpg")}, true);
    try g.settle();
    try t.expect(g.r.has("one.jpg") and !g.r.has(camera ++ "/one.jpg"));
    try t.expectEqual(0, app.undo.items.len);
    // A copy from it is one like any other.
    app.bring(g.r.home, &.{try g.r.at(camera ++ "/two.jpg")}, false);
    try g.settle();
    try t.expectEqual(1, app.undo.items.len);
    // A name that is taken: they are asked, and the new one takes its place.
    try g.r.file("two.jpg", "another one");
    app.bring(try g.r.at(camera), &.{try g.r.at("two.jpg")}, false);
    try t.expectEqual(.clash, app.ask.?.about);
    _ = g.r.b.clickOn(.{ .answer = 1 });
    try g.settle();
    var buf: [32]u8 = undefined;
    const fd = try sys.open(try g.r.at(camera ++ "/two.jpg"), .{}, 0);
    defer sys.close(fd);
    try t.expectEqualStrings("another one", buf[0..try sys.read(fd, &buf)]);
    try t.expect(!g.r.has(camera ++ "/two (2).jpg"));
    // It takes nothing more: what was to be moved is still here.
    try g.r.file("run/full", "");
    app.bring(try g.r.at(camera), &.{try g.r.at("photo 10.jpg")}, true);
    try g.settle();
    try g.note("Couldn't move photo 10.jpg: the phone didn't accept it");
    try t.expect(g.r.has("photo 10.jpg") and !g.r.has(camera ++ "/photo 10.jpg"));
}

test "on a phone: new folders, new names, and deleting only after a question" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    try g.open();
    try g.go("run/gvfs/mtp:host=Pixel/Camera");
    _ = app.act(.folder);
    try g.settle();
    try t.expectEqual(.name, app.editing);
    g.r.b.write("Trip");
    g.r.b.key(.enter, false);
    try g.settle();
    try g.r.shows("[Trip]|one.jpg|two.jpg");
    try t.expectEqual(0, app.undo.items.len);
    app.pickName("one.jpg");
    g.r.b.key(.delete, false);
    try t.expectEqualStrings("Delete one.jpg for good? Phones have no trash", app.ask.?.words[0..app.ask.?.len]);
    _ = g.r.b.clickOn(.{ .answer = 1 });
    try g.settle();
    try g.r.shows("Trip|[one.jpg]|two.jpg");
    g.r.b.key(.delete, false);
    _ = g.r.b.clickOn(.{ .answer = 0 });
    try g.settle();
    try g.r.shows("Trip|two.jpg");
}

test "what is in an archive can go to a phone at once" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    archive.program = @import("test_paths").reader ++ "";
    try g.open();
    app.do(.{ .pack = .{ .from = &.{try g.r.at("docs/notes.txt")}, .to = try g.r.at("music"), .name = "notes.zip" } });
    try g.settle();
    app.bring(try g.r.at("run/gvfs/mtp:host=Pixel/Music"), &.{try g.r.at("music/notes.zip/notes.txt")}, false);
    try g.settle();
    try t.expect(g.r.has("run/gvfs/mtp:host=Pixel/Music/notes.txt"));
    try g.note("Extracted notes.txt to Music");
    // Nothing of it stays on the way.
    const fd = try fs.openDir(linux.AT.FDCWD, try g.r.at(".cache/buzz/opened"), true);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    try t.expectEqual(null, try names.next());
}
