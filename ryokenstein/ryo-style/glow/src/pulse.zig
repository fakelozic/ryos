//! The sound server, asked in a thread of its own: PipeWire, in the words of PulseAudio. It is listened
//! to all the time (that costs nothing while nothing changes); the microphone only while somebody looks.

const std = @import("std");
const zui = @import("zui");
const sound = @import("sound.zig");
const Name = @import("app.zig").Name;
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

const Known = struct { kind: sound.Kind, index: u32, key: u64, name: Name, volume: Volume };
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
    gpa: std.mem.Allocator,
    line: sound.Line,
    thread: ?std.Thread = null,

    // The thread's own.
    api: *const Api = undefined,
    context: Ptr = undefined,
    /// What is there now, and what is being asked about.
    known: Knowns = .{},
    next: Knowns = .{},
    state: sound.State = .{},
    usual: [2]Name = .{ .{}, .{} },
    left: u8 = 0,
    stirred: bool = false,
    /// Wishes on their way, and what the count of them was.
    waiting: u32 = 0,
    taken: u32 = 0,
    heard: u32 = 0,
    ear: ?Ptr = null,
    ear_on: Name = .{},

    /// On the heap: the thread keeps its address.
    pub fn start(gpa: std.mem.Allocator) !*Pulse {
        const p = try gpa.create(Pulse);
        errdefer gpa.destroy(p);
        p.* = .{ .gpa = gpa, .line = try .init() };
        errdefer p.line.deinit();
        p.thread = try std.Thread.spawn(.{ .stack_size = 512 << 10 }, work, .{p});
        return p;
    }

    pub fn stop(p: *Pulse) void {
        @atomicStore(bool, &p.line.quit, true, .release);
        p.line.go.ring();
        if (p.thread) |t| t.join();
        p.line.deinit();
        p.gpa.destroy(p);
    }

    fn quits(p: *const Pulse) bool {
        return @atomicLoad(bool, &p.line.quit, .acquire);
    }

    fn work(p: *Pulse) void {
        // Without the library there is no sound.
        p.api = lib.get() catch return;
        var pause: u64 = 1;
        while (!p.quits()) {
            if (p.session()) pause = 1;
            p.forget();
            // The server may come back. Asked less and less often.
            const until = sys.monoNs() + pause * std.time.ns_per_s;
            pause = @min(30, pause * 2);
            while (!p.quits() and sys.monoNs() < until) {
                var fds = [1]linux.pollfd{.{ .fd = p.line.go.fd, .events = linux.POLL.IN, .revents = 0 }};
                sys.poll(&fds, until -| sys.monoNs()) catch return;
                _ = p.line.go.take();
            }
        }
    }

    /// From one connection to its end. True: it was one.
    fn session(p: *Pulse) bool {
        const a = p.api;
        const loop = a.pa_mainloop_new() orelse return false;
        defer a.pa_mainloop_free(loop);
        a.pa_mainloop_set_poll_func(loop, pollBoth, p);
        p.context = a.pa_context_new(a.pa_mainloop_get_api(loop), "RyOS") orelse return false;
        defer a.pa_context_unref(p.context);
        defer a.pa_context_disconnect(p.context);
        defer p.deaf();
        if (a.pa_context_connect(p.context, null, no_autospawn, null) < 0) return false;
        var began = false;
        while (!p.quits()) {
            if (a.pa_mainloop_iterate(loop, 1, null) < 0) return began;
            const now = a.pa_context_get_state(p.context);
            if (now >= failed) return began;
            if (now != ready) continue;
            if (!began) {
                began = true;
                a.pa_context_set_subscribe_callback(p.context, onEvent, p);
                p.did(a.pa_context_subscribe(p.context, events, null, null));
                p.stirred = true;
            }
            _ = p.line.go.take();
            p.hear();
            if (p.stirred and p.left == 0 and p.waiting == 0) p.ask();
            p.listen();
        }
        return began;
    }

    /// The server is gone, and all that was there.
    fn forget(p: *Pulse) void {
        p.known.count = 0;
        p.left = 0;
        p.waiting = 0;
        p.stirred = false;
        p.line.lock.lock();
        p.line.count = 0;
        p.heard = p.line.sent;
        p.line.state = .{ .heard = p.heard };
        p.line.level = 0;
        p.line.lock.unlock();
        p.line.done.ring();
    }

    fn did(p: *Pulse, operation: ?Ptr) void {
        if (operation) |o| p.api.pa_operation_unref(o);
    }

    // ── asking ───────────────────────────────────────────────────────────────────────────────

    fn ask(p: *Pulse) void {
        const a = p.api;
        p.stirred = false;
        p.next.count = 0;
        p.state = .{ .heard = p.heard };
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
        p.line.lock.lock();
        p.line.state = p.state;
        p.line.lock.unlock();
        p.line.done.ring();
    }

    fn of(data: ?Ptr) *Pulse {
        return @ptrCast(@alignCast(data.?));
    }
    fn span(w: Text) []const u8 {
        return if (w) |s| std.mem.span(s) else "";
    }
    fn prop(p: *Pulse, list: ?Ptr, name: [*:0]const u8) []const u8 {
        return span(p.api.pa_proplist_gets(list orelse return "", name));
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
    fn device(p: *Pulse, kind: sound.Kind, info: ?*const Device, end: c_int) void {
        if (end != 0) return p.answered();
        const d = info orelse return;
        const name = span(d.name);
        if (std.mem.eql(u8, name, dummy) or (kind == .in and d.monitor != nothing)) return;
        // What only repeats an output, however it is called.
        if (kind == .in and std.mem.eql(u8, p.prop(d.proplist, "device.class"), "monitor")) return;
        var words = sound.plain(span(d.description), p.prop(d.proplist, "device.profile.description"));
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
        p.state.add(.{ .kind = kind, .key = d.index, .name = shows, .volume = sound.percent(d.volume.loudest()), .muted = d.mute != 0, .chosen = std.mem.eql(u8, name, p.usual[@intFromBool(kind == .in)].slice()) });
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
        const loud = sound.percent(s.volume.loudest());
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
        if (p.waiting > 0) return;
        var all: [32]sound.Wish = undefined;
        p.line.lock.lock();
        const n = p.line.count;
        @memcpy(all[0..n], p.line.wishes[0..n]);
        p.line.count = 0;
        p.taken = p.line.sent;
        p.line.lock.unlock();
        if (n == 0) return;
        p.waiting = 1;
        for (all[0..n]) |*w| for (p.known.all[0..p.known.count]) |*k| if (k.kind == w.kind and k.key == w.key) p.grant(w.what, k);
        granted(p);
    }
    fn grant(p: *Pulse, what: sound.Wish.What, k: *Known) void {
        const a = p.api;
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
        p.heard = p.taken;
        p.stirred = true;
    }
    fn onDone(_: Ptr, _: c_int, data: ?Ptr) callconv(.c) void {
        granted(of(data));
    }

    // ── the microphone ───────────────────────────────────────────────────────────────────────

    /// Listens to the microphone in use, or stops.
    fn listen(p: *Pulse) void {
        p.line.lock.lock();
        const on = p.line.listen;
        p.line.lock.unlock();
        const name = p.usual[1].slice();
        const there = for (p.known.all[0..p.known.count]) |*k| {
            if (k.kind == .in and std.mem.eql(u8, k.name.slice(), name)) break true;
        } else false;
        if (p.ear != null and (!on or !there or !std.mem.eql(u8, p.ear_on.slice(), name))) p.deaf();
        if (p.ear != null or !on or !there) return;
        const a = p.api;
        const ear = a.pa_stream_new(p.context, "how loud the microphone is", &.{ .format = float32le, .rate = 25, .channels = 1 }, null) orelse return;
        p.ear = ear;
        p.ear_on = .of(name);
        a.pa_stream_set_read_callback(ear, onRead, p);
        const path = sys.Path.from(name) catch return;
        _ = a.pa_stream_connect_record(ear, path.z(), &.{ .maxlength = nothing, .tlength = nothing, .prebuf = nothing, .minreq = nothing, .fragsize = 4 }, peaks);
    }
    fn deaf(p: *Pulse) void {
        const ear = p.ear orelse return;
        p.api.pa_stream_set_read_callback(ear, null, null);
        _ = p.api.pa_stream_disconnect(ear);
        p.api.pa_stream_unref(ear);
        p.ear = null;
    }
    fn onRead(ear: Ptr, _: usize, data: ?Ptr) callconv(.c) void {
        const p = of(data);
        var from: ?[*]const f32 = null;
        var bytes: usize = 0;
        if (p.api.pa_stream_peek(ear, &from, &bytes) < 0 or bytes == 0) return;
        var most: f32 = 0;
        if (from) |s| for (s[0 .. bytes / 4]) |v| {
            most = @max(most, @abs(v));
        };
        _ = p.api.pa_stream_drop(ear);
        // As ears hear it: half the bar is a tenth as loud.
        const level = std.math.cbrt(@min(1, most));
        p.line.lock.lock();
        p.line.level = @max(level, p.line.level - 0.08);
        p.line.lock.unlock();
        p.line.done.ring();
    }

    /// The library's own waiting, and ours.
    fn pollBoth(fds: [*]linux.pollfd, count: c_ulong, timeout: c_int, data: ?Ptr) callconv(.c) c_int {
        const p = of(data);
        var all: [16]linux.pollfd = undefined;
        const n: usize = @intCast(count);
        if (n >= all.len) return std.c.poll(@ptrCast(fds), @intCast(n), timeout);
        @memcpy(all[0..n], fds[0..n]);
        all[n] = .{ .fd = p.line.go.fd, .events = linux.POLL.IN, .revents = 0 };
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
