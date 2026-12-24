//! Messages of apps in a Flatpak: they leave them at the portal (`org.freedesktop.portal.Notification`),
//! and the portal gives them to us. It says which app it is.

const std = @import("std");
const zui = @import("zui");
const notify = @import("notify.zig");
const words = @import("notify_words.zig");
const pictures = @import("notify_pictures.zig");
const Bus = @import("notify_bus.zig").Bus;
const bus_mod = @import("notify_bus.zig");
const Note = notify.Note;
const dbus = zui.dbus;
const wire = dbus.wire;
const bus = dbus.bus;
const eql = std.mem.eql;

pub const name = "org.freedesktop.impl.portal.desktop.ryo";
pub const path = "/org/freedesktop/portal/desktop";
const its = "org.freedesktop.impl.portal.Notification";

/// Whose it is, and what they call it.
pub const Place = struct { app: []const u8, id: []const u8 };

pub const interface: dbus.Interface = .{
    .name = its,
    .methods = &.{
        .{ .name = "AddNotification", .in = "ssa{sv}", .handler = add },
        .{ .name = "RemoveNotification", .in = "ss", .handler = remove },
    },
    .signals = &.{.{ .name = "ActionInvoked", .args = "sssav" }},
    .properties = &.{ .{ .name = "SupportedOptions", .signature = "a{sv}" }, .{ .name = "version", .signature = "u" } },
    .get = property,
};

fn property(_: *anyopaque, index: usize, w: *wire.Writer) void {
    if (index == 0) {
        const a = w.beginArray(8);
        w.endArray(a);
        // With 1 the portal gives us pictures as bytes, not as open files.
    } else w.uint32(1);
}

fn find(s: *Bus, app: []const u8, id: []const u8) ?*Note {
    for (s.app.notes.all.items) |n| if (n.portal) |p| if (eql(u8, p.app, app) and eql(u8, p.id, id)) return n;
    return null;
}

fn remove(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const s: *Bus = @ptrCast(@alignCast(ctx));
    const app = try call.args.string();
    if (find(s, app, try call.args.string())) |n| s.app.notes.remove(s.app, n, .closed);
    call.ok();
}

fn add(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const s: *Bus = @ptrCast(@alignCast(ctx));
    // They all come from the portal: who sends too much is one of the apps.
    const app = try call.args.string();
    const id = try call.args.string();
    if (app.len > 200 or id.len > 300) return error.BadMessage;
    if (!s.may(if (app.len > 0) app else call.message.sender)) return call.fail(bus.errors.failed, "too many messages");
    const n = Note.make(s.gpa) catch return call.fail(bus.errors.failed, "no memory");
    read(s, n, &call.args, app, id) catch |err| {
        n.destroy(s.gpa);
        return switch (err) {
            error.OutOfMemory => call.fail(bus.errors.failed, "no memory"),
            else => |e| e,
        };
    };
    call.ok();
    s.finish(.{ .note = n, .number = 0, .said = n.said, .hint = n.said }, null);
}

fn read(s: *Bus, n: *Note, r: *wire.Reader, app: []const u8, id: []const u8) !void {
    const a = n.arena.allocator();
    n.portal = .{ .app = try a.dupe(u8, app), .id = try a.dupe(u8, id) };
    n.said = try words.plain(a, app, 200);
    n.title = try words.bold(a, "");
    var marked = false;
    var act: notify.Action = .{ .key = "" };
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const key = try r.string();
        const sig = try r.variant();
        if (eql(u8, sig, "s")) {
            const v = try r.string();
            if (eql(u8, key, "title")) n.title = try words.bold(a, try words.plain(a, v, bus_mod.most_title)) else if (eql(u8, key, "markup-body")) {
                n.body = try words.read(a, v, bus_mod.most_body);
                marked = true;
            } else if (eql(u8, key, "body") and !marked) {
                n.body = try words.shown(a, v, bus_mod.most_body);
            } else if (eql(u8, key, "priority")) {
                n.urgency = if (eql(u8, v, "urgent")) .critical else if (eql(u8, v, "low")) .low else .normal;
            } else if (eql(u8, key, "default-action") and v.len <= 256) act.key = try a.dupe(u8, v) else if (eql(u8, key, "default-action-target")) act.target = .{ .words = try a.dupe(u8, v[0..@min(v.len, 2000)]) } else if (eql(u8, key, "icon")) try picture(s, n, "", v);
        } else if (eql(u8, key, "default-action-target")) {
            act.target = try target(a, r, sig) orelse .none;
            // It can't be asked for as it should be; then the app only comes to the front.
            if (act.target == .none) act.key = "";
        } else if (eql(u8, key, "icon") and eql(u8, sig, "(sv)")) {
            try r.alignTo(8);
            const kind = try r.string();
            const inner = try r.variant();
            if (eql(u8, inner, "ay") and eql(u8, kind, "bytes")) {
                const last = try r.arrayEnd(1);
                n.picture = pixels(s, a, r.data[r.pos..last]);
                r.pos = last;
            } else if (eql(u8, inner, "as") and eql(u8, kind, "themed")) {
                const last = try r.arrayEnd(4);
                while (r.pos < last) try picture(s, n, "", try r.string());
            } else try r.skip(inner);
        } else if (eql(u8, key, "buttons") and eql(u8, sig, "aa{sv}")) {
            n.actions = try buttons(a, r);
        } else if (eql(u8, key, "display-hint") and eql(u8, sig, "as")) {
            const last = try r.arrayEnd(4);
            while (r.pos < last) {
                const h = try r.string();
                if (eql(u8, h, "transient")) n.transient = true else if (eql(u8, h, "tray")) n.listed = true else if (eql(u8, h, "persistent")) n.resident = true;
            }
        } else try r.skip(sig);
    }
    if (act.key.len > 0) n.default = act;
    n.at = @intCast(zui.os.sys.wallNs() / std.time.ns_per_s);
    n.id = if (find(s, app, id)) |q| q.id else s.app.notes.newId();
}

/// The first of the names it gives.
fn picture(_: *Bus, n: *Note, _: []const u8, file: []const u8) !void {
    if (n.picture_file.len == 0 and file.len > 0 and file.len <= 1000) n.picture_file = try n.arena.allocator().dupe(u8, file);
}
fn pixels(s: *Bus, a: std.mem.Allocator, data: []const u8) ?zui.draw.canvas.Image {
    // The portal takes none larger.
    if (data.len > 4 << 20) return null;
    const px = s.app.pixels(notify.picture_size);
    const out = a.alloc(u32, px * px) catch return null;
    if (!pictures.decodeSmall(s.gpa, data, px, out)) return null;
    return .{ .pixels = out, .width = px, .height = px, .id = pictures.newId() };
}

fn buttons(a: std.mem.Allocator, r: *wire.Reader) ![]const notify.Action {
    var list: std.ArrayList(notify.Action) = .empty;
    const end = try r.arrayEnd(4);
    while (r.pos < end) {
        var act: notify.Action = .{ .key = "" };
        var good = true;
        const last = try r.arrayEnd(8);
        while (r.pos < last) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (eql(u8, key, "target")) {
                act.target = try target(a, r, sig) orelse none: {
                    good = false;
                    break :none .none;
                };
            } else if (eql(u8, sig, "s")) {
                const v = try r.string();
                if (eql(u8, key, "label")) act.label = try words.plain(a, v, 60) else if (eql(u8, key, "action") and v.len <= 256) act.key = try a.dupe(u8, v);
            } else try r.skip(sig);
        }
        if (good and act.key.len > 0 and act.label.len > 0 and list.items.len < notify.most_actions) try list.append(a, act);
    }
    return list.items;
}

/// Reads what an action is to be called with. Null: something that isn't one word or number.
fn target(a: std.mem.Allocator, r: *wire.Reader, sig: []const u8) !?notify.Target {
    if (sig.len == 1) switch (sig[0]) {
        's' => {
            const v = try r.string();
            if (v.len > 2000) return null;
            return .{ .words = try a.dupe(u8, v) };
        },
        'b' => return .{ .number = .{ .sig = 'b', .bits = @intFromBool(try r.boolean()) } },
        'i' => return .{ .number = .{ .sig = 'i', .bits = @as(u32, @bitCast(try r.int32())) } },
        'u' => return .{ .number = .{ .sig = 'u', .bits = try r.uint32() } },
        'x' => return .{ .number = .{ .sig = 'x', .bits = @bitCast(try r.int64()) } },
        't' => return .{ .number = .{ .sig = 't', .bits = try r.uint64() } },
        else => {},
    };
    try r.skip(sig);
    return null;
}
fn write(w: *wire.Writer, t: notify.Target) void {
    switch (t) {
        .none => {},
        .words => |v| {
            w.variant("s");
            w.string(v);
        },
        .number => |n| {
            w.variant(&.{n.sig});
            switch (n.sig) {
                'b' => w.boolean(n.bits != 0),
                'i' => w.int32(@bitCast(@as(u32, @truncate(n.bits)))),
                'u' => w.uint32(@truncate(n.bits)),
                'x' => w.int64(@bitCast(n.bits)),
                else => w.uint64(n.bits),
            }
        },
    }
}
fn platform(w: *wire.Writer, token: ?[]const u8) void {
    const d = w.beginArray(8);
    if (token) |t| w.entry("activation-token", "s", t);
    w.endArray(d);
}

/// Something of it was pressed. What an app does itself, it is asked for directly; the rest the portal
/// tells it.
pub fn invoke(c: *dbus.Conn, p: Place, act: notify.Action, token: ?[]const u8) void {
    var b: [300]u8 = undefined;
    if (std.mem.startsWith(u8, act.key, "app.")) if (objectOf(&b, p.app)) |at| {
        var serial: u32 = 0;
        var w = c.beginCall(p.app, at, "org.freedesktop.Application", "ActivateAction", "sava{sv}", &serial);
        w.string(act.key["app.".len..]);
        const a = w.beginArray(1);
        write(&w, act.target);
        w.endArray(a);
        platform(&w, token);
        _ = c.send(&w);
        return;
    };
    var w = c.signalTo(null, path, its, "ActionInvoked", "sssav");
    w.string(p.app);
    w.string(p.id);
    w.string(act.key);
    const a = w.beginArray(1);
    write(&w, act.target);
    w.variant("a{sv}");
    platform(&w, token);
    w.endArray(a);
    _ = c.send(&w);
}

/// Where an app is on the bus by its name: "org.a-b.C" is at /org/a_b/C. Null: it can't have a name there.
fn objectOf(b: *[300]u8, app: []const u8) ?[]const u8 {
    if (app.len + 1 > b.len) return null;
    b[0] = '/';
    for (app, b[1..][0..app.len]) |c, *o| o.* = switch (c) {
        '.' => '/',
        '-' => '_',
        else => c,
    };
    const all = b[0 .. app.len + 1];
    return if (wire.validPath(all) and std.mem.findScalar(u8, app, '.') != null) all else null;
}
