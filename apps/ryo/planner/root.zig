//! What Calendar and Reminders draw in the same way, and what both do with an entry: the sheet it is changed in, its row, a
//! small month, and the lists with their colours.

pub const Desk = @import("desk.zig").Desk;
pub const toneOf = @import("desk.zig").toneOf;
pub const Sheet = @import("sheet.zig").Sheet;
pub const usual_long = @import("sheet.zig").usual_long;
pub const usual_bell = @import("sheet.zig").usual_bell;
pub const Lists = @import("lists.zig").Lists;
pub const month = @import("month.zig");
pub const row = @import("row.zig");

test {
    _ = @import("desk.zig");
    _ = @import("sheet.zig");
    _ = month;
}
