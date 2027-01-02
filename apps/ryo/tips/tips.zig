//! What there is to know. Each tip was tried in RyOS before it was written down: a tip that isn't true is worse than none.
//!
//! In `text` and `more` a *word* between two stars is strong, `{capture}` stands for the keys a person has for that now (the
//! names are those of `ryo-settings --shortcuts`), and `[Ctrl + Z]` for keys that are the same for everybody.

const std = @import("std");
const frame = @import("frame");

pub const Place = enum {
    good,
    windows,
    typing,
    mouse,
    files,
    screenshots,
    notifications,
    sound,

    pub fn words(p: Place) []const u8 {
        return switch (p) {
            .good => "Good to know",
            .windows => "Windows",
            .typing => "Typing",
            .mouse => "Mouse",
            .files => "Files",
            .screenshots => "Screenshots",
            .notifications => "Notifications",
            .sound => "Sound",
        };
    }
    pub fn sign(p: Place) frame.Sign {
        return switch (p) {
            .good => .star,
            .windows => .copy,
            .typing => .keyboard,
            .mouse => .mouse,
            .files => .documents,
            .screenshots => .zen,
            .notifications => .bell,
            .sound => .sound,
        };
    }
};

/// Each has a picture of its own (art.zig).
pub const Id = enum {
    side_by_side,
    overview,
    move_anywhere,
    workspaces,
    pin_window,
    hanging,
    type_less,
    clipboard,
    find_pointer,
    take_colour,
    middle_paste,
    file_in_dock,
    look_first,
    two_folders,
    into_zip,
    undo_files,
    screenshot,
    whole_screen,
    draw_on_it,
    quiet,
    missed,
    wheel_volume,
    one_app_quieter,
    focus_sounds,
};

pub const Tip = struct {
    id: Id,
    place: Place,
    /// It is among the first ones too.
    good: bool = false,
    title: []const u8,
    /// What it is, in a few words.
    brief: []const u8,
    text: []const u8,
    more: []const u8 = "",
    /// What else somebody may look for.
    also: []const u8 = "",
    /// Opens a program, mostly a page of Settings. Empty: there is nothing to open.
    button: []const u8 = "",
    open: []const []const u8 = &.{},
};

const settings = "ryo-settings";

pub const all = [_]Tip{
    .{
        .id = .find_pointer,
        .place = .mouse,
        .good = true,
        .title = "Find the pointer",
        .brief = "Shake the mouse, and it grows.",
        .text = "Can’t see where the pointer is? Shake the mouse from side to side. The pointer gets large for a moment, and small again when you stop.",
        .also = "cursor arrow lost big locate",
        .button = "Mouse settings",
        .open = &.{ settings, "mouse" },
    },
    .{
        .id = .type_less,
        .place = .typing,
        .good = true,
        .title = "Type less",
        .brief = "Short words become long ones.",
        .text = "Give a long text a short name, such as *addr* for your address. Type the short name in any app and press [Space], and the long text takes its place.",
        .more = "It also works with [Enter], a full stop or a comma.",
        .also = "text replacement snippets abbreviation expand address",
        .button = "Add one",
        .open = &.{ settings, "shorts" },
    },
    .{
        .id = .file_in_dock,
        .place = .files,
        .good = true,
        .title = "Keep a file in the dock",
        .brief = "Drop it there, drag it out again.",
        .text = "Drag a file you need often onto the dock and let go. It stays there. Click it to open it, or drag it out into an app or a folder.",
        .more = "The file itself stays where it was.",
        .also = "link shortcut panel pin document",
        .button = "Open Files",
        .open = &.{"buzz"},
    },
    .{
        .id = .side_by_side,
        .place = .windows,
        .good = true,
        .title = "Two windows side by side",
        .brief = "Drag one to the edge.",
        .text = "Drag a window by its title bar to the left or right edge of the screen, and it fills that half. In a corner it takes a quarter, and at the top the whole screen.",
        .more = "With the keyboard: {half}.",
        .also = "split tile half quarter snap arrange",
        .button = "Window settings",
        .open = &.{ settings, "wins" },
    },
    .{
        .id = .screenshot,
        .place = .screenshots,
        .good = true,
        .title = "Take a screenshot",
        .brief = "The screen, a window or a part.",
        .text = "Press {capture}, and the screen stands still. Drag over the part you want and press [Enter]. Or choose *Window* or *Screen*, and click.",
        .more = "The picture is copied, and saved in Pictures, in the folder Screenshots.",
        .also = "capture print picture of the screen grab area",
        .button = "Change the keys",
        .open = &.{ settings, "shortcuts" },
    },
    .{
        .id = .quiet,
        .place = .notifications,
        .good = true,
        .title = "Peace and quiet",
        .brief = "Choose who still gets through.",
        .text = "Click the bell in the panel and turn on *Do not disturb*. Notifications then wait in the list and don’t show up on the screen.",
        .more = "In Settings you can let a few apps through all the same.",
        .also = "do not disturb silence mute messages notifications off focus",
        .button = "Notification settings",
        .open = &.{ settings, "bell" },
    },
    .{
        .id = .overview,
        .place = .windows,
        .title = "See every window",
        .brief = "All of them side by side.",
        .text = "Press {overview}, and all open windows lie side by side. Click the one you want.",
        .more = "To go through them one by one, hold [Alt] and press [Tab].",
        .also = "overview expose mission control switch find alt tab",
        .button = "Window settings",
        .open = &.{ settings, "wins" },
    },
    .{
        .id = .move_anywhere,
        .place = .windows,
        .title = "Move windows with Super",
        .brief = "Hold it, and drag anywhere.",
        .text = "Hold [Super] and drag a window with the mouse. You can take it anywhere, not only by its title bar. With the right mouse button you change its size.",
        .more = "Super is the key with the Windows sign on most keyboards.",
        .also = "resize size drag meta windows key",
        .button = "Window settings",
        .open = &.{ settings, "wins" },
    },
    .{
        .id = .workspaces,
        .place = .windows,
        .title = "A space for each task",
        .brief = "Each has its own windows.",
        .text = "Each dot in the panel is a workspace with windows of its own. Click one to go there.",
        .more = "With the keyboard: {space}. To send the window in use there: {space-send}.",
        .also = "workspace virtual desktop desktops separate",
        .button = "Panel settings",
        .open = &.{ settings, "panel" },
    },
    .{
        .id = .pin_window,
        .place = .windows,
        .title = "Keep a window in front",
        .brief = "With the pin in the panel.",
        .text = "Click the pin in the panel, and the window you are using stays in front of all others. Its app’s icon then stands beside the pin. Click that icon to let the window go again.",
        .also = "always on top above stay pin",
        .button = "Panel settings",
        .open = &.{ settings, "panel" },
    },
    .{
        .id = .hanging,
        .place = .windows,
        .title = "End an app that hangs",
        .brief = "Press the keys, then click it.",
        .text = "An app doesn’t answer any more? Press {end}, then click its window. Press [Escape] instead if you change your mind.",
        .more = "What wasn’t saved in that app is lost.",
        .also = "kill force quit frozen not responding stuck crash",
        .button = "Open System Monitor",
        .open = &.{"watchtower"},
    },
    .{
        .id = .clipboard,
        .place = .typing,
        .title = "Paste something older",
        .brief = "The list of what you copied.",
        .text = "Copied two things one after the other? Press {clipboard} and click the one you need. It is pasted into the app you are using.",
        .more = "Type to find something in the list.",
        .also = "clipboard history copy paste older",
        .button = "Clipboard settings",
        .open = &.{ settings, "clip" },
    },
    .{
        .id = .take_colour,
        .place = .mouse,
        .title = "Take a colour",
        .brief = "Any that is on the screen.",
        .text = "Press {colour} and click a colour anywhere on the screen. Its number is copied, ready to paste.",
        .also = "color picker pipette eyedropper hex",
        .button = "Keyboard shortcuts",
        .open = &.{ settings, "shortcuts" },
    },
    .{
        .id = .middle_paste,
        .place = .mouse,
        .title = "Copy without a key",
        .brief = "Mark it, and press the wheel.",
        .text = "Mark some text with the mouse. Then press the mouse wheel where the text should go, and it is there.",
        .more = "What you copied with [Ctrl + C] stays as it was.",
        .also = "middle click primary selection paste wheel button",
        .button = "Mouse settings",
        .open = &.{ settings, "mouse" },
    },
    .{
        .id = .look_first,
        .place = .files,
        .title = "Look before you open",
        .brief = "Press Space on a file.",
        .text = "Click a file in Files once and press [Space]. You see what is in it, without opening an app. [Space] closes it again.",
        .also = "preview quick look picture view",
        .button = "Open Files",
        .open = &.{"buzz"},
    },
    .{
        .id = .two_folders,
        .place = .files,
        .title = "Two folders in one window",
        .brief = "Drag from one to the other.",
        .text = "Press [F3] in Files, and a second folder opens beside the first. Drag files across, or press [Tab] to go from one to the other.",
        .also = "split view dual pane copy move",
        .button = "Open Files",
        .open = &.{"buzz"},
    },
    .{
        .id = .into_zip,
        .place = .files,
        .title = "Look into a zip file",
        .brief = "It opens like a folder.",
        .text = "Open a zip file, and you see what is in it. Drag out only what you need, or press *Extract* for everything.",
        .more = "To make one, mark some files, click with the right button and choose *Compress*.",
        .also = "archive rar 7z tar unpack extract compress",
        .button = "Open Files",
        .open = &.{"buzz"},
    },
    .{
        .id = .undo_files,
        .place = .files,
        .title = "Take it back",
        .brief = "Undo works in Files too.",
        .text = "Moved a file to the wrong folder, gave it a wrong name, or deleted it? Press [Ctrl + Z] in Files, and it is as it was.",
        .also = "undo delete restore trash mistake",
        .button = "Open Files",
        .open = &.{"buzz"},
    },
    .{
        .id = .whole_screen,
        .place = .screenshots,
        .title = "The whole screen at once",
        .brief = "One press, and it is saved.",
        .text = "Press {print-screen} for a picture of the whole screen, without choosing anything. {print-window} takes only the window you are using.",
        .also = "screenshot print full window fast",
    },
    .{
        .id = .draw_on_it,
        .place = .screenshots,
        .title = "Draw on a screenshot",
        .brief = "Arrows, words and more.",
        .text = "Press {capture} and choose a part of the screen. Beside it are an arrow, a box, a pen, a marker and words. *Hide* covers what nobody should read.",
        .more = "Later too: press *Draw* in the message about the screenshot.",
        .also = "annotate edit arrow text blur hide censor marker",
        .button = "Change the keys",
        .open = &.{ settings, "shortcuts" },
    },
    .{
        .id = .missed,
        .place = .notifications,
        .title = "See what you missed",
        .brief = "They wait behind the bell.",
        .text = "Click the bell in the panel, or press {news}. Every notification you haven’t looked at is there, the newest first.",
        .also = "history missed messages list bell",
        .button = "Notification settings",
        .open = &.{ settings, "bell" },
    },
    .{
        .id = .wheel_volume,
        .place = .sound,
        .title = "Louder with the wheel",
        .brief = "Over the speaker in the panel.",
        .text = "Put the pointer on the speaker in the panel and turn the mouse wheel. The sound gets louder or quieter, without opening anything.",
        .also = "volume speaker scroll",
        .button = "Sound settings",
        .open = &.{ settings, "sound" },
    },
    .{
        .id = .one_app_quieter,
        .place = .sound,
        .title = "Make one app quieter",
        .brief = "Each app has its own volume.",
        .text = "Click the speaker in the panel and choose *Applications*. Every app that plays something has a slider of its own there.",
        .also = "volume mixer per app music browser",
        .button = "Volume by app",
        .open = &.{ settings, "mixer" },
    },
    .{
        .id = .focus_sounds,
        .place = .sound,
        .title = "A sound to work with",
        .brief = "Round and round, no gap.",
        .text = "Focus Sounds plays a quiet sound of your own again and again, and you don’t hear where it begins. Put a file that ends in *.opus* into your Music folder, in the folder *lull*.",
        .more = "In the app, press [T] for a timer that stays above your windows.",
        .also = "lull noise rain concentrate focus timer pomodoro relax",
        .button = "Open Focus Sounds",
        .open = &.{"lull"},
    },
};

pub fn of(id: Id) *const Tip {
    for (&all) |*x| if (x.id == id) return x;
    unreachable;
}

test "every tip is there once, each place has some, and its words are whole" {
    const t = std.testing;
    var seen: std.EnumSet(Id) = .empty;
    var count: std.EnumArray(Place, usize) = .initFill(0);
    for (&all) |*x| {
        try t.expect(!seen.contains(x.id));
        seen.insert(x.id);
        try t.expect(x.place != .good);
        count.getPtr(x.place).* += 1;
        if (x.good) count.getPtr(.good).* += 1;
        for ([_][]const u8{ x.text, x.more }) |w| {
            try t.expectEqual(0, std.mem.countScalar(u8, w, '*') % 2);
            try t.expectEqual(std.mem.countScalar(u8, w, '{'), std.mem.countScalar(u8, w, '}'));
            try t.expectEqual(std.mem.countScalar(u8, w, '['), std.mem.countScalar(u8, w, ']'));
            if (w.len > 0) try t.expect(w[w.len - 1] == '.');
        }
        try t.expect(x.brief[x.brief.len - 1] == '.' and x.title[x.title.len - 1] != '.');
        try t.expect((x.open.len > 0) == (x.button.len > 0));
    }
    try t.expectEqual(std.enums.values(Id).len, seen.count());
    for (std.enums.values(Place)) |p| try t.expect(count.get(p) > 0);
    // The first page is full, and no more.
    try t.expectEqual(6, count.get(.good));
}
