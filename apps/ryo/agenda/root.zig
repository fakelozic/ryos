//! Entries and reminders: how they are kept, when they come, and which of them are due. Calendar and Reminders show them,
//! and `ryo-agenda` tells of them and rings, without a window. Nothing in here draws.
//!
//! They are kept as every other calendar program for Linux keeps them: a folder for each list in
//! `~/.local/share/calendars`, in it a file for each entry (`.ics`), its colour and its name beside them ("vdir").

pub const ics = @import("ics.zig");
pub const repeat = @import("repeat.zig");
pub const times = @import("times.zig");

pub const entry = @import("entry.zig");

pub const store = @import("store.zig");

pub const say = @import("say.zig");

pub const due = @import("due.zig");
pub const edit = @import("edit.zig");
pub const bring = @import("bring.zig");
pub const words = @import("words.zig");
pub const ring = @import("ring.zig");
pub const plan = @import("plan.zig");

test {
    _ = ics;
    _ = repeat;
    _ = times;
    _ = entry;
    _ = store;
    _ = say;
    _ = due;
    _ = edit;
    _ = bring;
    _ = words;
    _ = ring;
    _ = plan;
}
