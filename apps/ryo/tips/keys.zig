//! The shortcuts a person has now. Settings knows them (`ryo-settings --shortcuts`), so none of them is written down here.

const std = @import("std");
const frame = @import("frame");
const words = frame.shared.line_words;

pub const Of = enum { desktop, windows, workspaces };
const Key = struct { id: words.Short(24), of: Of = .desktop, title: words.Short(120) = .{}, keys: words.Short(80) = .{} };
const Said = union(enum) { key: Key, done };

/// As many as anybody would read.
const most = 120;

pub const Keys = struct {
    all: [most]Key = undefined,
    len: usize = 0,

    pub fn items(k: *const Keys) []const Key {
        return k.all[0..k.len];
    }
    /// All of `text` is theirs. False: it isn't whole, and what was known stays.
    pub fn hear(k: *Keys, text: []u8) bool {
        var new: Keys = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |l| {
            if (l.len == 0) continue;
            switch (words.read(Said, @constCast(l)) catch continue) {
                .key => |x| if (new.len < most) {
                    new.all[new.len] = x;
                    new.len += 1;
                },
                .done => {
                    k.* = new;
                    return true;
                },
            }
        }
        return false;
    }
    /// "Super + Shift + S". Empty: there are none for it. Null: nobody has said.
    pub fn of(k: *const Keys, id: []const u8) ?[]const u8 {
        for (k.items()) |*x| if (std.mem.eql(u8, x.id.slice(), id)) return x.keys.slice();
        return null;
    }
};

test "what Settings says is read whole or not at all, and a line nobody knows is left out" {
    const t = std.testing;
    var k: Keys = .{};
    var good = "key id=search of=desktop title=\"Open search\" keys=\"Super + Space\"\nnews of=tomorrow\nkey id=half of=windows title=\"On one half\" keys=\"Super + ← or →\"\nkey id=lock of=desktop title=Lock keys=\"\"\ndone\n".*;
    try t.expect(k.hear(&good));
    try t.expectEqual(3, k.len);
    try t.expectEqualStrings("Super + Space", k.of("search").?);
    try t.expectEqual(Of.windows, k.items()[1].of);
    try t.expectEqualStrings("", k.of("lock").?);
    try t.expectEqual(null, k.of("nothing"));
    var half = "key id=search of=desktop title=\"Open search\" keys=\"Super + F\"\n".*;
    try t.expect(!k.hear(&half));
    try t.expectEqualStrings("Super + Space", k.of("search").?);
}
