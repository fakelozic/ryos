//! What `ryo-sound` says and can be asked: how loud everything is, through which device, and what is playing.

const std = @import("std");
const line = @import("line");
const Name = line.Name;

/// What can be louder: a device to hear with, one to speak into, an app.
pub const Kind = enum { out, in, app };

pub const One = struct {
    kind: Kind,
    /// The server's number of a device; of an app, one of ours: all that it plays counts as one.
    key: u64,
    /// For people.
    name: Name = .{},
    /// Of an app: what its .desktop file may be called.
    id: Name = .{},
    /// In hundredths, the louder side.
    volume: u16 = 0,
    muted: bool = false,
    /// The device that is used now.
    chosen: bool = false,
};

pub const Said = union(enum) {
    /// Outputs, then microphones, then apps.
    one: One,
    /// That was all of them. In it are the wishes of this guest up to this number.
    done: struct { heard: u32 = 0 },
    /// How loud the microphone in use is now, 0 to 1. Only for those who listen.
    level: struct { value: f32 },
};

/// `key`: null is the device in use. `n`: the guest's own count of its wishes.
pub const Asked = union(enum) {
    volume: struct { kind: Kind = .out, key: ?u64, to: u16, n: u32 = 0 },
    mute: struct { kind: Kind = .out, key: ?u64, on: bool, n: u32 = 0 },
    choose: struct { kind: Kind = .out, key: u64, n: u32 = 0 },
    listen: struct { on: bool },
};

pub const most = 24;

pub const State = struct {
    all: [most]One = undefined,
    count: usize = 0,

    pub fn add(s: *State, one: One) void {
        // One that is there twice would be one row twice, and whoever draws it couldn't tell them apart.
        if (s.count == most or s.find(one.kind, one.key) != null) return;
        s.all[s.count] = one;
        s.count += 1;
    }
    pub fn slice(s: *State) []One {
        return s.all[0..s.count];
    }
    pub fn find(s: *State, kind: Kind, key: u64) ?*One {
        for (s.slice()) |*o| if (o.kind == kind and o.key == key) return o;
        return null;
    }
    /// The device in use.
    pub fn chosen(s: *State, kind: Kind) ?*One {
        for (s.slice()) |*o| if (o.kind == kind and o.chosen) return o;
        return null;
    }
    pub fn many(s: *State, kind: Kind) usize {
        var n: usize = 0;
        for (s.slice()) |o| n += @intFromBool(o.kind == kind);
        return n;
    }
};

/// Hundredths of what the server counts in.
pub fn percent(v: u32) u16 {
    return @intCast(@min(999, (@as(u64, v) * 100 + 0x8000) / 0x10000));
}

/// A device's name without what only a technician wants to know.
pub fn plain(words: []const u8, profile: []const u8) []const u8 {
    // The screen the sound goes to.
    if (std.mem.endsWith(u8, words, "]")) if (std.mem.findScalarLast(u8, words, '[')) |i| if (i + 2 < words.len) return words[i + 1 .. words.len - 1];
    var w = words;
    if (profile.len > 0 and std.mem.endsWith(u8, w, profile)) w = w[0 .. w.len - profile.len];
    for ([_][]const u8{ " Analog Stereo", " Digital Stereo (IEC958)", " Digital Stereo (HDMI)", " Mono", " Stereo" }) |end| if (std.mem.endsWith(u8, w, end)) {
        w = w[0 .. w.len - end.len];
    };
    w = std.mem.trimEnd(u8, w, " ");
    return if (w.len == 0) words else w;
}

const t = std.testing;

test "a device's name is what it says on the box" {
    try t.expectEqualStrings("BenQ GW2480L", plain("GA104 High Definition Audio Controller Digital Stereo (HDMI) [BenQ GW2480L]", "Digital Stereo (HDMI)"));
    try t.expectEqualStrings("IMMORTAL IM-300", plain("IMMORTAL IM-300 Digital Stereo (IEC958)", ""));
    try t.expectEqualStrings("Seiren Mini", plain("Seiren Mini Mono", "Mono"));
    try t.expectEqualStrings("Mono", plain("Mono", "Mono"));
    try t.expectEqualStrings("[]", plain("[]", ""));
    try t.expectEqualStrings("", plain("", ""));
}

test "hundredths" {
    try t.expectEqual(60, percent(39322));
    try t.expectEqual(100, percent(0x10000));
    try t.expectEqual(150, percent(0x18000));
    try t.expectEqual(999, percent(std.math.maxInt(u32)));
}
