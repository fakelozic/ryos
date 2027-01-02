//! The entries an app shows, and everything that is done with them: it is saved, can be taken back, and the program that rings
//! plans anew.

const std = @import("std");
const frame = @import("frame");
const agenda = @import("agenda");
const shared = frame.shared;
const due = agenda.due;
const Frame = frame.Frame;
const Tone = frame.Tone;
const sys = @import("zui").os.sys;

pub const Desk = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    store: agenda.store.Store,
    twelve: bool,
    job: frame.Job = .{},
    /// Something changed that may ring at another time now.
    replan: bool = false,
    /// The one the last picture was made in.
    minute: i64 = 0,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Desk {
        var d: Desk = .{ .gpa = gpa, .env = env, .store = try .open(gpa, env), .twelve = shared.when.twelveHours(gpa, env, shared.when.hurry) };
        d.store.sure = false;
        d.store.listen();
        return d;
    }
    pub fn deinit(d: *Desk) void {
        // The window is closed right after a change: it is planned all the same.
        if (d.replan and !d.job.runs()) d.plan();
        d.job.leave();
        d.job.deinit(d.gpa);
        d.store.deinit();
    }
    fn plan(d: *Desk) void {
        d.replan = false;
        if (!d.job.start(d.env, &.{ "ryo-agenda", "--plan" }, "")) std.log.warn("can't start ryo-agenda, so nothing will ring", .{});
    }

    pub fn step(d: *Desk, f: *Frame, w: *frame.Waits) !void {
        // What is missed and what "now" is changes with the minute. Nobody sees a hidden window do it.
        if (!f.window.hidden) {
            const minute = @divFloor(f.clock, 60);
            if (minute != d.minute) f.ui.refresh();
            d.minute = minute;
            w.until(sys.monoNs() + @as(u64, @intCast(60 - @mod(f.clock, 60))) * std.time.ns_per_s);
        }
        if (w.came(0, d.store.notify)) if (try d.store.heard()) f.ui.refresh();
        _ = w.came(1, d.job.fd);
        if (d.job.step(d.gpa)) |good| {
            if (!good) std.log.err("ryo-agenda couldn't plan, so nothing may ring", .{});
            _ = w.came(1, d.job.fd);
        }
        if (d.replan and !d.job.runs()) {
            d.plan();
            _ = w.came(1, d.job.fd);
        }
    }

    /// What the clock here shows.
    pub fn now(d: *const Desk, f: *const Frame) i64 {
        return d.store.home().local(f.clock);
    }
    pub fn today(d: *const Desk, f: *const Frame) i32 {
        return shared.civil.dayOf(d.now(f));
    }
    // ── doing something ──────────────────────────────────────────────────────────────────────

    /// After each change. False, and the reason is told: nothing was changed.
    pub fn did(d: *Desk, f: *Frame, ok: due.Error!void) bool {
        f.ui.refresh();
        if (ok) |_| {
            d.replan = true;
            return true;
        } else |e| {
            f.say(switch (e) {
                error.Gone => "It isn’t there any more.",
                error.Full => "The disk is full, so nothing was saved.",
                error.Denied => "This list can only be read.",
                error.Failed, error.OutOfMemory => "It couldn’t be saved.",
            });
            return false;
        }
    }
    pub fn done(d: *Desk, f: *Frame, o: *const agenda.entry.Occurrence, on: bool) void {
        d.store.begin();
        _ = d.did(f, due.done(&d.store, o.row.uid, o.at, on, f.clock));
    }
    pub fn later(d: *Desk, f: *Frame, uid: []const u8, at: i64, how: due.Later) void {
        d.store.begin();
        if (d.did(f, due.later(&d.store, uid, at, how, f.clock))) f.sayWith(switch (how) {
            .ten_minutes => "Put off for 10 minutes",
            .evening => "Put off until this evening",
            .tomorrow => "Put off until tomorrow",
            .week => "Put off for a week",
        }, "Undo");
    }
    pub fn move(d: *Desk, f: *Frame, uid: []const u8, to: *agenda.store.List) void {
        d.store.begin();
        const e = d.store.find(uid) orelse return;
        const name = to.name;
        if (d.did(f, if (d.store.move(e.file.?, to)) |_| {} else |x| x)) f.sayWith(f.fmt("Moved to {s}", .{name}), "Undo");
    }
    pub fn undo(d: *Desk, f: *Frame) void {
        _ = d.did(f, d.store.undo());
    }
    /// Where a new one goes when nothing else is said: the first list that can be written to.
    pub fn first(d: *const Desk) ?*agenda.store.List {
        for (d.store.lists.items) |l| if (!l.fixed) return l;
        return null;
    }
};

pub fn toneOf(l: *const agenda.store.List) Tone {
    return switch (l.look()) {
        inline else => |c| @field(Tone, @tagName(c)),
    };
}
pub fn listOf(e: *const agenda.entry.Entry) *agenda.store.List {
    return e.file.?.list;
}

test "each colour of a list has one to be drawn in" {
    for (std.enums.values(agenda.store.Colour)) |c| try std.testing.expectEqualStrings(@tagName(c), @tagName(std.meta.stringToEnum(Tone, @tagName(c)).?));
}
