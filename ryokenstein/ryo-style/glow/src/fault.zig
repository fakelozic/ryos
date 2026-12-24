//! Why a password opened nothing. "Wrong password" is said only when that is known: another program that is missing, or
//! a network that doesn't answer, isn't the person's mistake, and doesn't count as a try.

const std = @import("std");

pub const Fault = enum {
    /// It was looked at, and it wasn't the right one.
    password,
    /// Nobody could look at it.
    unchecked,
    /// Too many wrong ones, says the system. It doesn't look at any for a while.
    locked,
    /// It may be right, but this account may not.
    denied,
    /// What it was for didn't work.
    broken,
};
pub const Heard = struct { fault: Fault = .broken, why: []const u8 = "" };

/// The program behind sudo writes this once it runs: up to there it was sudo, or PAM, that spoke.
pub const mark = "\x06";

fn has(said: []const u8, words: []const u8) bool {
    return std.mem.find(u8, said, words) != null;
}

/// From what sudo says, in English. `b`: room for the words.
pub fn sudo(b: []u8, said: []const u8) Heard {
    if (has(said, mark)) return .{};
    if (locked(b, said)) |h| return h;
    if (has(said, "incorrect password") or has(said, "ry again") or has(said, "password is required")) return .{ .fault = .password };
    if (has(said, "not in the sudoers") or has(said, "not allowed to")) return .{ .fault = .denied };
    return .{};
}

/// PAM's own words for it: "The account is locked due to 3 failed logins." and "(10 minutes left to unlock)".
pub fn locked(b: []u8, said: []const u8) ?Heard {
    if (!has(said, "account is locked")) return null;
    const later: Heard = .{ .fault = .locked, .why = "Try again later." };
    const end = std.mem.find(u8, said, " minute") orelse return later;
    var from = end;
    while (from > 0 and std.ascii.isDigit(said[from - 1])) from -= 1;
    const n = std.fmt.parseInt(u16, said[from..end], 10) catch return later;
    return .{ .fault = .locked, .why = std.fmt.bufPrint(b, "Try again in {d} minute{s}.", .{ n, if (n == 1) "" else "s" }) catch return later };
}

/// From what nmcli says, in English.
pub fn network(said: []const u8) Heard {
    if (has(said, "ecrets were required") or has(said, "assword")) return .{ .fault = .password };
    if (has(said, "imeout") or has(said, "imed out") or has(said, "IP configuration could not be reserved")) return .{ .why = "It didn’t answer in time." };
    if (has(said, "No network with SSID") or has(said, "network could not be found")) return .{ .why = "It’s out of reach." };
    return .{};
}

/// The same in the row of the network, where there is little room.
pub fn short(h: Heard) []const u8 {
    if (h.fault == .password) return "Wrong password";
    if (has(h.why, "in time")) return "No answer";
    if (has(h.why, "reach")) return "Out of reach";
    return "Couldn’t connect";
}

/// Whether a program that was told to ask nobody would only have needed a password.
pub fn wantsPassword(said: []const u8) bool {
    return has(said, "nteractive authentication") or has(said, "ccess denied") or has(said, "ermission denied") or has(said, "ot authorized");
}

test "only a password that was looked at is called wrong" {
    const t = std.testing;
    var b: [80]u8 = undefined;
    for ([_]struct { []const u8, Fault, []const u8 }{
        .{ "Sorry, try again.\nsudo: no password was provided\nsudo: 1 incorrect password attempt\n", .password, "" },
        // With its insults on.
        .{ "Your mind just hasn't been the same since the electro-shock, has it?\nsudo: 1 incorrect password attempt\n", .password, "" },
        .{ "The account is locked due to 3 failed logins.\n(10 minutes left to unlock)\nSorry, try again.\n", .locked, "Try again in 10 minutes." },
        .{ "The account is locked due to 3 failed logins.\n(1 minute left to unlock)\n", .locked, "Try again in 1 minute." },
        .{ "The account is locked due to 3 failed logins.\n", .locked, "Try again later." },
        .{ "The account is locked\n(99999999 minutes left to unlock)\n", .locked, "Try again later." },
        .{ "mia is not in the sudoers file.\n", .denied, "" },
        .{ "Sorry, user mia is not allowed to execute '/usr/bin/id' as root on box.\n", .denied, "" },
        .{ "sudo: unable to resolve host box\n", .broken, "" },
        .{ "", .broken, "" },
        // After the mark it is the other program that speaks.
        .{ mark ++ "incorrect password", .broken, "" },
    }) |c| {
        const h = sudo(&b, c[0]);
        try t.expectEqual(c[1], h.fault);
        try t.expectEqualStrings(c[2], h.why);
    }
    try t.expectEqualStrings("No answer", short(network("Error: Timeout expired (25 seconds)")));
    try t.expectEqualStrings("Out of reach", short(network("Error: No network with SSID 'Maple' found.")));
    try t.expectEqualStrings("Couldn’t connect", short(network("")));
    try t.expectEqual(.password, network("Error: Connection activation failed: (7) Secrets were required, but not provided.").fault);
    for ([_][2][]const u8{
        .{ "Error: Timeout expired (25 seconds)", "It didn’t answer in time." },
        .{ "Error: No network with SSID 'Maple' found.", "It’s out of reach." },
        .{ "Error: Connection activation failed: Unknown error", "" },
        .{ "", "" },
    }) |c| {
        const h = network(c[0]);
        try t.expectEqual(.broken, h.fault);
        try t.expectEqualStrings(c[1], h.why);
    }
    try t.expect(wantsPassword("Failed to set time zone: Interactive authentication required."));
    try t.expect(!wantsPassword("Failed to set time zone: Invalid time zone 'x'"));
}
