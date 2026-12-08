//! Talking to Hyprland over its two Unix sockets, in $XDG_RUNTIME_DIR/hypr/<signature>/:
//! `.socket.sock` answers one request per connection (what hyprctl uses), and `.socket2.sock`
//! streams events as text lines, `name>>data`.

const std = @import("std");
const sys = @import("sys.zig");
const linux = sys.linux;

pub const max_workspaces = 10;

/// What the panel shows of Hyprland's workspaces: which exist (have windows or are open)
/// and which one is active. Only ids 1 to 10, the ones the keyboard reaches.
pub const Workspaces = struct {
    active: u8 = 1,
    open: [max_workspaces + 1]bool = @splat(false),
    /// Set when Hyprland reloaded its config (`configreloaded`); the reader clears it.
    reloaded: bool = false,

    /// Applies one event line (without its newline). True when something changed.
    pub fn apply(w: *Workspaces, line: []const u8) bool {
        const split = std.mem.indexOf(u8, line, ">>") orelse return false;
        const name = line[0..split];
        const data = line[split + 2 ..];
        if (std.mem.eql(u8, name, "configreloaded")) {
            w.reloaded = true;
            return false;
        }
        if (std.mem.eql(u8, name, "workspacev2")) {
            const id = leadingId(data) orelse return false;
            if (w.active == id) return false;
            w.active = id;
            w.open[id] = true;
            return true;
        }
        if (std.mem.eql(u8, name, "createworkspacev2")) {
            const id = leadingId(data) orelse return false;
            if (w.open[id]) return false;
            w.open[id] = true;
            return true;
        }
        if (std.mem.eql(u8, name, "destroyworkspacev2")) {
            const id = leadingId(data) orelse return false;
            if (!w.open[id]) return false;
            w.open[id] = false;
            return true;
        }
        return false;
    }

    /// Reads hyprctl's plain `workspaces` answer: "workspace 3 (3) on monitor X:" lines
    /// (before Hyprland 0.57: "workspace ID 3 (3) ...").
    pub fn readList(w: *Workspaces, answer: []const u8) void {
        w.open = @splat(false);
        var lines = std.mem.splitScalar(u8, answer, '\n');
        while (lines.next()) |line| {
            if (workspaceLine(line)) |id| w.open[id] = true;
        }
    }

    /// Reads the `activeworkspace` answer.
    pub fn readActive(w: *Workspaces, answer: []const u8) void {
        if (workspaceLine(answer)) |id| {
            w.active = id;
            w.open[id] = true;
        }
    }

    /// How many numbers the panel shows: at least 6, more when a higher one is open.
    pub fn shown(w: *const Workspaces) u8 {
        var n: u8 = 6;
        for (w.open, 0..) |open, id| if (open and id > n) {
            n = @intCast(id);
        };
        if (w.active > n) n = w.active;
        return n;
    }
};

/// "3,name" -> 3, when it is one of the keyboard's 1 to 10.
fn leadingId(data: []const u8) ?u8 {
    const end = std.mem.indexOfScalar(u8, data, ',') orelse data.len;
    const id = std.fmt.parseInt(u8, data[0..end], 10) catch return null;
    return if (id >= 1 and id <= max_workspaces) id else null;
}

/// The id of a "workspace 3 (3) on monitor ..." line, or null for any other line.
fn workspaceLine(line: []const u8) ?u8 {
    if (!std.mem.startsWith(u8, line, "workspace ")) return null;
    var rest = line["workspace ".len..];
    if (std.mem.startsWith(u8, rest, "ID ")) rest = rest[3..];
    var end: usize = 0;
    while (end < rest.len and rest[end] >= '0' and rest[end] <= '9') end += 1;
    const id = std.fmt.parseInt(u8, rest[0..end], 10) catch return null;
    return if (id >= 1 and id <= max_workspaces) id else null;
}

/// The socket path for `name`, or null outside Hyprland.
fn socketPath(name: []const u8) ?sys.Path {
    const runtime = sys.getenv("XDG_RUNTIME_DIR") orelse return null;
    const signature = sys.getenv("HYPRLAND_INSTANCE_SIGNATURE") orelse return null;
    return sys.Path.join(&.{ runtime, "hypr", signature, name }) catch null;
}

fn connectTo(name: []const u8) ?sys.fd_t {
    const path = socketPath(name) orelse return null;
    const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)) catch return null);
    const addr = sys.unixAddress(path.slice()) catch {
        sys.close(fd);
        return null;
    };
    _ = sys.check(linux.connect(fd, &addr, @sizeOf(linux.sockaddr.un))) catch {
        sys.close(fd);
        return null;
    };
    return fd;
}

/// Sends one request on `.socket.sock` and reads the whole answer into `out`.
/// Blocks for at most a second; Hyprland answers in well under that.
pub fn request(command: []const u8, out: []u8) ?[]const u8 {
    const fd = connectTo(".socket.sock") orelse return null;
    defer sys.close(fd);
    sys.setTimeout(fd, .read, std.time.ns_per_s) catch {};
    sys.setTimeout(fd, .write, std.time.ns_per_s) catch {};
    sys.writeAll(fd, command) catch return null;
    var len: usize = 0;
    while (len < out.len) {
        const got = sys.read(fd, out[len..]) catch return null;
        if (got == 0) break;
        len += got;
    }
    return out[0..len];
}

/// The event stream. Lines come in pieces; `feed` keeps the unfinished tail.
pub const Events = struct {
    fd: sys.fd_t,
    buf: [8192]u8 = undefined,
    len: usize = 0,

    pub fn open() ?Events {
        const fd = connectTo(".socket2.sock") orelse return null;
        sys.setNonblocking(fd, true) catch {
            sys.close(fd);
            return null;
        };
        return .{ .fd = fd };
    }

    pub fn close(e: *Events) void {
        sys.close(e.fd);
    }

    /// Reads what is waiting and hands each whole line to `w`. True when the workspaces
    /// changed. error.Closed when Hyprland went away.
    pub fn pump(e: *Events, w: *Workspaces) error{Closed}!bool {
        var changed = false;
        while (true) {
            if (e.len == e.buf.len) e.len = 0; // a line longer than the buffer: drop it
            const got = sys.read(e.fd, e.buf[e.len..]) catch |err| switch (err) {
                error.WouldBlock => break,
                error.Interrupted => continue,
                else => return error.Closed,
            };
            if (got == 0) return error.Closed;
            e.len += got;
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, e.buf[0..e.len], start, '\n')) |nl| {
                if (w.apply(e.buf[start..nl])) changed = true;
                start = nl + 1;
            }
            std.mem.copyForwards(u8, e.buf[0 .. e.len - start], e.buf[start..e.len]);
            e.len -= start;
        }
        return changed;
    }
};

test "workspace events move the active one and open and close others" {
    var w: Workspaces = .{};
    try std.testing.expect(w.apply("workspacev2>>3,3"));
    try std.testing.expectEqual(@as(u8, 3), w.active);
    try std.testing.expect(!w.apply("workspacev2>>3,3"));
    try std.testing.expect(w.apply("createworkspacev2>>7,7"));
    try std.testing.expectEqual(@as(u8, 7), w.shown());
    try std.testing.expect(w.apply("destroyworkspacev2>>7,7"));
    try std.testing.expectEqual(@as(u8, 6), w.shown());
    // Special and named workspaces (negative or out of range ids) are not the panel's.
    try std.testing.expect(!w.apply("workspacev2>>-98,special:magic"));
    try std.testing.expect(!w.apply("activewindow>>kitty,~"));
    try std.testing.expect(!w.apply("garbage"));
    try std.testing.expect(!w.reloaded);
    _ = w.apply("configreloaded>>");
    try std.testing.expect(w.reloaded);
}

test "hyprctl answers are read for ids" {
    var w: Workspaces = .{};
    w.readList("workspace 1 (1) on monitor DP-1:\n\tmonitorID: 0\n\tlastwindowtitle: workspace 9 notes\n\nworkspace 4 (4) on monitor DP-1:\n");
    try std.testing.expect(!w.open[9]);
    try std.testing.expect(w.open[1] and w.open[4] and !w.open[2]);
    w.readActive("workspace 4 (4) on monitor DP-1:\n");
    try std.testing.expectEqual(@as(u8, 4), w.active);
    w.readActive("workspace ID 2 (2) on monitor DP-1:\n");
    try std.testing.expectEqual(@as(u8, 2), w.active);
    w.readActive("workspace 4 (4) on monitor DP-1:\n");
    try std.testing.expectEqual(@as(u8, 4), w.active);
}

/// A window, as `j/clients` lists it (only what the shell uses).
pub const Client = struct {
    address: []const u8 = "",
    class: []const u8 = "",
    /// The class the window first had (an app may change it later).
    initialClass: []const u8 = "",
    workspace: struct { id: i64 = 0 } = .{},
};

/// Hyprland's windows, parsed into `arena`. Null if Hyprland didn't answer or the answer was
/// cut off.
pub fn clients(arena: std.mem.Allocator) ?[]Client {
    const buf = arena.alloc(u8, 1024 * 1024) catch return null;
    const text = request("j/clients", buf) orelse return null;
    if (text.len == buf.len) return null;
    return parseClients(arena, text);
}

fn parseClients(arena: std.mem.Allocator, text: []const u8) ?[]Client {
    return std.json.parseFromSliceLeaky([]Client, arena, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch null;
}

/// The focused window's address ("0x55d0..."), copied into `out`.
pub fn activeAddress(out: []u8) ?[]const u8 {
    var buf: [16 * 1024]u8 = undefined;
    const text = request("j/activewindow", &buf) orelse return null;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const c = std.json.parseFromSliceLeaky(Client, arena.allocator(), text, .{ .ignore_unknown_fields = true }) catch return null;
    if (!validAddress(c.address) or c.address.len > out.len) return null;
    @memcpy(out[0..c.address.len], c.address);
    return out[0..c.address.len];
}

/// "0x" and hex digits only, so it can go into a Lua string unescaped.
pub fn validAddress(a: []const u8) bool {
    if (a.len < 3 or a.len > 20 or !std.mem.startsWith(u8, a, "0x")) return false;
    for (a[2..]) |ch| if (!std.ascii.isHex(ch)) return false;
    return true;
}

/// Moves a window to a workspace ("3" or "special:name") without following it.
pub fn moveWindow(address: []const u8, workspace: []const u8, quote: bool) void {
    if (!validAddress(address)) return;
    var cmd: [192]u8 = undefined;
    const text = (if (quote)
        std.fmt.bufPrint(&cmd, "dispatch hl.dsp.window.move({{ workspace = \"{s}\", follow = false, window = \"address:{s}\" }})", .{ workspace, address })
    else
        std.fmt.bufPrint(&cmd, "dispatch hl.dsp.window.move({{ workspace = {s}, follow = false, window = \"address:{s}\" }})", .{ workspace, address })) catch return;
    var answer: [64]u8 = undefined;
    _ = request(text, &answer);
}

pub fn focusWindow(address: []const u8) void {
    if (!validAddress(address)) return;
    var cmd: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&cmd, "dispatch hl.dsp.focus({{ window = \"address:{s}\" }})", .{address}) catch return;
    var answer: [64]u8 = undefined;
    _ = request(text, &answer);
}

test "clients keep the address, class, initial class and workspace id, nothing else" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\[{"address": "0x19f8d950", "mapped": true, "workspace": {"address": "1", "id": 1, "name": "1"}, "class": "tape"},
        \\ {"address": "0x19f65600", "workspace": {"id": -98, "name": "special:ryos-desktop"}, "class": "com.mitchellh.ghostty", "initialClass": "ghostty"}]
    ;
    const list = parseClients(arena.allocator(), text).?;
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("0x19f8d950", list[0].address);
    try std.testing.expectEqual(@as(i64, 1), list[0].workspace.id);
    try std.testing.expectEqual(@as(i64, -98), list[1].workspace.id);
    try std.testing.expectEqualStrings("", list[0].initialClass);
    try std.testing.expectEqualStrings("ghostty", list[1].initialClass);
    try std.testing.expect(validAddress("0x19f65600"));
    try std.testing.expect(!validAddress("0x19\"); os.exit()"));
}
