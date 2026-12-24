//! The sound server: PipeWire, in the words of PulseAudio. What it says becomes `now`, and wishes go to it. It is
//! listened to all the time (that costs nothing while nothing changes); the microphone only while somebody looks.

const std = @import("std");
const zui = @import("zui");
const words_mod = @import("words.zig");
const Name = @import("line").Name;
const Kind = words_mod.Kind;
const sys = zui.os.sys;
const linux = std.os.linux;

const Ptr = *anyopaque;
const Text = ?[*:0]const u8;
const SampleSpec = extern struct { format: c_int, rate: u32, channels: u8 };
const ChannelMap = extern struct { channels: u8, map: [32]c_int };
const Volume = extern struct {
    channels: u8,
    values: [32]u32,

    fn loudest(v: *const Volume) u32 {
        var most: u32 = 0;
        for (v.values[0..@min(32, v.channels)]) |x| most = @max(most, x);
        return most;
    }
    /// As loud, with left and right as far apart as they are.
    fn at(v: *const Volume, hundredths: u16) Volume {
        const to: u64 = (@as(u64, hundredths) * 0x10000 + 50) / 100;
        const most: u64 = v.loudest();
        var out = v.*;
        for (out.values[0..@min(32, v.channels)]) |*x| x.* = @intCast(if (most == 0) to else (@as(u64, x.*) * to + most / 2) / most);
        return out;
    }
};
const Port = extern struct { name: Text, description: Text, priority: u32, available: c_int, group: Text, kind: u32 };
/// Of an output and of an input: they are laid out alike.
const Device = extern struct {
    name: Text,
    index: u32,
    description: Text,
    sample_spec: SampleSpec,
    channel_map: ChannelMap,
    owner_module: u32,
    volume: Volume,
    mute: c_int,
    /// Of an input: the output it only repeats.
    monitor: u32,
    monitor_name: Text,
    latency: u64,
    driver: Text,
    flags: c_int,
    proplist: ?Ptr,
    configured_latency: u64,
    base_volume: u32,
    state: c_int,
    n_volume_steps: u32,
    card: u32,
    n_ports: u32,
    ports: ?Ptr,
    active_port: ?*const Port,
    n_formats: u8,
    formats: ?Ptr,
};
const Stream = extern struct {
    index: u32,
    name: Text,
    owner_module: u32,
    client: u32,
    sink: u32,
    sample_spec: SampleSpec,
    channel_map: ChannelMap,
    volume: Volume,
    buffer_usec: u64,
    sink_usec: u64,
    resample_method: Text,
    driver: Text,
    mute: c_int,
    proplist: ?Ptr,
    corked: c_int,
    has_volume: c_int,
    volume_writable: c_int,
    format: ?Ptr,
};
const Server = extern struct {
    user_name: Text,
    host_name: Text,
    server_version: Text,
    server_name: Text,
    sample_spec: SampleSpec,
    default_sink: Text,
    default_source: Text,
    cookie: u32,
    channel_map: ChannelMap,
};
const BufferAttr = extern struct { maxlength: u32, tlength: u32, prebuf: u32, minreq: u32, fragsize: u32 };

comptime {
    // As a C compiler lays them out (gcc, x86-64 and arm64).
    std.debug.assert(@offsetOf(Device, "proplist") == 344 and @offsetOf(Device, "active_port") == 392 and @sizeOf(Device) == 416);
    std.debug.assert(@offsetOf(Stream, "proplist") == 344 and @offsetOf(Stream, "corked") == 352 and @sizeOf(Stream) == 376);
    std.debug.assert(@offsetOf(Server, "default_sink") == 48);
}

const Done = *const fn (Ptr, c_int, ?Ptr) callconv(.c) void;
const Poll = *const fn ([*]linux.pollfd, c_ulong, c_int, ?Ptr) callconv(.c) c_int;

const Api = struct {
    pa_mainloop_new: *const fn () callconv(.c) ?Ptr,
    pa_mainloop_free: *const fn (Ptr) callconv(.c) void,
    pa_mainloop_get_api: *const fn (Ptr) callconv(.c) Ptr,
    pa_mainloop_iterate: *const fn (Ptr, c_int, ?*c_int) callconv(.c) c_int,
    pa_mainloop_set_poll_func: *const fn (Ptr, Poll, ?Ptr) callconv(.c) void,
    pa_context_new: *const fn (Ptr, [*:0]const u8) callconv(.c) ?Ptr,
    pa_context_connect: *const fn (Ptr, Text, c_uint, ?Ptr) callconv(.c) c_int,
    pa_context_disconnect: *const fn (Ptr) callconv(.c) void,
    pa_context_unref: *const fn (Ptr) callconv(.c) void,
    pa_context_get_state: *const fn (Ptr) callconv(.c) c_int,
    pa_context_set_subscribe_callback: *const fn (Ptr, *const fn (Ptr, c_int, u32, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) void,
    pa_context_subscribe: *const fn (Ptr, c_int, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_get_server_info: *const fn (Ptr, *const fn (Ptr, ?*const Server, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) ?Ptr,
    pa_context_get_sink_info_list: *const fn (Ptr, *const fn (Ptr, ?*const Device, c_int, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) ?Ptr,
    pa_context_get_source_info_list: *const fn (Ptr, *const fn (Ptr, ?*const Device, c_int, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) ?Ptr,
    pa_context_get_sink_input_info_list: *const fn (Ptr, *const fn (Ptr, ?*const Stream, c_int, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_sink_volume_by_index: *const fn (Ptr, u32, *const Volume, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_source_volume_by_index: *const fn (Ptr, u32, *const Volume, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_sink_input_volume: *const fn (Ptr, u32, *const Volume, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_sink_mute_by_index: *const fn (Ptr, u32, c_int, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_source_mute_by_index: *const fn (Ptr, u32, c_int, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_sink_input_mute: *const fn (Ptr, u32, c_int, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_default_sink: *const fn (Ptr, [*:0]const u8, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_context_set_default_source: *const fn (Ptr, [*:0]const u8, ?Done, ?Ptr) callconv(.c) ?Ptr,
    pa_operation_unref: *const fn (Ptr) callconv(.c) void,
    pa_proplist_gets: *const fn (Ptr, [*:0]const u8) callconv(.c) Text,
    pa_stream_new: *const fn (Ptr, [*:0]const u8, *const SampleSpec, ?Ptr) callconv(.c) ?Ptr,
    pa_stream_set_read_callback: *const fn (Ptr, ?*const fn (Ptr, usize, ?Ptr) callconv(.c) void, ?Ptr) callconv(.c) void,
    pa_stream_connect_record: *const fn (Ptr, Text, *const BufferAttr, c_int) callconv(.c) c_int,
    pa_stream_peek: *const fn (Ptr, *?[*]const f32, *usize) callconv(.c) c_int,
    pa_stream_drop: *const fn (Ptr) callconv(.c) c_int,
    pa_stream_disconnect: *const fn (Ptr) callconv(.c) c_int,
    pa_stream_unref: *const fn (Ptr) callconv(.c) void,
};
const lib = zui.os.Library(Api, "libpulse.so.0");

const ready = 4;
const failed = 5;
/// If PipeWire is down, no second server is started.
const no_autospawn: c_uint = 1;
const float32le = 5;
/// Only the loudest of each piece; not moved to another device; a short way.
const peaks = 0x0800 | 0x0200 | 0x2000;
/// Outputs, inputs, what plays, and which devices are the usual ones.
const events = 0x0001 | 0x0002 | 0x0004 | 0x0080;
const nothing = std.math.maxInt(u32);
/// What takes over when there is no real device. It is silent.
const dummy = "auto_null";

const Known = struct { kind: Kind, index: u32, key: u64, name: Name, volume: Volume };
pub const Wish = struct {
    kind: Kind,
    /// Null: the device in use.
    key: ?u64,
    what: What,

    pub const What = union(enum) { volume: u16, muted: bool, choose };
};

/// More than anybody has.
const most_known = 64;
const Knowns = struct {
    all: [most_known]Known = undefined,
    count: usize = 0,
    fn add(k: *Knowns, one: Known) void {
        if (k.count == most_known) return;
        k.all[k.count] = one;
        k.count += 1;
    }
};

pub const Pulse = struct {
    /// How things are, and what goes up with each change of it.
    now: words_mod.State = .{},
    version: u32 = 0,
    /// Wishes since the start, and how many of them `now` has in it.
    sent: u32 = 0,
    heard: u32 = 0,
    /// Somebody looks: how loud the microphone is matters now.
    listening: bool = false,
    /// It, from 0 to 1, and what goes up with each piece of it.
    level: f32 = 0,
    levels: u32 = 0,

    /// Null: this computer has no library for it, and so no sound.
    api: ?*const Api = null,
    loop: ?Ptr = null,
    context: Ptr = undefined,
    began: bool = false,
    /// It has said how things are, since it was called.
    told: bool = false,
    /// When the server is looked for again. Asked less and less often.
    due: u64 = 0,
    pause: u64 = 1,
    /// Waited for as well.
    also: sys.fd_t = -1,

    /// What is there now, and what is being asked about.
    known: Knowns = .{},
    next: Knowns = .{},
    state: words_mod.State = .{},
    usual: [2]Name = .{ .{}, .{} },
    left: u8 = 0,
    stirred: bool = false,
    /// Not sent yet. A newer wish for the same thing takes the older one's place.
    wishes: [32]Wish = undefined,
    count: usize = 0,
    /// Those on their way, and what the count of them was.
    waiting: u32 = 0,
    taken: u32 = 0,
    ear: ?Ptr = null,
    ear_on: Name = .{},

    /// It keeps its address from the first `turn` on.
    pub fn init() Pulse {
        return .{ .api = lib.get() catch null };
    }
    pub fn deinit(p: *Pulse) void {
        if (p.loop != null) p.hangUp();
    }

    /// Gives back the count it has in it.
    pub fn wish(p: *Pulse, w: Wish) u32 {
        p.sent +%= 1;
        for (p.wishes[0..p.count]) |*o| if (o.kind == w.kind and std.meta.eql(o.key, w.key) and std.meta.activeTag(o.what) == std.meta.activeTag(w.what)) {
            o.* = w;
            return p.sent;
        };
        if (p.count < p.wishes.len) {
            p.wishes[p.count] = w;
            p.count += 1;
        }
        return p.sent;
    }

    /// Does what there is to do, then waits until the server says something, or `also` is readable.
    pub fn turn(p: *Pulse) void {
        const a = p.api orelse {
            p.unheard();
            return p.rest(null);
        };
        if (p.loop == null) {
            const now = sys.monoNs();
            if (now < p.due) {
                p.unheard();
                return p.rest(p.due);
            }
            p.due = now + p.pause * std.time.ns_per_s;
            p.pause = @min(30, p.pause * 2);
            if (!p.call()) return;
        }
        p.hear();
        if (p.stirred and p.left == 0 and p.waiting == 0) p.ask();
        p.listen();
        const iterated = a.pa_mainloop_iterate(p.loop.?, 1, null) >= 0;
        const is = if (iterated) a.pa_context_get_state(p.context) else failed;
        if (is >= failed) {
            p.hangUp();
            return p.forget();
        }
        if (is != ready or p.began) return;
        p.began = true;
        p.pause = 1;
        a.pa_context_set_subscribe_callback(p.context, onEvent, p);
        p.did(a.pa_context_subscribe(p.context, events, null, null));
        p.stirred = true;
    }

    fn rest(p: *Pulse, until: ?u64) void {
        var fds = [_]linux.pollfd{.{ .fd = p.also, .events = linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, if (until) |u| u -| sys.monoNs() else null) catch {};
    }

    fn call(p: *Pulse) bool {
        const a = p.api.?;
        const loop = a.pa_mainloop_new() orelse return false;
        a.pa_mainloop_set_poll_func(loop, pollBoth, p);
        p.context = a.pa_context_new(a.pa_mainloop_get_api(loop), "RyOS") orelse {
            a.pa_mainloop_free(loop);
            return false;
        };
        p.loop = loop;
        p.began = false;
        if (a.pa_context_connect(p.context, null, no_autospawn, null) >= 0) return true;
        p.hangUp();
        return false;
    }
    fn hangUp(p: *Pulse) void {
        const a = p.api.?;
        p.deaf();
        a.pa_context_disconnect(p.context);
        a.pa_context_unref(p.context);
        a.pa_mainloop_free(p.loop.?);
        p.loop = null;
    }

    /// The server is gone, and all that was there.
    fn forget(p: *Pulse) void {
        p.known.count = 0;
        p.left = 0;
        p.waiting = 0;
        p.stirred = false;
        p.level = 0;
        // Soon again, if it was there.
        if (p.began) p.due = sys.monoNs() + std.time.ns_per_s;
        p.began = false;
        p.told = false;
        const was = p.now.count;
        p.now = .{};
        if (was > 0) p.version +%= 1;
        p.unheard();
    }
    /// Nobody grants wishes now: they are over.
    fn unheard(p: *Pulse) void {
        p.count = 0;
        if (p.heard == p.sent) return;
        p.heard = p.sent;
        p.version +%= 1;
    }

    fn did(p: *Pulse, operation: ?Ptr) void {
        if (operation) |o| p.api.?.pa_operation_unref(o);
    }

    // ── asking ───────────────────────────────────────────────────────────────────────────────

    fn ask(p: *Pulse) void {
        const a = p.api.?;
        p.stirred = false;
        p.next.count = 0;
        p.state = .{};
        p.left = 4;
        // In this order: the answers come in it, and the list is made from it.
        for ([_]?Ptr{
            a.pa_context_get_server_info(p.context, onServer, p),
            a.pa_context_get_sink_info_list(p.context, onSink, p),
            a.pa_context_get_source_info_list(p.context, onSource, p),
            a.pa_context_get_sink_input_info_list(p.context, onStream, p),
        }) |o| if (o == null) p.answered() else p.did(o);
    }
    fn answered(p: *Pulse) void {
        p.left -|= 1;
        if (p.left > 0) return;
        p.known = p.next;
        p.told = true;
        p.now = p.state;
        p.heard = p.taken;
        p.version +%= 1;
    }

    fn of(data: ?Ptr) *Pulse {
        return @ptrCast(@alignCast(data.?));
    }
    fn span(w: Text) []const u8 {
        return if (w) |s| std.mem.span(s) else "";
    }
    fn prop(p: *Pulse, list: ?Ptr, name: [*:0]const u8) []const u8 {
        return span(p.api.?.pa_proplist_gets(list orelse return "", name));
    }

    fn onEvent(_: Ptr, _: c_int, _: u32, data: ?Ptr) callconv(.c) void {
        of(data).stirred = true;
    }
    fn onServer(_: Ptr, info: ?*const Server, data: ?Ptr) callconv(.c) void {
        const p = of(data);
        if (info) |i| p.usual = .{ .of(span(i.default_sink)), .of(span(i.default_source)) };
        p.answered();
    }
    fn onSink(_: Ptr, info: ?*const Device, end: c_int, data: ?Ptr) callconv(.c) void {
        of(data).device(.out, info, end);
    }
    fn onSource(_: Ptr, info: ?*const Device, end: c_int, data: ?Ptr) callconv(.c) void {
        of(data).device(.in, info, end);
    }
    fn device(p: *Pulse, kind: Kind, info: ?*const Device, end: c_int) void {
        if (end != 0) return p.answered();
        const d = info orelse return;
        const name = span(d.name);
        if (std.mem.eql(u8, name, dummy) or (kind == .in and d.monitor != nothing)) return;
        // What only repeats an output, however it is called.
        if (kind == .in and std.mem.eql(u8, p.prop(d.proplist, "device.class"), "monitor")) return;
        var words = words_mod.plain(span(d.description), p.prop(d.proplist, "device.profile.description"));
        // Built in, there are sockets instead of a name.
        if (std.mem.eql(u8, p.prop(d.proplist, "device.form_factor"), "internal")) if (d.active_port) |port| switch (port.kind) {
            2 => words = "Speakers",
            3 => words = "Headphones",
            4 => words = if (kind == .in) "Line in" else "Line out",
            1, 5 => if (kind == .in) {
                words = "Microphone";
            },
            else => {},
        };
        const shows: Name = .of(words);
        p.next.add(.{ .kind = kind, .index = d.index, .key = d.index, .name = .of(name), .volume = d.volume });
        p.state.add(.{ .kind = kind, .key = d.index, .name = shows, .volume = words_mod.percent(d.volume.loudest()), .muted = d.mute != 0, .chosen = std.mem.eql(u8, name, p.usual[@intFromBool(kind == .in)].slice()) });
    }
    fn onStream(_: Ptr, info: ?*const Stream, end: c_int, data: ?Ptr) callconv(.c) void {
        const p = of(data);
        if (end != 0) return p.answered();
        const s = info orelse return;
        if (s.corked != 0 or s.has_volume == 0 or std.mem.eql(u8, p.prop(s.proplist, "media.role"), "event")) return;
        const words = p.prop(s.proplist, "application.name");
        const id = for ([_][*:0]const u8{ "pipewire.access.portal.app_id", "application.id", "application.process.binary" }) |n| {
            const w = p.prop(s.proplist, n);
            if (w.len > 0) break w;
        } else if (words.len > 0) words else span(s.name);
        const key = std.hash.Wyhash.hash(5, id);
        p.next.add(.{ .kind = .app, .index = s.index, .key = key, .name = .{}, .volume = s.volume });
        const loud = words_mod.percent(s.volume.loudest());
        // All that one app plays is one: as loud as the loudest, and off when all of it is.
        if (p.state.find(.app, key)) |o| {
            o.volume = @max(o.volume, loud);
            o.muted = o.muted and s.mute != 0;
            return;
        }
        p.state.add(.{ .kind = .app, .key = key, .name = .of(if (words.len > 0) words else id), .id = .of(id), .volume = loud, .muted = s.mute != 0 });
    }

    // ── wishes ───────────────────────────────────────────────────────────────────────────────

    /// One handful at a time: while it is on its way, newer ones gather.
    fn hear(p: *Pulse) void {
        if (p.waiting > 0 or p.left > 0 or p.count == 0 or !p.told) return;
        const n = p.count;
        p.count = 0;
        p.taken = p.sent;
        p.waiting = 1;
        for (p.wishes[0..n]) |*w| {
            const key = w.key orelse (p.now.chosen(w.kind) orelse continue).key;
            for (p.known.all[0..p.known.count]) |*k| if (k.kind == w.kind and k.key == key) p.grant(w.what, k);
        }
        granted(p);
    }
    fn grant(p: *Pulse, what: Wish.What, k: *Known) void {
        const a = p.api.?;
        const c = p.context;
        const operation = switch (what) {
            .volume => |v| blk: {
                k.volume = k.volume.at(v);
                break :blk (switch (k.kind) {
                    .out => a.pa_context_set_sink_volume_by_index,
                    .in => a.pa_context_set_source_volume_by_index,
                    .app => a.pa_context_set_sink_input_volume,
                })(c, k.index, &k.volume, onDone, p);
            },
            .muted => |m| (switch (k.kind) {
                .out => a.pa_context_set_sink_mute_by_index,
                .in => a.pa_context_set_source_mute_by_index,
                .app => a.pa_context_set_sink_input_mute,
            })(c, k.index, @intFromBool(m), onDone, p),
            .choose => blk: {
                const name = sys.Path.from(k.name.slice()) catch return;
                break :blk switch (k.kind) {
                    .out => a.pa_context_set_default_sink(c, name.z(), onDone, p),
                    .in => a.pa_context_set_default_source(c, name.z(), onDone, p),
                    .app => null,
                };
            },
        };
        if (operation != null) p.waiting += 1;
        p.did(operation);
    }
    fn granted(p: *Pulse) void {
        p.waiting -|= 1;
        if (p.waiting > 0) return;
        p.stirred = true;
    }
    fn onDone(_: Ptr, _: c_int, data: ?Ptr) callconv(.c) void {
        granted(of(data));
    }

    // ── the microphone ───────────────────────────────────────────────────────────────────────

    /// Listens to the microphone in use, or stops.
    fn listen(p: *Pulse) void {
        const on = p.listening;
        const name = p.usual[1].slice();
        const there = for (p.known.all[0..p.known.count]) |*k| {
            if (k.kind == .in and std.mem.eql(u8, k.name.slice(), name)) break true;
        } else false;
        if (p.ear != null and (!on or !there or !std.mem.eql(u8, p.ear_on.slice(), name))) p.deaf();
        if (p.ear != null or !on or !there) return;
        const a = p.api.?;
        const ear = a.pa_stream_new(p.context, "how loud the microphone is", &.{ .format = float32le, .rate = 25, .channels = 1 }, null) orelse return;
        p.ear = ear;
        p.ear_on = .of(name);
        a.pa_stream_set_read_callback(ear, onRead, p);
        const path = sys.Path.from(name) catch return;
        _ = a.pa_stream_connect_record(ear, path.z(), &.{ .maxlength = nothing, .tlength = nothing, .prebuf = nothing, .minreq = nothing, .fragsize = 4 }, peaks);
    }
    fn deaf(p: *Pulse) void {
        const ear = p.ear orelse return;
        const a = p.api.?;
        a.pa_stream_set_read_callback(ear, null, null);
        _ = a.pa_stream_disconnect(ear);
        a.pa_stream_unref(ear);
        p.ear = null;
        p.level = 0;
    }
    fn onRead(ear: Ptr, _: usize, data: ?Ptr) callconv(.c) void {
        const p = of(data);
        var from: ?[*]const f32 = null;
        var bytes: usize = 0;
        if (p.api.?.pa_stream_peek(ear, &from, &bytes) < 0 or bytes == 0) return;
        var most: f32 = 0;
        if (from) |s| for (s[0 .. bytes / 4]) |v| {
            most = @max(most, @abs(v));
        };
        _ = p.api.?.pa_stream_drop(ear);
        // As ears hear it: half the bar is a tenth as loud.
        const level = std.math.cbrt(@min(1, most));
        p.level = @max(level, p.level - 0.08);
        p.levels +%= 1;
    }

    /// The library's own waiting, and ours.
    fn pollBoth(fds: [*]linux.pollfd, count: c_ulong, timeout: c_int, data: ?Ptr) callconv(.c) c_int {
        const p = of(data);
        var all: [16]linux.pollfd = undefined;
        const n: usize = @intCast(count);
        if (n >= all.len) return std.c.poll(@ptrCast(fds), @intCast(n), timeout);
        @memcpy(all[0..n], fds[0..n]);
        all[n] = .{ .fd = p.also, .events = linux.POLL.IN, .revents = 0 };
        const got = std.c.poll(@ptrCast(&all), @intCast(n + 1), timeout);
        for (fds[0..n], all[0..n]) |*to, from| to.revents = from.revents;
        return if (got < 0) got else got - @intFromBool(all[n].revents != 0);
    }
};

test "louder keeps left and right as far apart" {
    const t = std.testing;
    var v: Volume = .{ .channels = 2, .values = @splat(0) };
    v.values[0] = 0x8000;
    v.values[1] = 0x4000;
    const w = v.at(100);
    try t.expect(w.values[0] == 0x10000 and w.values[1] == 0x8000 and w.values[2] == 0);
    v.values[0] = 0;
    v.values[1] = 0;
    try t.expect(v.at(50).values[1] == 0x8000);
    // A number of channels that makes no sense.
    v.channels = 200;
    _ = v.at(20);
}
