//! What the panel's network and sound icons show, and what clicking them does. Asks the
//! system's own tools: `wpctl` (PipeWire) and `nmcli` (NetworkManager).

const std = @import("std");
const run = @import("run.zig");

const ms = std.time.ns_per_ms;
const sink = "@DEFAULT_AUDIO_SINK@";

pub const Sound = struct {
    /// 0..150 (percent; PipeWire allows above 100).
    volume: u8 = 0,
    muted: bool = false,
    /// False when PipeWire didn't answer.
    known: bool = false,
};

/// "Volume: 0.45" or "Volume: 0.45 [MUTED]".
pub fn parseVolume(text: []const u8) ?Sound {
    if (!std.mem.startsWith(u8, text, "Volume:")) return null;
    const rest = std.mem.trim(u8, text["Volume:".len..], " \n");
    const end = std.mem.indexOfAny(u8, rest, " \n") orelse rest.len;
    const v = std.fmt.parseFloat(f32, rest[0..end]) catch return null;
    return .{
        .volume = @intFromFloat(std.math.clamp(@round(v * 100), 0, 150)),
        .muted = std.mem.indexOf(u8, rest, "[MUTED]") != null,
        .known = true,
    };
}

pub fn readSound() Sound {
    var buf: [128]u8 = undefined;
    const text = run.capture(&.{ "wpctl", "get-volume", sink }, &buf, 500 * ms) orelse return .{};
    return parseVolume(text) orelse .{};
}

pub fn toggleMute() Sound {
    var buf: [16]u8 = undefined;
    _ = run.capture(&.{ "wpctl", "set-mute", sink, "toggle" }, &buf, 500 * ms);
    return readSound();
}

/// Up or down by `step` percent, never above 100 (and unmuted when going up).
pub fn changeVolume(up: bool, step: u8) Sound {
    var arg: [8]u8 = undefined;
    const amount = std.fmt.bufPrint(&arg, "{d}%{s}", .{ step, if (up) "+" else "-" }) catch return .{};
    var buf: [16]u8 = undefined;
    _ = run.capture(&.{ "wpctl", "set-volume", "-l", "1.0", sink, amount }, &buf, 500 * ms);
    if (up) _ = run.capture(&.{ "wpctl", "set-mute", sink, "0" }, &buf, 500 * ms);
    return readSound();
}

pub const Kind = enum { unknown, offline, wired, wifi };

pub const Network = struct {
    kind: Kind = .unknown,
    name: [64]u8 = undefined,
    name_len: usize = 0,

    pub fn nameText(n: *const Network) []const u8 {
        return n.name[0..n.name_len];
    }
};

/// `nmcli -t -f TYPE,STATE,CONNECTION device`: the first connected Wi-Fi or Ethernet device.
/// Bridges, loopback and the like (Docker's) don't count.
pub fn parseNetwork(text: []const u8) Network {
    var best: Network = .{ .kind = .offline };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ':');
        const kind = fields.next() orelse continue;
        const state = fields.next() orelse continue;
        const name = fields.rest();
        if (!std.mem.eql(u8, state, "connected")) continue;
        const k: Kind = if (std.mem.eql(u8, kind, "wifi")) .wifi else if (std.mem.eql(u8, kind, "ethernet")) .wired else continue;
        // Wired wins over Wi-Fi: it's what the traffic takes.
        if (best.kind == .wired) continue;
        best = .{ .kind = k };
        // nmcli -t escapes ':' in names as "\:".
        for (name) |ch| {
            if (ch == '\\') continue;
            if (best.name_len == best.name.len) break;
            best.name[best.name_len] = ch;
            best.name_len += 1;
        }
    }
    return best;
}

pub fn readNetwork() Network {
    var buf: [4096]u8 = undefined;
    const text = run.capture(&.{ "nmcli", "-t", "-f", "TYPE,STATE,CONNECTION", "device" }, &buf, 800 * ms) orelse return .{};
    return parseNetwork(text);
}

test "wpctl's volume line" {
    const a = parseVolume("Volume: 0.45\n").?;
    try std.testing.expectEqual(@as(u8, 45), a.volume);
    try std.testing.expect(!a.muted);
    const b = parseVolume("Volume: 1.00 [MUTED]\n").?;
    try std.testing.expectEqual(@as(u8, 100), b.volume);
    try std.testing.expect(b.muted);
    try std.testing.expect(parseVolume("nonsense") == null);
}

test "nmcli: wired beats Wi-Fi, Docker bridges don't count" {
    const n = parseNetwork(
        \\wifi:connected:Home\:5G
        \\ethernet:connected:Wired connection 1
        \\bridge:connected (externally):br-ef92339a7adf
        \\loopback:connected (externally):lo
    );
    try std.testing.expectEqual(Kind.wired, n.kind);
    try std.testing.expectEqualStrings("Wired connection 1", n.nameText());
    const w = parseNetwork("wifi:connected:Home\\:5G\nethernet:unavailable:\n");
    try std.testing.expectEqual(Kind.wifi, w.kind);
    try std.testing.expectEqualStrings("Home:5G", w.nameText());
    try std.testing.expectEqual(Kind.offline, parseNetwork("bridge:connected (externally):br0\n").kind);
}
