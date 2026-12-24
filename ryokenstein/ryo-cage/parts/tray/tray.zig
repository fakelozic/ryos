//! Apps that go on in the background, as a part of its own: `words` is what it says and can be asked, `Client` how a
//! shell asks. The program (main.zig) is a `Part` on the session bus (host.zig).

const std = @import("std");
const line = @import("line");
const words = @import("words.zig");

pub const Part = @import("host.zig").Part;
pub const Item = words.Item;
pub const Row = words.Row;
pub const Status = words.Status;
pub const Said = words.Said;
pub const Asked = words.Asked;
pub const Click = words.Click;
pub const most = words.most;
pub const most_rows = words.most_rows;
pub const most_px = words.most_px;
pub const Client = line.Client(Said);
/// For tests.
pub const pretend = @import("pretend.zig");

/// The points of a picture that was said. Null: there is none by that number, or it isn't a whole one.
pub fn pointsOf(gpa: std.mem.Allocator, px: u16, text: []const u8) ?[]u32 {
    const decoder = std.base64.standard.Decoder;
    if (px == 0 or px > most_px) return null;
    const n = @as(usize, px) * px;
    if ((decoder.calcSizeForSlice(text) catch return null) != n * 4) return null;
    const out = gpa.alloc(u32, n) catch return null;
    decoder.decode(std.mem.sliceAsBytes(out), text) catch {
        gpa.free(out);
        return null;
    };
    return out;
}

test {
    _ = words;
    _ = @import("facts.zig");
    _ = @import("menu.zig");
    _ = @import("tests.zig");
}
