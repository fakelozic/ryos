//! `buzz --portal`: the part that other programs talk to. When one asks the desktop for a file to
//! open or a place to save (xdg-desktop-portal's FileChooser), or to show a file in its folder
//! (org.freedesktop.FileManager1), it opens a window for that and passes on what was chosen. The
//! bus starts it when needed, and it goes again after a while with nothing to do.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const apps_mod = @import("apps.zig");
const ask = @import("ask.zig");
const fs = @import("shared").fs;
const recent = @import("shared").recent;

const linux = std.os.linux;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const dbus = zui.dbus;
const bus = dbus.bus;
const wire = dbus.wire;
const ms = std.time.ns_per_ms;

const names = [_][]const u8{ "org.freedesktop.impl.portal.desktop.buzz", "org.freedesktop.FileManager1" };
const request_interface = "org.freedesktop.impl.portal.Request";
const most = 8;

/// One window that is open for somebody.
const Slot = struct {
    arena: std.heap.ArenaAllocator,
    caller: bus.Caller,
    handle: []const u8,
    /// The app that asks, by its .desktop file's name. Empty: nobody knows.
    app: []const u8,
    pid: spawn.pid_t,
    out: linux.fd_t,
    got: std.ArrayList(u8) = .empty,
    filters: []const app_mod.Filter,
    /// SaveFiles: these names go into the folder chosen.
    files: []const []const u8,
    folders: bool,
    /// A folder is asked for, not a file.
    choosing: bool,
};

const Portal = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    exe: [:0]const u8,
    slots: [most]?Slot = @splat(null),
    conn: dbus.Conn,

    // ── Asked for a file ──

    const Asked = struct { r: ask.Request = .{}, files: []const []const u8 = &.{}, multiple: bool = false, directory: bool = false };

    fn strings(a: std.mem.Allocator, r: *wire.Reader, bytes: bool) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        const end = try r.arrayEnd(4);
        while (r.pos < end) try out.append(a, if (bytes) try path(a, r) else try a.dupe(u8, try r.string()));
        return out.items;
    }

    /// A path sent as bytes with a 0 at its end.
    fn path(a: std.mem.Allocator, r: *wire.Reader) ![]const u8 {
        const end = try r.arrayEnd(1);
        const s = r.data[r.pos..end];
        r.pos = end;
        return a.dupe(u8, std.mem.sliceTo(s, 0));
    }

    fn filter(a: std.mem.Allocator, r: *wire.Reader) !app_mod.Filter {
        try r.alignTo(8);
        const name = try a.dupe(u8, try r.string());
        var globs: std.ArrayList([]const u8) = .empty;
        var kinds: std.ArrayList([]const u8) = .empty;
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const kind = try r.uint32();
            const s = try a.dupe(u8, try r.string());
            try if (kind == 0) globs.append(a, s) else kinds.append(a, s);
        }
        return .{ .name = name, .globs = globs.items, .kinds = kinds.items };
    }

    fn options(a: std.mem.Allocator, r: *wire.Reader) !Asked {
        var o: Asked = .{};
        var filters: std.ArrayList(app_mod.Filter) = .empty;
        var current: ?app_mod.Filter = null;
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            const is = struct {
                k: []const u8,
                s: []const u8,
                fn is(x: @This(), k: []const u8, s: []const u8) bool {
                    return std.mem.eql(u8, x.k, k) and std.mem.eql(u8, x.s, s);
                }
            }{ .k = key, .s = sig };
            if (is.is("accept_label", "s")) {
                // "_Save" has S underlined where there are underlines.
                const s = try a.dupe(u8, try r.string());
                const n = std.mem.replace(u8, s, "_", "", s);
                o.r.accept = s[0 .. s.len - n];
            } else if (is.is("multiple", "b")) o.multiple = try r.boolean() else if (is.is("directory", "b")) o.directory = try r.boolean() else if (is.is("current_name", "s")) o.r.name = try a.dupe(u8, try r.string()) else if (is.is("current_folder", "ay")) o.r.folder = try path(a, r) else if (is.is("current_file", "ay")) {
                const p = try path(a, r);
                if (fs.parentPath(p)) |parent| {
                    o.r.folder = parent;
                    o.r.name = fs.baseName(p);
                }
            } else if (is.is("files", "aay")) o.files = try strings(a, r, true) else if (is.is("current_filter", "(sa(us))")) current = try filter(a, r) else if (is.is("filters", "a(sa(us))")) {
                const e = try r.arrayEnd(8);
                while (r.pos < e) try filters.append(a, try filter(a, r));
            } else try r.skip(sig);
        }
        if (current) |c| {
            o.r.filter = for (filters.items, 0..) |f, i| {
                if (std.mem.eql(u8, f.name, c.name)) break i;
            } else blk: {
                try filters.append(a, c);
                break :blk filters.items.len - 1;
            };
        }
        o.r.filters = filters.items;
        return o;
    }

    fn openFile(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return choose(@ptrCast(@alignCast(ctx)), call, .open);
    }
    fn saveFile(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return choose(@ptrCast(@alignCast(ctx)), call, .save);
    }
    fn saveFiles(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return choose(@ptrCast(@alignCast(ctx)), call, .many);
    }

    fn choose(p: *Portal, call: *bus.Call, what: enum { open, save, many }) bus.HandlerError!void {
        const slot = for (&p.slots) |*s| {
            if (s.* == null) break s;
        } else return call.fail(bus.errors.failed, "too many windows are open already");
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        const a = arena.allocator();
        p.start(slot, &arena, a, call, what) catch |err| {
            arena.deinit();
            if (err == error.BadMessage) return error.BadMessage;
            call.fail(bus.errors.failed, "the window didn't open");
        };
    }

    fn start(p: *Portal, slot: *?Slot, arena: *std.heap.ArenaAllocator, a: std.mem.Allocator, call: *bus.Call, what: anytype) !void {
        const r = &call.args;
        const handle = try a.dupe(u8, try r.objectPath());
        const app = try a.dupe(u8, try r.string());
        const parent = try a.dupe(u8, try r.string());
        const title = try a.dupe(u8, try r.string());
        var o = try options(a, r);
        o.r.title = title;
        o.r.parent = parent;
        o.r.kind = switch (what) {
            .save => .save,
            .many => .folder,
            .open => if (o.directory) if (o.multiple) .folders else .folder else if (o.multiple) .many else .open,
        };
        if (o.r.accept.len == 0) o.r.accept = switch (o.r.kind) {
            .save => "Save",
            .open, .many => "Open",
            .folder, .folders => if (what == .many) "Save" else "Choose",
        };
        var words: std.Io.Writer.Allocating = .init(a);
        try ask.write(&words.writer, o.r);

        var in: [2]linux.fd_t = undefined;
        var out: [2]linux.fd_t = undefined;
        _ = try fs.ok(linux.pipe2(&in, .{ .CLOEXEC = true }));
        errdefer fs.close(in[1]);
        defer fs.close(in[0]);
        _ = try fs.ok(linux.pipe2(&out, .{ .CLOEXEC = true }));
        errdefer fs.close(out[0]);
        defer fs.close(out[1]);
        // All of it must fit in the pipe, for nobody reads yet.
        const F_SETPIPE_SZ = 1031;
        _ = linux.fcntl(in[1], F_SETPIPE_SZ, 1 << 20);
        sys.setNonblocking(in[1], true) catch {};
        const pid = try spawn.spawn(p.exe, &.{ p.exe, "--choose" }, .{ .environ = p.env, .stdin = in[0], .stdout = out[1], .stderr = 2, .own_session = true });
        sys.writeAll(in[1], words.written()) catch |err| {
            spawn.kill(pid);
            return err;
        };
        fs.close(in[1]);
        sys.setNonblocking(out[0], true) catch {};
        slot.* = .{ .arena = arena.*, .caller = call.later(), .handle = handle, .pid = pid, .out = out[0], .filters = o.r.filters, .files = o.files, .folders = what == .many, .choosing = o.directory, .app = app };
    }

    /// The window is gone: tells whoever asked what was chosen.
    fn finish(p: *Portal, slot: *?Slot) void {
        var s = slot.*.?;
        slot.* = null;
        defer s.arena.deinit();
        fs.close(s.out);
        const a = s.arena.allocator();
        const answer = ask.readAnswer(a, s.got.items) catch null;
        var w = s.caller.reply(&p.conn, "ua{sv}");
        w.uint32(if (answer == null) 1 else 0);
        const all = w.beginArray(8);
        if (answer) |x| p.results(a, &w, &s, x) catch {};
        w.endArray(all);
        _ = p.conn.send(&w);
    }

    fn results(p: *Portal, a: std.mem.Allocator, w: *wire.Writer, s: *const Slot, x: ask.Answer) !void {
        var uris: std.ArrayList([]const u8) = .empty;
        if (s.folders) {
            for (s.files) |f| try uris.append(a, try apps_mod.uri(a, try fs.joinPath(a, x.paths[0], fs.baseName(f))));
        } else {
            for (x.paths) |one| try uris.append(a, try apps_mod.uri(a, one));
            // It is opened or saved now. Folders are no files.
            if (!s.choosing and s.app.len > 0) recent.add(p.gpa, p.env, .{ .id = s.app, .exec = s.app }, x.paths, "application/octet-stream");
        }
        w.entry("uris", "as", @as([]const []const u8, uris.items));
        if (x.filter < s.filters.len) {
            const f = s.filters[x.filter];
            w.beginStruct();
            w.string("current_filter");
            w.variant("(sa(us))");
            w.beginStruct();
            w.string(f.name);
            const list = w.beginArray(8);
            for ([_][]const []const u8{ f.globs, f.kinds }, 0..) |part, kind| for (part) |g| {
                w.beginStruct();
                w.uint32(@intCast(kind));
                w.string(g);
            };
            w.endArray(list);
        }
    }

    /// Whoever asked doesn't want it any more.
    fn forget(p: *Portal, handle: []const u8) bool {
        for (&p.slots) |*slot| if (slot.*) |s| if (std.mem.eql(u8, s.handle, handle)) {
            spawn.kill(s.pid);
            return true;
        };
        return false;
    }

    // ── Asked to show something ──

    fn showItems(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return show(@ptrCast(@alignCast(ctx)), call, .item);
    }
    fn showFolders(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return show(@ptrCast(@alignCast(ctx)), call, .folder);
    }
    fn showDetails(ctx: *anyopaque, call: *bus.Call) bus.HandlerError!void {
        return show(@ptrCast(@alignCast(ctx)), call, .details);
    }

    fn show(p: *Portal, call: *bus.Call, what: enum { item, folder, details }) bus.HandlerError!void {
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const uris = strings(a, &call.args, false) catch |err| return if (err == error.BadMessage) error.BadMessage else call.fail(bus.errors.failed, "out of memory");
        // Several files of one folder: one window.
        var seen: std.ArrayList([]const u8) = .empty;
        for (uris) |u| {
            const file = (apps_mod.fromUri(a, u) catch null) orelse continue;
            const where = if (what == .item) fs.parentPath(file) orelse "/" else file;
            const twice = for (seen.items) |x| {
                if (std.mem.eql(u8, x, where)) break true;
            } else false;
            if (twice or seen.items.len >= 5) continue;
            seen.append(a, where) catch continue;
            const words: []const [:0]const u8 = switch (what) {
                .item => &.{ p.exe, "--pick", file },
                .folder => &.{ p.exe, file },
                .details => &.{ p.exe, "--details", file },
            };
            if (apps_mod.startAs(a, p.env, words, false, null)) |pid| p.letGo(pid);
        }
        call.ok();
    }

    /// Asks systemd to count a window as an app of its own. As a part of this service it would end when that does, half
    /// a minute later. Without systemd there is nobody who would end it.
    fn letGo(p: *Portal, pid: spawn.pid_t) void {
        var name: [40]u8 = undefined;
        var serial: u32 = 0;
        var w = p.conn.beginCall("org.freedesktop.systemd1", "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", "StartTransientUnit", "ssa(sv)a(sa(sv))", &serial);
        w.string(std.fmt.bufPrint(&name, "app-buzz-{d}.scope", .{pid}) catch unreachable);
        w.string("fail");
        const all = w.beginArray(8);
        w.beginStruct();
        w.string("PIDs");
        w.variant("au");
        const pids = w.beginArray(4);
        w.uint32(@intCast(pid));
        w.endArray(pids);
        w.beginStruct();
        w.string("Slice");
        w.variant("s");
        w.string("app.slice");
        w.endArray(all);
        w.endArray(w.beginArray(8));
        _ = p.conn.send(&w);
    }

    fn version(ctx: *anyopaque, index: usize, w: *wire.Writer) void {
        _ = ctx;
        _ = index;
        w.uint32(4);
    }
};

const ask_in = "osssa{sv}";
const chooser: bus.Interface = .{
    .name = "org.freedesktop.impl.portal.FileChooser",
    .methods = &.{
        .{ .name = "OpenFile", .in = ask_in, .out = "ua{sv}", .handler = Portal.openFile },
        .{ .name = "SaveFile", .in = ask_in, .out = "ua{sv}", .handler = Portal.saveFile },
        .{ .name = "SaveFiles", .in = ask_in, .out = "ua{sv}", .handler = Portal.saveFiles },
    },
    .properties = &.{.{ .name = "version", .signature = "u" }},
    .get = Portal.version,
};
const manager: bus.Interface = .{
    .name = "org.freedesktop.FileManager1",
    .methods = &.{
        .{ .name = "ShowItems", .in = "ass", .handler = Portal.showItems },
        .{ .name = "ShowFolders", .in = "ass", .handler = Portal.showFolders },
        .{ .name = "ShowItemProperties", .in = "ass", .handler = Portal.showDetails },
    },
};

/// How long it stays with nothing to do.
const rest = 30_000 * ms;

pub fn serve(gpa: std.mem.Allocator, env: sys.Environ, exe: [:0]const u8) !void {
    const buffers: dbus.conn.Buffers = try .alloc(gpa, .{ .in = 256 * 1024 });
    var p: Portal = .{ .gpa = gpa, .env = env, .exe = exe, .conn = .init(buffers) };
    try p.conn.connectSession(env);
    try p.conn.waitReady(5000 * ms);
    const objects = [_]bus.Object{
        .{ .path = "/org/freedesktop/portal/desktop", .interfaces = &.{&chooser}, .ctx = &p },
        .{ .path = "/org/freedesktop/FileManager1", .interfaces = &.{&manager}, .ctx = &p },
    };
    const server: bus.Server = .{ .objects = &.{ &objects[0], &objects[1] } };
    for (names) |n| _ = bus.requestName(&p.conn, n, bus.name_flags.do_not_queue);

    var last = sys.monoNs();
    while (true) {
        while (try p.conn.next()) |m| {
            if (m.kind != .call) continue;
            last = sys.monoNs();
            if (m.is(request_interface, "Close")) {
                if (p.forget(m.path)) p.conn.replyEmpty(&m) else p.conn.fail(&m, bus.errors.unknown_object, "it is closed already");
                continue;
            }
            if (!server.handle(&p.conn, &m)) p.conn.fail(&m, bus.errors.unknown_object, "no such object");
        }
        try p.conn.flush();
        // Windows that have ended.
        var status: i32 = 0;
        while (true) {
            const rc = linux.wait4(-1, &status, linux.W.NOHANG, null);
            if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        }
        var fds: [most + 1]linux.pollfd = undefined;
        fds[0] = p.conn.pollfd();
        var n: usize = 1;
        var which: [most]usize = undefined;
        for (&p.slots, 0..) |*s, i| if (s.*) |x| {
            fds[n] = .{ .fd = x.out, .events = linux.POLL.IN, .revents = 0 };
            which[n - 1] = i;
            n += 1;
        };
        const now = sys.monoNs();
        if (n == 1 and now -| last >= rest) return;
        try sys.poll(fds[0..n], if (n > 1) null else rest - (now -| last));
        try p.conn.pump(fds[0].revents);
        for (fds[1..n], which[0 .. n - 1]) |f, i| {
            if (f.revents == 0) continue;
            const s = &p.slots[i].?;
            const a = s.arena.allocator();
            const ended = while (true) {
                s.got.ensureUnusedCapacity(a, 4096) catch break true;
                const got = sys.read(f.fd, s.got.unusedCapacitySlice()) catch |err| break err != error.WouldBlock;
                if (got == 0) break true;
                s.got.items.len += got;
            };
            if (ended) {
                p.finish(&p.slots[i]);
                last = sys.monoNs();
            }
        }
    }
}
