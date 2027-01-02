//! What becomes of what was taken: it goes onto the clipboard and into the folder, and a message tells of it. Or another
//! app asked for it over the desktop's portal: then only that one gets it, as a line on our standard output.
//!
//! Until somebody has read the copy this program has to stay: on Wayland what is copied lies with whoever copied it. In RyOS
//! the panel takes it over in a moment. Elsewhere that may never happen, and it stays until something else is copied.

const std = @import("std");
const zui = @import("zui");
const Cut = @import("cut.zig").Cut;
const keep = @import("keep.zig");
const open = @import("open.zig");
const Tell = @import("tell.zig").Tell;
const sys = zui.os.sys;
const wl = zui.wl;
const POLL = std.os.linux.POLL;

/// A desktop that never says that the message is gone isn't waited for any longer.
const most_told = 10 * std.time.ns_per_min;

pub const Answer = union(enum) { file: sys.Path, colour: u24, cancelled, failed };

/// For the panel, which asked for an app: one line.
pub fn answer(a: Answer) void {
    var b: [4096 + 16]u8 = undefined;
    const line = switch (a) {
        .file => |p| std.fmt.bufPrint(&b, "file {s}\n", .{p.slice()}),
        .colour => |c| std.fmt.bufPrint(&b, "colour {X:0>6}\n", .{c}),
        .cancelled => std.fmt.bufPrint(&b, "cancelled\n", .{}),
        .failed => std.fmt.bufPrint(&b, "failed\n", .{}),
    } catch unreachable;
    sys.writeAll(1, line) catch {};
}

pub const After = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    clip: *zui.input.Clipboard,
    seat: *zui.input.Seat,
    /// Another app gets it, and nobody else.
    theirs: bool = false,
    job: ?*keep.Job = null,
    done: zui.os.sync.Bell,
    done_slot: ?usize = null,
    clip_slot: ?usize = null,
    given: bool = false,
    copied: bool = false,
    /// Somebody has read the copy.
    read: bool = false,
    told: bool = false,
    tell: ?Tell = null,
    tell_slot: ?usize = null,
    until: u64 = 0,
    /// A newer colour takes the place of an older one: some are looked for one after the other.
    colour: bool = false,
    saved: ?sys.Path = null,

    pub fn deinit(a: *After) void {
        if (a.job) |j| {
            j.deinit();
            a.gpa.destroy(j);
        }
        if (a.tell) |*t| t.deinit();
    }

    /// A loop that runs from now on wakes for it.
    pub fn join(a: *After, loop: *zui.surface.Loop) !void {
        a.done_slot = try loop.add(a.done.fd, POLL.IN);
        a.clip_slot = try loop.add(a.clip.fd, POLL.IN);
        a.tell_slot = null;
    }

    pub fn take(a: *After, cut: Cut) void {
        const j = a.gpa.create(keep.Job) catch {
            cut.deinit();
            return a.fail();
        };
        j.* = .{ .cut = cut, .folder = keep.folderOf(a.gpa, a.env), .when = .now(), .done = a.done };
        a.job = j;
        // Without a thread it is done here: late is better than never.
        j.start() catch j.run();
    }
    pub fn takeColour(a: *After, c: u24) void {
        a.told = true;
        if (a.theirs) return answer(.{ .colour = c });
        a.colour = true;
        var b: [7]u8 = undefined;
        const words = std.fmt.bufPrint(&b, "#{X:0>6}", .{c}) catch unreachable;
        a.copied = if (a.clip.copy(.{ .text = words }, a.seat.lastSerial())) |_| true else |_| false;
        var small: keep.Small = .{ .width = 64, .height = 64, .buf = undefined };
        for (std.mem.bytesAsSlice([4]u8, small.buf[0 .. 64 * 64 * 4])) |*p| p.* = .{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c), 255 };
        a.say(.{ .title = if (a.copied) "Colour copied" else "Colour not copied", .body = words, .small = &small });
    }
    /// There was no memory for it, or no picture.
    pub fn fail(a: *After) void {
        a.told = true;
        if (a.theirs) return answer(.failed);
        a.say(.{ .title = "Screenshot failed", .body = "There was not enough memory for it.", .passing = false });
    }
    /// The window program still is the one of before an update.
    pub fn older(a: *After) void {
        a.told = true;
        if (a.theirs) return answer(.failed);
        a.say(.{ .title = "Restart to take screenshots", .body = "RyOS was updated. Screenshots work again after a restart.", .passing = false });
    }
    pub fn say(a: *After, what: @import("tell.zig").What) void {
        a.until = sys.monoNs() + most_told;
        if (a.tell == null) a.tell = .open(a.gpa, a.env);
        if (a.tell) |*t| t.say(what);
    }

    pub fn handle(a: *After, msg: wl.Message) !void {
        const p = wl.protocol.wl_data_source;
        if (a.clip.own.source != 0 and msg.id == a.clip.own.source and msg.is(p)) if (msg.info()) |i| if (std.mem.eql(u8, i.name, "send")) {
            a.read = true;
        };
        try a.clip.handle(msg);
    }

    /// Whether the copy is out of our hands, so far as it was made.
    fn handedOver(a: *const After) bool {
        if (!a.copied) return true;
        if (!a.clip.own_there) return true;
        return a.read and a.clip.sending() == 0 and a.env.onRyos();
    }
    /// It can be pasted, or never will.
    pub fn ready(a: *const After) bool {
        return a.given or a.told;
    }
    /// Nothing is left to do.
    pub fn over(a: *const After, now: u64) bool {
        if (!a.told or !a.handedOver()) return false;
        return if (a.tell) |*t| t.gone and !t.conn.wantsWrite() or now >= a.until else true;
    }

    pub fn step(a: *After, loop: *zui.surface.Loop, now: u64) !void {
        if (a.clip_slot) |i| if (loop.ready(i) != 0) a.clip.step(now);
        if (a.done_slot) |i| if (loop.ready(i) != 0) {
            _ = a.done.take();
        };
        if (a.job) |j| {
            const state = j.state.load(.acquire);
            if (state != .works and !a.given) {
                a.given = true;
                if (!a.theirs and j.png.len > 0) a.copied = if (a.clip.copy(.{ .png = j.png }, a.seat.lastSerial())) |_| true else |_| false;
            }
            if (state == .over) {
                a.report(j);
                j.deinit();
                a.gpa.destroy(j);
                a.job = null;
            }
        }
        if (a.tell) |*t| {
            if (a.tell_slot) |i| {
                t.step(loop.ready(i));
                loop.remove(i);
                a.tell_slot = null;
            }
            if (t.clicked) |c| {
                t.clicked = null;
                if (a.saved) |*p| _ = switch (c) {
                    .open => open.file(a.env, p, t.token),
                    .draw => open.draw(a.env, p, t.token),
                    .folder => open.show(a.env, p, t.token),
                };
            }
            if (a.colour and !a.clip.own_there) t.takeBack();
            if (t.conn.fd >= 0) a.tell_slot = try loop.add(t.conn.fd, t.conn.pollEvents());
            loop.wakeAt(a.until);
        }
    }

    fn report(a: *After, j: *keep.Job) void {
        a.told = true;
        a.saved = j.saved;
        if (a.theirs) return answer(if (j.saved) |p| .{ .file = p } else .failed);
        var b: [300]u8 = undefined;
        const path = &(j.saved orelse {
            const why = switch (j.wrong) {
                .none => return a.fail(),
                .full => "The disk is full.",
                .folder => "The Screenshots folder can't be written to.",
            };
            const words = std.fmt.bufPrint(&b, "{s}{s}", .{ why, if (a.copied) " It's copied, so you can still paste it." else "" }) catch unreachable;
            return a.say(.{ .title = "Screenshot not saved", .body = words, .passing = false });
        });
        const in = std.fs.path.basename(std.fs.path.dirname(path.parent().?) orelse "");
        const words = std.fmt.bufPrint(&b, "{s} in {s}.", .{ if (a.copied) "Copied and saved" else "Saved", in[0..@min(in.len, 200)] }) catch unreachable;
        a.say(.{ .title = "Screenshot taken", .body = words, .small = if (j.small) |*s| s else null, .saved = true });
    }
};
