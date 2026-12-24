//! Apps that keep the screen on because they show a film, or the computer awake because they play music. Most say
//! it to the window program themselves; browsers, games and Flatpaks say it on the session bus, and it is passed on
//! from here. It counts until they take it back or leave the bus.

const std = @import("std");
const zui = @import("zui");
const Bus = @import("notify_bus.zig").Bus;
const portal = @import("notify_portal.zig");
const Name = @import("app.zig").Name;
const dbus = zui.dbus;
const wire = dbus.wire;
const bus = dbus.bus;
const eql = std.mem.eql;

pub const screen_name = "org.freedesktop.ScreenSaver";
pub const screen_paths = [_][]const u8{ "/org/freedesktop/ScreenSaver", "/ScreenSaver" };
pub const power_name = "org.freedesktop.PowerManagement";
pub const power_path = "/org/freedesktop/PowerManagement/Inhibit";
const its = "org.freedesktop.impl.portal.Inhibit";
const request = "org.freedesktop.impl.portal.Request";
const session = "org.freedesktop.impl.portal.Session";

pub const What = packed struct(u32) { screen: bool = false, computer: bool = false, _: u30 = 0 };

const Keeper = struct { number: u32, sender: Name, what: What, handle: std.ArrayList(u8) = .empty };

/// An app that wants to hear when the person is about to log out. Every GTK 4 app does.
const Listener = struct { sender: Name, handle: Name };
/// What they are told.
const State = enum(u32) { running = 1, asks_to_end = 2 };

pub const Awake = struct {
    all: std.ArrayList(Keeper) = .empty,
    listeners: std.ArrayList(Listener) = .empty,
    state: State = .running,
    /// What the window program was told last.
    told: What = .{},
    /// Somebody is there, says an app that has no better way to say it.
    stirred: bool = false,

    const most = 64;

    pub fn deinit(k: *Awake, gpa: std.mem.Allocator) void {
        k.clear(gpa);
        k.all.deinit(gpa);
        k.listeners.deinit(gpa);
    }
    pub fn clear(k: *Awake, gpa: std.mem.Allocator) void {
        for (k.all.items) |*q| q.handle.deinit(gpa);
        k.all.clearRetainingCapacity();
        k.listeners.clearRetainingCapacity();
    }

    /// Null: too many already.
    fn add(k: *Awake, s: *Bus, sender: []const u8, what: What, handle: []const u8) ?u32 {
        if (k.all.items.len == most) return null;
        var q: Keeper = .{ .number = s.nextNumber(), .sender = .of(sender), .what = what };
        // 0 means "none" to some.
        if (q.number == 0) q.number = s.nextNumber();
        q.handle.appendSlice(s.gpa, handle) catch return null;
        k.all.append(s.gpa, q) catch {
            q.handle.deinit(s.gpa);
            return null;
        };
        return q.number;
    }
    /// `number`: null for all of this sender.
    fn drop(k: *Awake, s: *Bus, sender: []const u8, number: ?u32) void {
        var i = k.all.items.len;
        while (i > 0) {
            i -= 1;
            const q = &k.all.items[i];
            if (!eql(u8, q.sender.slice(), sender) or (number != null and number.? != q.number)) continue;
            q.handle.deinit(s.gpa);
            _ = k.all.swapRemove(i);
        }
    }
    pub fn left(k: *Awake, s: *Bus, unique: []const u8) void {
        k.drop(s, unique, null);
        var i = k.listeners.items.len;
        while (i > 0) {
            i -= 1;
            if (eql(u8, k.listeners.items[i].sender.slice(), unique)) _ = k.listeners.swapRemove(i);
        }
    }

    /// The portal takes back what a Flatpak asked for: a call to an object that only lives so long. True: it was that.
    pub fn closes(k: *Awake, s: *Bus, m: *const wire.Message) bool {
        if (m.is(session, "Close")) {
            for (k.listeners.items, 0..) |*l, i| if (eql(u8, l.handle.slice(), m.path)) {
                if (!eql(u8, l.sender.slice(), m.sender)) return false;
                _ = k.listeners.swapRemove(i);
                if (m.wantsReply()) s.conn.replyEmpty(m);
                return true;
            };
            return false;
        }
        if (!m.is(request, "Close")) return false;
        for (k.all.items) |*q| if (q.handle.items.len > 0 and eql(u8, q.handle.items, m.path)) {
            if (!eql(u8, q.sender.slice(), m.sender)) return false;
            k.drop(s, m.sender, q.number);
            if (m.wantsReply()) s.conn.replyEmpty(m);
            return true;
        };
        return false;
    }

    /// Passes on what is different now.
    pub fn due(k: *Awake, s: *Bus) void {
        var now: What = .{};
        for (k.all.items) |q| now = @bitCast(@as(u32, @bitCast(now)) | @as(u32, @bitCast(q.what)));
        // Wanted for a moment: its clock starts again.
        if (k.stirred) s.app.desk.keepAwake(@bitCast(What{ .screen = true }));
        if (k.stirred or now != k.told) s.app.desk.keepAwake(@bitCast(now));
        k.stirred = false;
        k.told = now;
        const state: State = if (s.app.end.way != null) .asks_to_end else .running;
        if (state == k.state) return;
        k.state = state;
        for (k.listeners.items) |*l| k.tell(s, l);
    }
    fn tell(k: *Awake, s: *Bus, l: *const Listener) void {
        var w = s.conn.signalTo(l.sender.slice(), portal.path, its, "StateChanged", "oa{sv}");
        w.string(l.handle.slice());
        const a = w.beginArray(8);
        w.entry("screensaver-active", "b", false);
        w.entry("session-state", "u", @backingInt(k.state));
        w.endArray(a);
        _ = s.conn.send(&w);
    }
};

fn answer(s: *Bus, call: *bus.Call, what: What) wire.Error!void {
    _ = try call.args.string();
    _ = try call.args.string();
    const number = s.awake.add(s, call.message.sender, what, "") orelse return call.fail(bus.errors.failed, "too many");
    var w = call.reply("u");
    w.uint32(number);
    _ = call.send(&w);
}
fn of(ctx: *anyopaque) *Bus {
    return @ptrCast(@alignCast(ctx));
}
fn keepScreen(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    return answer(of(ctx), call, .{ .screen = true });
}
fn keepComputer(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    return answer(of(ctx), call, .{ .computer = true });
}
fn release(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const s = of(ctx);
    s.awake.drop(s, call.message.sender, try call.args.uint32());
    call.ok();
}
fn stir(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    of(ctx).awake.stirred = true;
    call.ok();
}
fn yesOrNo(call: *bus.Call, v: bool) void {
    var w = call.reply("b");
    w.boolean(v);
    _ = call.send(&w);
}
/// There is no picture before the screen that apps could ask about.
fn active(_: *anyopaque, call: *bus.Call) wire.Error!void {
    yesOrNo(call, false);
}
fn has(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    yesOrNo(call, of(ctx).awake.told != What{});
}

pub const screen: dbus.Interface = .{
    .name = screen_name,
    .methods = &.{
        .{ .name = "Inhibit", .in = "ss", .out = "u", .handler = keepScreen },
        .{ .name = "UnInhibit", .in = "u", .handler = release },
        .{ .name = "SimulateUserActivity", .handler = stir },
        .{ .name = "GetActive", .out = "b", .handler = active },
    },
};
pub const power: dbus.Interface = .{
    .name = "org.freedesktop.PowerManagement.Inhibit",
    .methods = &.{
        .{ .name = "Inhibit", .in = "ss", .out = "u", .handler = keepComputer },
        .{ .name = "UnInhibit", .in = "u", .handler = release },
        .{ .name = "HasInhibit", .out = "b", .handler = has },
    },
};
pub const for_portal: dbus.Interface = .{
    .name = its,
    .methods = &.{
        .{ .name = "Inhibit", .in = "ossua{sv}", .handler = flatpak },
        .{ .name = "CreateMonitor", .in = "ooss", .out = "u", .handler = listen },
        .{ .name = "QueryEndResponse", .in = "o", .handler = heardIt },
    },
    .signals = &.{.{ .name = "StateChanged", .args = "oa{sv}" }},
    .properties = &.{.{ .name = "version", .signature = "u" }},
    .get = version,
};
fn version(_: *anyopaque, _: usize, w: *wire.Writer) void {
    w.uint32(3);
}
fn listen(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const s = of(ctx);
    _ = try call.args.objectPath();
    const l: Listener = .{ .handle = .of(try call.args.objectPath()), .sender = .of(call.message.sender) };
    const k = &s.awake;
    const good = k.listeners.items.len < 200 and l.handle.len < l.handle.buf.len;
    if (good) k.listeners.append(s.gpa, l) catch return call.fail(bus.errors.failed, "no memory");
    var w = call.reply("u");
    // 2: it didn't work.
    w.uint32(if (good) 0 else 2);
    _ = call.send(&w);
    if (good) k.tell(s, &l);
}
/// They were told that the session may end, and are ready. Nobody waits for them: windows are asked to close, and
/// that is waited for (end.zig).
fn heardIt(_: *anyopaque, call: *bus.Call) wire.Error!void {
    call.ok();
}
fn flatpak(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const s = of(ctx);
    const handle = try call.args.objectPath();
    _ = try call.args.string();
    _ = try call.args.string();
    const flags = try call.args.uint32();
    // 4 is sleep, 8 a dark screen. The others are about logging out, which only the person does here.
    const what: What = .{ .screen = flags & 8 != 0, .computer = flags & 4 != 0 };
    if (what == What{}) return call.ok();
    if (handle.len > 1000 or s.awake.add(s, call.message.sender, what, handle) == null) return call.fail(bus.errors.failed, "too many");
    call.ok();
}
