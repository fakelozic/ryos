//! What `ryo-tray` says and can be asked: which apps go on in the background, their icons, and their menus.

const line = @import("line");

/// More apps in the background are not looked at.
pub const most = 32;
pub const most_rows = 200;
/// No picture is larger: it has to fit into a line.
pub const most_px = 96;

pub const Status = enum { passive, active, attention };

/// One app. Its pictures are named: a file, or a name in `folder` or in the theme. One it gave as points has a
/// number instead, and is asked for by it (`picture`); 0 is none.
pub const Item = struct {
    /// The same for as long as the app is there, also when the part begins anew.
    number: u32,
    /// The name of its .desktop file. If it has none (`known`), what it calls itself.
    app: []const u8,
    known: bool,
    /// What it says it is called, the best first.
    title: []const u8 = "",
    status: Status = .active,
    /// It has a menu; `only_menu`: a click is to open that.
    menu: bool = false,
    only_menu: bool = false,
    folder: []const u8 = "",
    icon: []const u8 = "",
    icon_points: u64 = 0,
    /// Shown instead while it wants to be looked at, and over the other.
    alert: []const u8 = "",
    alert_points: u64 = 0,
    over: []const u8 = "",
    over_points: u64 = 0,
};

/// A row of a menu. Those that aren't to be seen aren't told.
pub const Row = struct {
    id: i32,
    /// The row it is under, or 0.
    parent: i32,
    words: []const u8 = "",
    /// It can't be chosen now.
    off: bool = false,
    /// A line is above it.
    line: bool = false,
    /// Whether it can be on, and whether it is.
    mark: enum { none, off, on } = .none,
    /// More rows are under it.
    sub: bool = false,
    icon: []const u8 = "",
    points: u64 = 0,
};

pub const Said = union(enum) {
    /// Every app there is, in the order they came, and then `done`.
    item: Item,
    done,
    /// The menu this guest opened: its rows, and then `menu`. Again whenever the app changes it.
    row: Row,
    menu: struct { item: u32 },
    /// It can't do what a click means. All it has is its menu.
    only_menu: struct { item: u32 },
    /// A picture that was asked for, `px` high and wide: base64, four bytes for each point (blue, green, red, and how
    /// solid it is).
    picture: struct { id: u64, px: u16, points: []const u8 },
};

pub const Asked = union(enum) {
    /// How large pictures are wanted: those of apps, and those in menus.
    size: struct { item: u16, row: u16 },
    picture: struct { id: u64 },
    /// The left button and the middle one. `x`, `y`: where on the screen. With `token` the app may bring its window
    /// to the front.
    activate: Click,
    secondary: Click,
    scroll: struct { item: u32, by: i32 },
    /// Its menu is opened: rows come. One that draws its own does that at this place.
    menu: struct { item: u32, x: i32, y: i32 },
    /// Somebody goes to the rows under this one.
    under: struct { item: u32, row: i32 },
    choose: struct { item: u32, row: i32, token: ?[]const u8 },
    closed: struct { item: u32 },
};
pub const Click = struct { item: u32, x: i32, y: i32, token: ?[]const u8 };
