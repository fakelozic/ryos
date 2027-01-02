//! What `ryo-faults --lines` says: every fault of the last month once, with how often it was. A program that shows them
//! reads that, a line each, in the language all parts speak (../line).

/// So far back it looks. The log of the system is kept as long (os/files/etc/systemd/journald.conf.d in RyOS).
pub const days = 31;
/// The last seven days first, and everything older than three weeks last.
pub const weeks = 4;
/// Faults that are told apart. What comes beyond that is only counted.
pub const most = 400;

pub const Kind = enum {
    /// The system ended it, because it did something it may not.
    crash,
    /// It goes on, and said that something went wrong.
    said,
};

pub const Fault = struct {
    /// The name of the program, such as ryo-panel.
    program: []const u8,
    kind: Kind,
    /// It is one of ours. Of any other program only its crashes are told.
    ours: bool,
    count: u32,
    /// Seconds since 1970.
    first: i64,
    last: i64,
    /// How often in each week: "0,1,4,2", the last one first.
    by_week: []const u8,
    /// Which RyOS it was when it happened first and last. Empty: not known.
    since: []const u8 = "",
    release: []const u8 = "",
    /// How it ended (SIGSEGV), and its last words if it had any; or what it said. Without what is a person's own.
    text: []const u8 = "",
    /// Where in the program, the innermost first: "ryo-panel+0x1f2a0, ryo-panel+0x8810".
    where: []const u8 = "",
};

pub const Said = union(enum) {
    /// The log was read from here on.
    from: struct { at: i64 },
    fault: Fault,
    /// So many were more than could be told apart.
    more: struct { count: u32 },
    done,
};
