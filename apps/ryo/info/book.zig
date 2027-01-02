//! All the pages. They are read on a thread of their own, for some answers take long: a battery's, the Bluetooth service's.
//! The window asks for a page (`want`) and takes what is finished (`take`); what it shows stays until the new one is there.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const things = @import("things.zig");
const graphics = @import("graphics.zig");
const system = @import("system.zig");
const ids_mod = @import("ids.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Page = things.Page;
const Readings = things.Readings;
const line = frame.shared.line_words;

/// A page as it was read.
const Read = struct {
    page: Page,
    arena: std.heap.ArenaAllocator,
    things: []const things.Thing,
};

pub const Book = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    /// A made-up computer's, in a test.
    root: []const u8 = "",
    /// What its graphics cards can do.
    able: []const graphics.Able = &.{},
    pages: std.EnumArray(Page, ?Read) = .initFill(null),
    done: zui.os.sync.Queue(Read, 32) = .{},
    wanted: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),
    bell: zui.os.sync.Bell = undefined,
    thread: ?std.Thread = null,

    pub fn start(b: *Book) !void {
        b.bell = try .open();
        errdefer b.bell.close();
        try b.done.openWake();
        errdefer b.done.closeWake();
        b.thread = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{b});
    }
    pub fn deinit(b: *Book) void {
        if (b.thread) |t| {
            b.stop.store(true, .release);
            b.bell.ring();
            t.join();
            while (b.done.pop()) |r| r.arena.deinit();
            b.done.closeWake();
            b.bell.close();
        }
        for (std.enums.values(Page)) |p| if (b.pages.get(p)) |r| r.arena.deinit();
    }

    pub fn of(b: *const Book, p: Page) ?[]const things.Thing {
        return if (b.pages.get(p)) |r| r.things else null;
    }
    pub fn want(b: *Book, pages: []const Page) void {
        var bits: u32 = 0;
        for (pages) |p| bits |= @as(u32, 1) << @backingInt(p);
        _ = b.wanted.fetchOr(bits, .acq_rel);
        b.bell.ring();
    }
    pub fn wantAll(b: *Book) void {
        b.want(std.enums.values(Page));
    }
    /// True: something is new.
    pub fn take(b: *Book) bool {
        b.done.drainWake();
        var any = false;
        while (b.done.pop()) |r| {
            b.put(r);
            any = true;
        }
        return any;
    }
    fn put(b: *Book, r: Read) void {
        if (b.pages.get(r.page)) |old| old.arena.deinit();
        b.pages.set(r.page, r);
    }
    /// At once, here: for a test, and for who only wants the text.
    pub fn readAll(b: *Book) void {
        var w: Worker = .init(b);
        defer w.deinit();
        for (std.enums.values(Page)) |p| if (w.read(p)) |r| b.put(r);
    }

    /// What the cards can do, asked here. Only for who ends right after: the driver stays in this program.
    pub fn askCards(b: *Book, a: std.mem.Allocator) !void {
        var out: std.Io.Writer.Allocating = .init(a);
        try @import("vulkan.zig").write(&out.writer, a);
        b.able = try cardsIn(a, out.written());
    }

    fn run(b: *Book) void {
        var w: Worker = .init(b);
        defer w.deinit();
        w.work();
    }
};

const Worker = struct {
    b: *Book,
    ids: ids_mod.Ids,
    bus: frame.shared.bus.Bus,
    /// What the graphics cards can do: asked once.
    able: []const graphics.Able = &.{},
    words: std.heap.ArenaAllocator,
    job: frame.Job = .{},
    asked: bool = false,

    fn init(b: *Book) Worker {
        return .{
            .b = b,
            .ids = .{ .arena = .init(b.gpa), .root = b.root },
            .bus = .{ .gpa = b.gpa, .env = b.env, .which = .system, .stop = &b.stop },
            .words = .init(b.gpa),
        };
    }
    fn deinit(w: *Worker) void {
        w.ids.arena.deinit();
        w.bus.close();
        w.words.deinit();
        w.job.deinit(w.b.gpa);
    }
    fn work(w: *Worker) void {
        const b = w.b;
        while (!b.stop.load(.acquire)) {
            const bits = b.wanted.swap(0, .acq_rel);
            for (std.enums.values(Page)) |p| {
                if (bits >> @backingInt(p) & 1 == 0) continue;
                if (b.stop.load(.acquire)) return;
                w.hand(p);
            }
            w.ids.forget();
            if (bits & @as(u32, 1) << @backingInt(Page.graphics) != 0 and !w.asked) {
                w.asked = true;
                _ = w.job.start(b.env, &.{ "/proc/self/exe", "--cards" }, "");
            }
            var fds = [2]linux.pollfd{ .{ .fd = b.bell.fd, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = w.job.fd, .events = linux.POLL.IN, .revents = 0 } };
            sys.poll(&fds, null) catch {};
            _ = b.bell.take();
            if (w.job.step(b.gpa)) |good| {
                if (good) w.hear(w.job.said.items) catch {};
                w.job.said.clearAndFree(b.gpa);
                if (w.able.len > 0) w.hand(.graphics);
            }
        }
    }
    fn hand(w: *Worker, p: Page) void {
        const r = w.read(p) orelse return;
        if (!w.b.done.push(r)) r.arena.deinit();
    }
    fn hear(w: *Worker, said: []const u8) !void {
        w.able = try cardsIn(w.words.allocator(), said);
    }
    fn read(w: *Worker, p: Page) ?Read {
        const b = w.b;
        // It moves with its own state in it: nothing may point to it but through what is given back.
        var arena: std.heap.ArenaAllocator = .init(b.gpa);
        const r: Readings = .{ .a = arena.allocator(), .root = b.root };
        const list: []const things.Thing = switch (p) {
            .overview => blk: {
                const n = system.name(r);
                const one = r.a.alloc(things.Thing, 1) catch break :blk &.{};
                one[0] = .{ .name = n.system, .sign = .chip, .right = r.say("{s}, started {s}", .{ n.kind, system.ago(r, n.up) }) };
                break :blk one;
            },
            .processor => @import("processor.zig").read(r),
            .memory => @import("memory.zig").read(r),
            .graphics => graphics.read(r, &w.ids, if (b.able.len > 0) b.able else w.able),
            .displays => @import("displays.zig").read(r),
            .disks => @import("disks.zig").read(r),
            .usb => @import("usb.zig").read(r, &w.ids),
            .network => @import("network.zig").read(r, &w.ids),
            .bluetooth => @import("bluetooth.zig").read(r, if (b.root.len == 0) &w.bus else null),
            .sound => @import("sound.zig").read(r),
            .power => @import("power.zig").read(r),
            .system => system.read(r, desktop(b.env)),
            .drivers => @import("drivers.zig").read(r, &w.ids),
        };
        return .{ .page = p, .arena = arena, .things = list };
    }
};
fn cardsIn(a: std.mem.Allocator, said: []const u8) ![]const graphics.Able {
    var out: std.ArrayList(graphics.Able) = .empty;
    // Its words stay where they are, in here.
    var rest = try a.dupe(u8, said);
    while (std.mem.findScalar(u8, rest, '\n')) |i| : (rest = rest[i + 1 ..]) switch (line.read(graphics.Said, rest[0..i]) catch continue) {
        .card => |c| try out.append(a, c),
        .done => {},
    };
    return out.items;
}
/// "ubuntu:GNOME": the last one is what it is.
fn desktop(env: sys.Environ) []const u8 {
    const all = env.get("XDG_CURRENT_DESKTOP") orelse return "";
    return all[if (std.mem.findScalarLast(u8, all, ':')) |i| i + 1 else 0..];
}

/// Tells when something is plugged in or taken out: udev says so to everybody, once it is ready.
pub const Plugged = struct {
    fd: sys.fd_t = -1,

    pub fn open() Plugged {
        const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.NETLINK.KOBJECT_UEVENT)) catch return .{});
        const address: linux.sockaddr.nl = .{ .pid = 0, .groups = 2 };
        _ = sys.check(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.nl))) catch {
            sys.close(fd);
            return .{};
        };
        return .{ .fd = fd };
    }
    pub fn close(p: *Plugged) void {
        if (p.fd >= 0) sys.close(p.fd);
    }
    /// Takes all that was said. What it was doesn't matter: what is shown is read again.
    pub fn take(p: *Plugged) void {
        var buf: [8192]u8 = undefined;
        while (linux.errno(linux.recvfrom(p.fd, &buf, buf.len, 0, null, null)) == .SUCCESS) {}
    }
};

/// Everything, as text for whoever can help. What tells this computer from every other is left out.
pub fn report(b: *const Book, w: *std.Io.Writer) !void {
    for (std.enums.values(Page)) |p| {
        const list = b.of(p) orelse continue;
        if (list.len == 0) continue;
        if (p == .overview) {
            try w.print("{s}\n{s}\n", .{ list[0].name, list[0].right });
            continue;
        }
        try w.print("\n{s}\n", .{p.words()});
        for (list) |t| {
            try w.splatByteAll(' ', 2 + 2 * @as(usize, t.depth));
            try w.print("{s}{s}{s}{s}\n", .{ t.name, if (t.right.len > 0) " (" else "", t.right, if (t.right.len > 0) ")" else "" });
            for (t.facts) |f| if (!f.private) {
                try w.splatByteAll(' ', 4 + 2 * @as(usize, t.depth));
                try w.print("{s}: {s}\n", .{ f.what, f.is });
            };
        }
    }
}
