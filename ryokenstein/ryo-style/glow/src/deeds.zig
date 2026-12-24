//! What the start menu finds besides apps: sleep, restart, shut down, log out, and the pages of Settings. By the words
//! they begin with only, so that a few letters of an app's name don't bring them.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const names = @import("settings/names.zig");
const App = app_mod.App;
const Sign = @import("signs.zig").Name;

pub const Deed = union(enum) {
    way: app_mod.Way,
    page: names.Page,

    pub fn sign(d: Deed) Sign {
        return switch (d) {
            .way => |w| @import("end.zig").sign(w),
            .page => |p| names.sign(p),
        };
    }
    pub fn name(d: Deed) []const u8 {
        return switch (d) {
            .way => |w| switch (w) {
                .sleep => "Sleep",
                .restart => "Restart",
                .off => "Shut down",
                .leave => "Log out",
            },
            .page => |p| names.title(p),
        };
    }
    /// What else people call it.
    fn also(d: Deed) []const u8 {
        return switch (d) {
            .way => |w| switch (w) {
                .sleep => "suspend",
                .restart => "reboot",
                .off => "power off turn off",
                .leave => "sign out exit",
            },
            .page => |p| switch (p) {
                .look => "theme dark light wallpaper",
                .effects => "animations",
                .type => "fonts size",
                .panel => "taskbar dock",
                .tray => "tray",
                .wins => "tiling",
                .apps => "default apps",
                .startup => "autostart",
                .net => "internet DNS",
                .wired => "cable LAN",
                .wireless => "wireless network",
                .bt => "headphones",
                .sound => "volume speakers microphone",
                .screen => "screen monitor resolution scale brightness",
                .power => "battery energy",
                .bell => "messages do not disturb",
                .clip => "copy paste",
                .keys => "layout",
                .shortcuts => "hotkeys keybindings",
                .mouse => "pointer scroll",
                .time => "date clock timezone",
                .info => "version system device name",
            },
        };
    }
    /// Which kind of thing it is, for the end of its row.
    pub fn kind(d: Deed) []const u8 {
        return if (d == .page) "Settings" else "";
    }

    pub fn act(d: Deed, app: *App) void {
        switch (d) {
            .way => |w| app.power(w),
            .page => |p| app.settings(@tagName(p)),
        }
    }

    /// 0: not at all. On the same scale as an app (launcher.zig).
    pub fn score(d: Deed, q: *const zui.find.Question, slips: bool) u32 {
        if (!slips and !starts(q, d.name()) and !starts(q, d.also())) return 0;
        return if (slips) q.score(&.{d.name()}, .{ .slips = true, .shorter = false }) else q.score(&.{ d.name(), d.also() }, .{ .slips = false, .shorter = false });
    }
};

pub const all = blk: {
    const ways = std.enums.values(app_mod.Way);
    const pages = std.enums.values(names.Page);
    var out: [ways.len + pages.len]Deed = undefined;
    for (ways, 0..) |w, i| out[i] = .{ .way = w };
    for (pages, 0..) |p, i| out[ways.len + i] = .{ .page = p };
    const done = out;
    break :blk done;
};

/// Whether one of its words begins as what was typed does.
fn starts(q: *const zui.find.Question, words: []const u8) bool {
    var i: usize = 0;
    while (true) {
        if (q.begins(words[i..])) return true;
        i = (std.mem.findScalarPos(u8, words, i, ' ') orelse return false) + 1;
    }
}

test "deeds are found by how their words begin" {
    const t = std.testing;
    const first = struct {
        fn first(typed: []const u8, slips: bool) ?[]const u8 {
            const q: zui.find.Question = .init(typed);
            var best: u32 = 0;
            var name: ?[]const u8 = null;
            for (all) |d| {
                const n = d.score(&q, slips);
                if (n > best) name = d.name();
                best = @max(best, n);
            }
            return name;
        }
    }.first;
    for ([_][2][]const u8{ .{ "rest", "Restart" }, .{ "reboot", "Restart" }, .{ "shut", "Shut down" }, .{ "turn off", "Shut down" }, .{ "log", "Log out" }, .{ "sus", "Sleep" }, .{ "displ", "Displays" }, .{ "wifi", "Wi-Fi" }, .{ "dark", "Appearance" }, .{ "keyboard sh", "Keyboard shortcuts" }, .{ "volume", "Sound" } }) |c| {
        try t.expectEqualStrings(c[1], first(c[0], false) orelse "nothing");
    }
    // Letters inside of a word aren't enough; a slip of the finger is forgiven when nothing else fits.
    for ([_][]const u8{ "start", "leep", "own", "xyz" }) |w| try t.expectEqual(null, first(w, false));
    try t.expectEqualStrings("Restart", first("restrat", true).?);
}
