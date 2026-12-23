//! What the app tells the editor, already translated from the keyboard. The app owns the
//! keyboard (xkb, Compose, repeat, focus); the editor only sees these values.

/// Keys that type nothing.
pub const Named = enum {
    escape,
    enter,
    backspace,
    delete,
    tab,
    left,
    right,
    up,
    down,
    home,
    end,
    page_up,
    page_down,
    /// The app's: the editor does nothing with it.
    f1,
};

pub const Mods = packed struct(u8) {
    ctrl: bool = false,
    alt: bool = false,
    shift: bool = false,
    super: bool = false,
    _pad: u4 = 0,
};

pub const Input = union(enum) {
    /// Text the person typed, after their layout, dead keys and Compose: exactly what Insert
    /// mode would put in the document. Normal mode reads its commands from this too, so `:` on
    /// a German keyboard works. Never sent with Ctrl, Alt or Super held.
    text: []const u8,
    /// A key that types nothing (`named`), or a chord with Ctrl, Alt or Super. For a chord,
    /// `char` is the key's Latin label in lower case (`'r'` for Ctrl+R), as zui's
    /// `KeyEvent.label` gives it. Exactly one of `named` and `char` is set.
    key: Key,

    pub const Key = struct {
        named: ?Named = null,
        char: u21 = 0,
        mods: Mods = .{},
    };

    pub fn named(n: Named) Input {
        return .{ .key = .{ .named = n } };
    }
    pub fn chord(c: u21, mods: Mods) Input {
        return .{ .key = .{ .char = c, .mods = mods } };
    }
};
