//! What the pages of Settings are called, and their signs. The start menu finds them by these too.

const Sign = @import("../signs.zig").Name;

pub const Page = enum { look, effects, type, panel, tray, wins, apps, startup, net, wired, wireless, bt, sound, screen, power, bell, clip, keys, shortcuts, mouse, time, info };

pub fn title(p: Page) []const u8 {
    return switch (p) {
        .look => "Appearance",
        .effects => "Motion",
        .type => "Text & icons",
        .panel => "Panel",
        .tray => "Background apps",
        .wins => "Windows",
        .apps => "Apps",
        .startup => "Open at login",
        .net => "Network",
        .wired => "Ethernet",
        .wireless => "Wi-Fi",
        .bt => "Bluetooth",
        .sound => "Sound",
        .screen => "Displays",
        .power => "Power",
        .bell => "Notifications",
        .clip => "Clipboard",
        .keys => "Keyboard",
        .shortcuts => "Keyboard shortcuts",
        .mouse => "Mouse & Touchpad",
        .time => "Time",
        .info => "About",
    };
}
pub fn sign(p: Page) Sign {
    return switch (p) {
        .look => .look,
        .effects => .gear,
        .type => .words,
        .panel => .panel,
        .tray, .apps, .startup => .apps,
        .wins => .windows,
        .net, .wired => .net,
        .wireless => .wifi,
        .bt => .bluetooth,
        .sound => .sound,
        .screen => .screen,
        .power => .battery,
        .bell => .bell,
        .clip => .clipboard,
        .keys, .shortcuts => .keyboard,
        .mouse => .mouse,
        .time => .time,
        .info => .info,
    };
}
