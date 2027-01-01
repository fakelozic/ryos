//! What was copied before, found by its words. The desktop keeps that list, where it does: on RyOS the panel. It is asked
//! the way GNOME's shell asks apps what they have (`org.gnome.Shell.SearchProvider2`), and only where somebody is there to
//! answer: nothing is started for it, and without an answer Search is as it was.
//!
//! Nothing of it is written down here, and it isn't remembered as something that was opened.

const std = @import("std");
const zui = @import("zui");
const engine = @import("engine.zig");
const Words = @import("app.zig").Words;
const dbus = zui.dbus;
const wire = dbus.wire;
const sys = zui.os.sys;
const Row = engine.Row;

pub const name = "org.ryokenstein.Clipboard";
pub const path = "/org/ryokenstein/Clipboard";
pub const interface = "org.gnome.Shell.SearchProvider2";
/// Before the number of something that was copied: as a row it needs a place of its own.
pub const before = "/copied/";

/// No more rows than these.
pub const most = 2;
/// One letter is in everything.
const fewest = 2;
/// The answer to what is typed waits this long for what was copied. It takes less than a thousandth of a second;
/// waiting is better than rows that move a moment later.
pub const patience = 12 * std.time.ns_per_ms;
/// Don't start anybody for this.
const no_start = 2;

pub const Copies = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    conn: dbus.Conn = undefined,
    buffers: ?dbus.conn.Buffers = null,
    /// Nobody is there: it isn't tried again.
    off: bool = false,
    /// The question that is on its way, and which of its two halves.
    serial: ?u32 = null,
    half: enum { which, what } = .which,
    asked: Words = .{},
    /// What came of the last one.
    for_: Words = .{},
    rows: []const Row = &.{},
    arena: std.heap.ArenaAllocator,
    /// Nothing points into the ones before any more as soon as the new ones are shown.
    old: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Copies {
        return .{ .gpa = gpa, .env = env, .arena = .init(gpa), .old = .init(gpa) };
    }
    pub fn deinit(c: *Copies) void {
        c.close();
        c.arena.deinit();
        c.old.deinit();
    }
    fn close(c: *Copies) void {
        c.off = true;
        c.serial = null;
        const b = c.buffers orelse return;
        c.conn.close();
        b.free(c.gpa);
        c.buffers = null;
    }

    pub fn fd(c: *const Copies) ?struct { sys.fd_t, i16 } {
        return if (c.buffers != null) .{ c.conn.fd, c.conn.pollEvents() } else null;
    }
    /// Whether the question before this one still waits.
    pub fn waits(c: *const Copies) bool {
        return c.serial != null;
    }

    pub fn ask(c: *Copies, typed: []const u8) void {
        c.asked = .of(typed);
        c.serial = null;
        if (std.mem.trim(u8, c.asked.slice(), " ").len < fewest) return c.have(&.{});
        if (c.off) return c.have(&.{});
        if (c.buffers == null) {
            const b = dbus.conn.Buffers.alloc(c.gpa, .{ .in = 32 << 10, .out = 32 << 10, .scratch = 16 << 10 }) catch return;
            c.conn = .init(b);
            c.conn.connectSession(c.env) catch {
                b.free(c.gpa);
                c.off = true;
                return;
            };
            c.buffers = b;
        }
        c.half = .which;
        var w = c.begin("GetInitialResultSet", "as");
        const a = w.beginArray(4);
        var it = std.mem.tokenizeScalar(u8, c.asked.slice(), ' ');
        while (it.next()) |word| w.string(word);
        w.endArray(a);
        if (!c.conn.send(&w)) c.close();
    }
    fn begin(c: *Copies, member: []const u8, signature: []const u8) wire.Writer {
        var serial: u32 = 0;
        var w = c.conn.writer();
        serial = c.conn.nextSerial();
        wire.begin(&w, .call, no_start, serial, .{ .destination = name, .path = path, .interface = interface, .member = member, .signature = signature });
        c.serial = serial;
        return w;
    }

    /// Takes in what has come. True: there is an answer to what was asked last.
    pub fn take(c: *Copies, revents: i16) bool {
        if (c.buffers == null) return false;
        const waited = c.waits();
        return c.taken(revents) catch {
            // Gone, or it says nonsense. Who waited for an answer has one: nothing.
            c.have(&.{});
            c.close();
            return waited;
        };
    }
    fn taken(c: *Copies, revents: i16) !bool {
        try c.conn.pump(revents);
        var any = false;
        while (try c.conn.next()) |m| {
            if (m.kind != .reply and m.kind != .failure) continue;
            if (c.serial == null or m.reply_serial != c.serial.?) continue;
            c.serial = null;
            if (m.kind == .failure) {
                // Nobody has such a list here, or it is not for us.
                c.have(&.{});
                c.close();
                return true;
            }
            switch (c.half) {
                .which => if (try c.which(&m)) {
                    any = true;
                },
                .what => {
                    try c.what(&m);
                    any = true;
                },
            }
        }
        try c.conn.flush();
        return any;
    }
    /// True: there is none.
    fn which(c: *Copies, m: *const wire.Message) !bool {
        if (!std.mem.eql(u8, m.signature, "as")) return error.BadMessage;
        var r = m.body();
        const end = try r.arrayEnd(4);
        var ids: [most][]const u8 = undefined;
        var n: usize = 0;
        while (r.pos < end and n < most) : (n += 1) ids[n] = try r.string();
        if (n == 0) {
            c.have(&.{});
            return true;
        }
        c.half = .what;
        var w = c.begin("GetResultMetas", "as");
        const a = w.beginArray(4);
        for (ids[0..n]) |id| w.string(id);
        w.endArray(a);
        if (!c.conn.send(&w)) return error.NoSpaceLeft;
        return false;
    }
    fn what(c: *Copies, m: *const wire.Message) !void {
        if (!std.mem.eql(u8, m.signature, "aa{sv}")) return error.BadMessage;
        var fresh: std.heap.ArenaAllocator = .init(c.gpa);
        errdefer fresh.deinit();
        const a = fresh.allocator();
        var rows: [most]Row = undefined;
        var n: usize = 0;
        var r = m.body();
        const end = try r.arrayEnd(4);
        while (r.pos < end and n < most) {
            var row: Row = .{ .kind = .copied, .path = "", .title = "" };
            const last = try r.arrayEnd(8);
            while (r.pos < last) {
                try r.alignTo(8);
                const key = try r.string();
                const sig = try r.variant();
                if (std.mem.eql(u8, key, "id") and std.mem.eql(u8, sig, "s")) {
                    row.path = try a.print("{s}{s}", .{ before, try r.string() });
                } else if (std.mem.eql(u8, key, "name") and std.mem.eql(u8, sig, "s")) {
                    row.title = try a.dupe(u8, try r.string());
                } else if (std.mem.eql(u8, key, "x-time") and std.mem.eql(u8, sig, "x")) {
                    row.time = try r.int64();
                } else try r.skip(sig);
            }
            if (row.path.len == 0 or row.title.len == 0) continue;
            rows[n] = row;
            n += 1;
        }
        const kept = try a.dupe(Row, rows[0..n]);
        c.old.deinit();
        c.old = c.arena;
        c.arena = fresh;
        c.rows = kept;
        c.for_ = c.asked;
    }
    fn have(c: *Copies, rows: []const Row) void {
        c.rows = rows;
        c.for_ = c.asked;
    }

    /// Puts it on the clipboard, and into the window that has the keys once this one is gone.
    pub fn choose(c: *Copies, at: []const u8) bool {
        if (c.buffers == null) return false;
        const id = std.mem.cutPrefix(u8, at, before) orelse return false;
        var w = c.begin("ActivateResult", "sasu");
        w.string(id);
        const a = w.beginArray(4);
        w.endArray(a);
        w.uint32(0);
        if (!c.conn.send(&w)) return false;
        c.conn.flush() catch return false;
        // All of it has to be out: this program ends now.
        return !c.conn.wantsWrite();
    }
};
