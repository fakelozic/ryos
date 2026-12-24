//! The two files that say how all this looks and behaves, put together: the design (`style.zon`), and
//! over it what the person chose in Settings (`settings.zon`). A file with a mistake in it changes nothing.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const File = @import("file.zig").File;
const style_mod = @import("style.zig");
const choices_mod = @import("choices.zig");
const Server = @import("server.zig").Server;
const Places = @import("places.zig").Places;
const keyboard_mod = @import("keyboard.zig");

pub const Wishes = struct {
    gpa: Allocator,
    env: sys.Environ,
    design: ?File,
    chosen: ?File,
    style: style_mod.Style = .{},
    kept: choices_mod.Kept,
    /// What the file said last, as a hash.
    seen: u64 = 0,
    /// The layout in force that a person chose, or empty: the computer's.
    layout: [64]u8 = @splat(0),
    /// "This file has a mistake", for whoever started us.
    say: *const fn (words: []const u8) void,
    /// The screen that is tried out counts until then, on the monotonic clock. Settings asks whether to
    /// keep it; if nobody sees that question, or Settings is gone, it goes back by itself.
    trial_until: u64 = 0,

    const trial_lasts = 17 * std.time.ns_per_s;

    pub fn init(gpa: Allocator, env: sys.Environ, style: ?[*:0]const u8, settings: ?[*:0]const u8, say: *const fn ([]const u8) void) !Wishes {
        var w: Wishes = .{
            .gpa = gpa,
            .env = env,
            .design = try .find(env, style, "style.zon"),
            .chosen = try .find(env, settings, "settings.zon"),
            .kept = .init(gpa),
            .say = say,
        };
        w.readDesign();
        w.readChosen();
        // One left over from the last time isn't tried again.
        w.trial_until = 0;
        return w;
    }

    pub fn deinit(w: *Wishes) void {
        for ([_]*?File{ &w.design, &w.chosen }) |at| if (at.*) |*f| f.close();
        w.kept.deinit();
    }

    pub fn now(w: *const Wishes) *const choices_mod.Choices {
        return &w.kept.now;
    }

    /// What to wait for; -1 for none.
    pub fn watches(w: *const Wishes) [2]sys.fd_t {
        return .{ if (w.design) |f| f.watch else -1, if (w.chosen) |f| f.watch else -1 };
    }

    /// Something happened to one of them.
    pub fn stirred(w: *Wishes, which: usize) void {
        if (which == 0) {
            w.design.?.stirred();
            w.readDesign();
        } else {
            w.chosen.?.stirred();
            w.readChosen();
        }
    }

    fn readDesign(w: *Wishes) void {
        const text = w.read(if (w.design) |*f| f else return, "style.zon") orelse return;
        defer if (text.len > 0) w.gpa.free(text);
        var buf: [2000]u8 = undefined;
        var why: std.Io.Writer = .fixed(&buf);
        w.style = if (text.len == 0) .{} else style_mod.read(w.gpa, text, &why) catch return w.say(why.buffered());
    }

    fn readChosen(w: *Wishes) void {
        const text = w.read(if (w.chosen) |*f| f else return, "settings.zon") orelse return;
        defer if (text.len > 0) w.gpa.free(text);
        // Something else in the folder changed.
        const print = std.hash.Wyhash.hash(1, text);
        if (print == w.seen) return;
        w.seen = print;
        var buf: [2000]u8 = undefined;
        var why: std.Io.Writer = .fixed(&buf);
        const was = w.now().trial;
        // The words of the old one go with it.
        var name: [64]u8 = undefined;
        const old = if (was) |d| name[0..@min(name.len, d.name.len)] else "";
        if (was) |d| @memcpy(name[0..old.len], d.name[0..old.len]);
        w.kept.take(if (text.len == 0) ".{}" else text, &why) catch return w.say(why.buffered());
        const new = w.now().trial orelse return;
        if (was == null or !new.same(was.?) or !std.mem.eql(u8, new.name, old)) w.trial_until = sys.monoNs() + trial_lasts;
    }

    /// Empty: there is no such file. Null: it can't be read, and the old one counts.
    fn read(w: *Wishes, f: *const File, name: []const u8) ?[:0]const u8 {
        return (f.read(w.gpa) catch {
            var buf: [100]u8 = undefined;
            w.say(std.fmt.bufPrint(&buf, "{s} can't be read", .{name}) catch name);
            return null;
        }) orelse "";
    }

    /// All of it counts from now on. `hour` is that of the day.
    pub fn grant(w: *Wishes, v: *Server, hour: u5) void {
        const c = w.now();
        v.choose(c, &w.style, hour);
        v.places = if (c.place == .last) .find(w.env) else null;
        w.typeOn(v);
    }

    fn typeOn(w: *Wishes, v: *Server) void {
        var name: [64]u8 = @splat(0);
        const wanted = w.now().keyboard.layout orelse "";
        if (wanted.len >= name.len) return;
        @memcpy(name[0..wanted.len], wanted);
        if (std.mem.eql(u8, &name, &w.layout)) return;
        // One that isn't known is said once.
        w.layout = name;
        var store: [1024]u8 = undefined;
        var names = keyboard_mod.systemNames(w.env, &store);
        if (wanted.len > 0) {
            // "us(intl)": a layout and its variant.
            const open = std.mem.findScalar(u8, &name, '(');
            names.layout = name[0 .. name.len - 1 :0].ptr;
            names.variant = null;
            if (open) |i| if (std.mem.findScalar(u8, &name, ')')) |j| if (j > i) {
                name[i] = 0;
                name[j] = 0;
                names.variant = name[i + 1 .. j :0].ptr;
            };
        }
        const new = keyboard_mod.Keyboard.init(names) catch return w.say("the keyboard layout isn't known");
        v.focus.setKeyboard(v, new);
    }

    /// How the person wants the screen of this name.
    pub fn display(w: *const Wishes, name: []const u8, at: u64) ?choices_mod.Choices.Display {
        var c = w.now().*;
        if (at >= w.trial_until) c.trial = null;
        return c.display(name);
    }

    /// When a trial ends, if there is one.
    pub fn due(w: *const Wishes, at: u64) ?u64 {
        return if (w.now().trial != null and at < w.trial_until) w.trial_until else null;
    }

    /// Hours can change what counts.
    pub fn followsClock(w: *const Wishes) bool {
        return if (w.now().mode) |mode| mode == .auto else false;
    }
};
