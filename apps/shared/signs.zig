//! The small signs on buttons, places and menu lines of Files and Text Editor: SVG path data on a 24 × 24 field, made into
//! points while compiling.
//!
//! One look for both, and of one family with the signs on the panel: thin lines in one colour, and a body filled softly
//! with the same colour, so that a folder is a thing and an arrow is only an arrow. They never take a second colour.
//! What only points somewhere, or does something without being a thing, has no body.
//!
//! They are shown 16 pixels wide, so their lines lie in the middle of one of those: at 1.5 × n + 0.75
//! (2.25, 3.75, … 21.75). None of these is the middle of the field, so an arrow's stem stands half a
//! pixel left of it. Corners have a radius of 2.25. At other scales zui moves the lines onto pixels.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;

/// A window's or a screen's outline, for the symbols that are one.
const frame = "M4.5 3.75h15a2.25 2.25 0 0 1 2.25 2.25v12a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25";
const folder = "M2.25 18V6a2.25 2.25 0 0 1 2.25-2.25h4.3q1.2 0 1.9.9l1.6 2.1h7.2a2.25 2.25 0 0 1 2.25 2.25v9a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25";
const front = "M10.5 8.25H18a2.25 2.25 0 0 1 2.25 2.25V18a2.25 2.25 0 0 1-2.25 2.25h-7.5a2.25 2.25 0 0 1-2.25-2.25v-7.5a2.25 2.25 0 0 1 2.25-2.25z";
/// The sheet in front, and what shows of the one behind it.
const sheets = "M10.5 8.25H18a2.25 2.25 0 0 1 2.25 2.25V18a2.25 2.25 0 0 1-2.25 2.25h-7.5a2.25 2.25 0 0 1-2.25-2.25v-7.5a2.25 2.25 0 0 1 2.25-2.25M15.75 8.25V6a2.25 2.25 0 0 0-2.25-2.25H6a2.25 2.25 0 0 0-2.25 2.25v7.5a2.25 2.25 0 0 0 2.25 2.25h2.25";

const crate = "M6.75 9.75H4.5a1.5 1.5 0 0 0-1.5 1.5v7.5a1.5 1.5 0 0 0 1.5 1.5h13.5a1.5 1.5 0 0 0 1.5-1.5v-7.5a1.5 1.5 0 0 0-1.5-1.5h-2.25M3 15.75h4.5q.75 2.25 3.75 2.25q3 0 3.75-2.25h4.5";

const sheet = "M12.75 2.25H7.5a2.25 2.25 0 0 0-2.25 2.25v15a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V8.25zM12.75 2.25v6h6";
const flap = "M2.25 18l2.5-6.200q.55-1.300 1.950-1.300h13.400q1.900 0 1.300 1.800l-2 6.200q-.55 1.750-2.400 1.750H4.500a2.25 2.25 0 0 1-2.25-2.25";

const Drawn = struct { line: []const u8, soft: []const u8 };
/// All it encloses is its body. Lines in it must be single ones: a bent one would enclose something too.
fn whole(comptime d: []const u8) Drawn {
    return .{ .line = d, .soft = d };
}
fn body(comptime d: []const u8, comptime soft: []const u8) Drawn {
    return .{ .line = d, .soft = soft };
}

const outlines = .{
    .back = "M15 5l-7 7 7 7",
    .forward = "M9 5l7 7-7 7",
    .up = "M5.25 10.5l6-6 6 6M11.25 4.5v15",
    .down = "M5.25 13.5l6 6 6-6M11.25 19.5v-15",
    .expand = "M5 9l7 7 7-7",
    .close = "M6 6l12 12M18 6L6 18",
    .sidebar = body(frame ++ "M8.25 3.75v16.5", "M2.25 3.75h6v16.5h-6z"),
    .search = body("M17.25 10.5a6.75 6.75 0 1 1-13.5 0 6.75 6.75 0 1 1 13.5 0M15.5 15.5l5.5 5.5", "M17.25 10.5a6.75 6.75 0 1 1-13.5 0 6.75 6.75 0 1 1 13.5 0"),
    .folder = whole(folder),
    .new_folder = whole(folder ++ "M8.25 14.25h6m-3-3v6"),
    .list = "M8.25 3.75h12M8.25 11.25h12M8.25 18.75h12M3.75 3.75h.1M3.75 11.25h.1M3.75 18.75h.1",
    .grid = whole("M3.75 3.75h6v6h-6zM14.25 3.75h6v6h-6zM3.75 14.25h6v6h-6zM14.25 14.25h6v6h-6z"),
    .home = body("M2.25 11.25L12 3l9.75 8.25M5.25 9v9a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V9M9.75 20.25v-6h4.5v6", "M5.25 8.6L12 3l6.75 5.6v9.4a2.25 2.25 0 0 1-2.25 2.25h-9a2.25 2.25 0 0 1-2.25-2.25z"),
    .recent = whole("M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 6.8V12l3.3 2.1"),
    .star = whole("M12.00 2.90L14.59 9.04L21.23 9.60L16.18 13.96L17.70 20.45L12.00 17.00L6.30 20.45L7.82 13.96L2.77 9.60L9.41 9.04z"),
    .pin = whole("M7.8 3h8.4l-1.200 6.600 3.360 3.360a.84.84 0 0 1-.6 1.440H6.240a.84.84 0 0 1-.6-1.440L9 9.600ZM12 14.400v6.600"),
    .desktop = whole("M4.5 3.75h15a2.25 2.25 0 0 1 2.25 2.25v7.5a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25M12 15.75v4.5M8.25 20.25h7.5"),
    .documents = whole("M12.75 2.25H7.5a2.25 2.25 0 0 0-2.25 2.25v15a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V8.25zM12.75 2.25v6h6M9.4 12.75h5.2M9.4 17.25h5.2"),
    .downloads = "M11.25 3v11.6M6 9.75L11.25 15l5.25-5.25M2.25 15.75V18a2.25 2.25 0 0 0 2.25 2.25H18a2.25 2.25 0 0 0 2.25-2.25v-2.25",
    .pictures = whole("M6 3.75h12a2.25 2.25 0 0 1 2.25 2.25v12a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25M5.25 20.25l9-9 6 6M9.64 8.36a.9 .9 0 1 1-1.28 1.28 .9 .9 0 1 1 1.28-1.28M9 9h.1"),
    .music = body("M8.25 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0V5.25l12-2.25v12.75a3 3 0 1 1-6 0 3 3 0 1 1 6 0", "M8.25 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0M20.25 15.75a3 3 0 1 1-6 0 3 3 0 1 1 6 0"),
    .videos = whole(frame ++ "M9.75 8.25l6 3.75-6 3.75z"),
    .code = "M7 7l-5 5 5 5M17 7l5 5-5 5M14 4l-4 16",
    .trash = whole("M3 6.75h18M8.25 6.75V4.5a2.25 2.25 0 0 1 2.25-2.25h3a2.25 2.25 0 0 1 2.25 2.25v2.25M5.25 6.75V19.5a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V6.75M9.75 11.25v6M14.25 11.25v6"),
    .disk = whole("M2.25 11.25l2.8-6q.7-1.5 2.3-1.5h9.3q1.6 0 2.3 1.5l2.8 6V18a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25zM2.25 11.25h19.5M6.75 15.75h.1M9.75 15.75h.1"),
    // A box, and what goes into it or comes out.
    .compress = "M11.25 2.25v9M7.5 7.5l3.75 3.75L15 7.5" ++ crate,
    .extract = "M11.25 11.25v-9M7.5 6l3.75-3.75L15 6" ++ crate,
    .copy = body(sheets, front),
    .paste = whole("M8.25 3.75H7.5a2.25 2.25 0 0 0-2.25 2.25v13.5a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V6a2.25 2.25 0 0 0-2.25-2.25h-.75M8.25 2.25h7.5v4.5h-7.5zM9.4 12.75h5.2M9.4 17.25h2.6"),
    .edit = body("M3.75 20.25l1-4.3L16 4.7q1.4-1.4 2.85 0l.45.45q1.4 1.45 0 2.85L8.05 19.25zM13.5 20.25h6.75", "M3.75 20.25l1-4.3L16 4.7q1.4-1.4 2.85 0l.45.45q1.4 1.45 0 2.85L8.05 19.25z"),
    .show = body("M2 12Q12-3 22 12 12 27 2 12M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0", "M2 12Q12-3 22 12 12 27 2 12"),
    .restore = "M3.75 5.25v6h6M3.75 11.25a8.3 8.3 0 1 1 2 7",
    .check = "M4 12l5 5L20 6",
    .sort = "M3.75 5.25h9M3.75 11.25h6M3.75 17.25h3M17.25 5.25v13.5M13.5 15l3.75 3.75L21 15",
    .more = "M5 12h.01M12 12h.01M19 12h.01",
    .cut = "M5.3 3.05h1.5a2.25 2.25 0 0 1 2.25 2.25v1.5a2.25 2.25 0 0 1-2.25 2.25h-1.5a2.25 2.25 0 0 1-2.25-2.25v-1.5a2.25 2.25 0 0 1 2.25-2.25M5.3 15.05h1.5a2.25 2.25 0 0 1 2.25 2.25v1.5a2.25 2.25 0 0 1-2.25 2.25h-1.5a2.25 2.25 0 0 1-2.25-2.25v-1.5a2.25 2.25 0 0 1 2.25-2.25M8.4 8.4L19.55 19.55M8.4 15.7L19.55 4.55",
    .terminal = whole(frame ++ "M6.75 9l3 3-3 3M12.75 15.75h4.5"),
    .window = whole(frame ++ "M2.25 8.25h19.5"),
    .copy_path = body(sheets ++ "M12.6 17l3.3-5.5", front),
    .info = whole("M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 11.2v5.4M12 7.6l.01.01"),
    .person = whole("M11.45 3.45h1.1a3.25 3.375 0 0 1 3.25 3.375v1.1a3.25 3.375 0 0 1-3.25 3.375h-1.1a3.25 3.375 0 0 1-3.25-3.375v-1.1a3.25 3.375 0 0 1 3.25-3.375M3.55 21.75v-2.3a6 3.9 0 0 1 6-3.9h4.9a6 3.9 0 0 1 6 3.9v2.3"),
    .people = body("M9.05 3.45h1.1a3.3 3.375 0 0 1 3.3 3.375v1.1a3.3 3.375 0 0 1-3.3 3.375h-1.1a3.3 3.375 0 0 1-3.3-3.375v-1.1a3.3 3.375 0 0 1 3.3-3.375M2.85 21.75v-2.3a5.25 3.9 0 0 1 5.25-3.9h3a5.25 3.9 0 0 1 5.25 3.9v2.3M16.5 3.75a3.85 3.7 0 0 1 2.4 3.075v1.1a3.85 3.7 0 0 1-2.4 3.075M18.6 15.8q3.15.9 3.15 3.65v2.3", "M9.05 3.45h1.1a3.3 3.375 0 0 1 3.3 3.375v1.1a3.3 3.375 0 0 1-3.3 3.375h-1.1a3.3 3.375 0 0 1-3.3-3.375v-1.1a3.3 3.375 0 0 1 3.3-3.375M2.85 21.75v-2.3a5.25 3.9 0 0 1 5.25-3.9h3a5.25 3.9 0 0 1 5.25 3.9v2.3z"),
    .globe = whole("M11.05 3.55h.6a8.8 8.8 0 0 1 8.8 8.8v.6a8.8 8.8 0 0 1-8.8 8.8h-.6a8.8 8.8 0 0 1-8.8-8.8v-.6a8.8 8.8 0 0 1 8.8-8.8M2.25 12.65h18.2M11.35 3.55a4 9.1 0 0 1 4 9.1 4 9.1 0 0 1-4 9.1 4 9.1 0 0 1-4-9.1 4 9.1 0 0 1 4-9.1"),
    .link = "M7 17L17.25 6.75M8.25 6.75h9v9",
    .split = body(frame ++ "M11.25 3.75v16.5", "M11.25 3.75h10.5v16.5h-10.5z"),
    .minus = "M4.5 11.25h13.5",
    .plus = "M11.25 4.5v13.5M4.5 11.25h13.5",
    .usb = whole("M6.75 9.75h10.5v9.75a2.25 2.25 0 0 1-2.25 2.25h-6a2.25 2.25 0 0 1-2.25-2.25zM8.25 9.75V2.25h7.5v7.5M11.25 5.25h1.5"),
    .card = whole("M7.5 2.25h6.3q.9 0 1.6.65l2.7 2.6q.65.65.65 1.55V19.500a2.25 2.25 0 0 1-2.25 2.25h-9a2.25 2.25 0 0 1-2.25-2.25v-15a2.25 2.25 0 0 1 2.25-2.25M9.75 5.25v3M12.75 5.25v3"),
    .disc = whole("M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M14.250 12a2.250 2.250 0 1 1-4.500 0 2.250 2.250 0 1 1 4.500 0"),
    .lock = body("M6.750 9.750h10.500a2.250 2.250 0 0 1 2.250 2.250v6.750a2.250 2.250 0 0 1-2.250 2.250H6.750a2.250 2.250 0 0 1-2.250-2.250V12a2.250 2.250 0 0 1 2.250-2.250M8.250 9.750V6.750a3.750 3.750 0 0 1 7.500 0v3", "M4.5 9.75h15v11.25h-15z"),
    .phone = whole("M9 2.25h6a2.25 2.25 0 0 1 2.25 2.25v15a2.25 2.25 0 0 1-2.25 2.25H9a2.25 2.25 0 0 1-2.25-2.25v-15a2.25 2.25 0 0 1 2.25-2.25M11.25 18.75h1.5"),
    .eject = body("M12 4.5l7.5 8.25h-15zM4.5 18.75h15", "M12 4.5l7.5 8.25h-15z"),
    .outside = "M13.5 3.75h6.75v6.75M20.25 3.75l-9 9M18.75 14.25V18a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V7.5a2.25 2.25 0 0 1 2.25-2.25h3.75",
    // Text Editor's own.
    .opened = body("M2.25 18V6a2.25 2.25 0 0 1 2.25-2.25h4.3q1.2 0 1.9.9l1.6 2.1h5.7a2.25 2.25 0 0 1 2.25 2.25v1.5" ++ flap, flap),
    .new_file = whole(sheet ++ "M12 11.25v6M9 14.25h6"),
    .markdown = whole(frame ++ "M7.5 15.75v-7.5M7.5 8.25l4.5 4.5M12 12.75l4.5-4.5M16.5 8.25v7.5"),
    .help = whole("M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 16.8v.1M9.6 9.6a2.4 2.4 0 1 1 3.6 2.1q-1.2.7-1.2 2.0"),
    .collapse = "M5 16l7-7 7 7",
    .sun = body("M16.5 12a4.5 4.5 0 1 1-9 0 4.5 4.5 0 1 1 9 0M12 2.25v1.5M12 20.25v1.5M2.25 12h1.5M20.25 12h1.5M5.1 5.1l1.1 1.1M17.8 17.8l1.1 1.1M5.1 18.900l1.1-1.1M17.8 6.200l1.1-1.1", "M16.5 12a4.5 4.5 0 1 1-9 0 4.5 4.5 0 1 1 9 0"),
    .moon = whole("M20.700 14.100A9 9 0 0 1 9.900 3.300a9 9 0 1 0 10.800 10.800z"),
    .zen = "M9 3.75H6a2.25 2.25 0 0 0-2.25 2.25v3M3.75 15v3a2.25 2.25 0 0 0 2.25 2.25h3M15 20.25h3a2.25 2.25 0 0 0 2.25-2.25v-3M20.25 9V6a2.25 2.25 0 0 0-2.25-2.25h-3",
    // The parts of a computer, for System Information.
    .processor = whole("M7.5 5.25h7.5a2.25 2.25 0 0 1 2.25 2.25v7.5a2.25 2.25 0 0 1-2.25 2.25h-7.5a2.25 2.25 0 0 1-2.25-2.25v-7.5a2.25 2.25 0 0 1 2.25-2.25M8.25 5.25v-3M14.25 5.25v-3M8.25 20.25v-3M14.25 20.25v-3M5.25 8.25h-3M5.25 14.25h-3M20.25 8.25h-3M20.25 14.25h-3"),
    .memory = whole("M3.75 5.25h16.5a1.5 1.5 0 0 1 1.5 1.5v7.5a1.5 1.5 0 0 1-1.5 1.5H3.75a1.5 1.5 0 0 1-1.5-1.5v-7.5a1.5 1.5 0 0 1 1.5-1.5M8.25 8.25v4.5M15.75 8.25v4.5M5.25 15.75v3M9.75 15.75v3M14.25 15.75v3M18.75 15.75v3"),
    .graphics = body("M2.25 3.75v16.5M2.25 6.75h17.25a2.25 2.25 0 0 1 2.25 2.25v6a2.25 2.25 0 0 1-2.25 2.25H2.25M17.25 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0M6.75 17.25v3M9.75 17.25v3", "M2.25 6.75h17.25a2.25 2.25 0 0 1 2.25 2.25v6a2.25 2.25 0 0 1-2.25 2.25H2.25z"),
    .ports = body("M11.25 2.25v14.25M8.25 5.25l3-3 3 3M11.25 15.750l-4.500-2.250q-1.500-.75-1.500-2.250v-.75M11.25 12.750l4.500-2.250q1.500-.75 1.500-2.250v-.75M13.5 18.750a2.250 2.250 0 1 1-4.500 0 2.250 2.250 0 1 1 4.500 0M6.750 9a1.500 1.500 0 1 1-3 0 1.500 1.500 0 1 1 3 0M15.750 4.500h3v3h-3z", "M13.5 18.750a2.250 2.250 0 1 1-4.500 0 2.250 2.250 0 1 1 4.500 0"),
    .network = whole("M8.25 2.25h6v6h-6zM2.25 15.75h6v6h-6zM14.25 15.75h6v6h-6zM11.25 8.25v3.75M5.25 15.75V12h12v3.75"),
    .wifi = "M2.25 9.500a14 14 0 0 1 19.500 0M5.600 13a9.200 9.200 0 0 1 12.800 0M9 16.400a4.300 4.300 0 0 1 6 0M12 19.800h.01",
    .bluetooth = "M6 7.500L16.500 16.500l-5.250 5.250V2.250L16.500 7.500 6 16.500",
    .sound = body("M2.25 9h3.750l5.250-4.500v15L6 15H2.25zM14.700 8.700a4.700 4.700 0 0 1 0 6.600M17.700 5.700a9 9 0 0 1 0 12.600", "M2.25 9h3.750l5.250-4.500v15L6 15H2.25z"),
    .power = whole("M13.500 2.250L5.250 13.500h6l-1.500 8.250L18 10.500h-6z"),
    .chip = body("M6 3.75h12a2.25 2.25 0 0 1 2.25 2.25v12a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25M8.25 8.25h7.500v7.500h-7.500z", "M8.25 8.25h7.500v7.500h-7.500z"),
    .mouse = whole("M12 2.25a5.25 5.25 0 0 1 5.25 5.25v9a5.25 5.25 0 0 1-10.500 0v-9a5.25 5.25 0 0 1 5.25-5.25M12 6.750v3"),
    .keyboard = whole("M4.5 5.25h15a2.25 2.25 0 0 1 2.25 2.25v9a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25v-9a2.25 2.25 0 0 1 2.25-2.25M6.750 9.750h.1M10.200 9.750h.1M13.700 9.750h.1M17.150 9.750h.1M8.25 14.25h7.500"),
    // For Calendar, Reminders, Disks and Tips.
    .calendar = whole("M6 5.25h12a2.25 2.25 0 0 1 2.25 2.25V18a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V7.5a2.25 2.25 0 0 1 2.25-2.25M3.75 9.750h16.500M8.25 2.25v4.500M15.750 2.25v4.500"),
    .repeat = "M5.25 10.500a7 7 0 0 1 12.400-3.200M18.750 13.500a7 7 0 0 1-12.400 3.200M18 3v4.500h-4.500M6 21v-4.500h4.500",
    .heart = whole("M12 20.250Q3.750 14.600 3 10.200A4.600 4.600 0 0 1 12 7.200a4.600 4.600 0 0 1 9 3Q20.250 14.600 12 20.250z"),
    .bell = whole("M4.500 17.250q1.500-1.500 1.500-3.750V9.750a6 6 0 0 1 12 0v3.750q0 2.250 1.500 3.750zM10.500 20.250h3"),
};

pub const Name = std.meta.FieldEnum(@TypeOf(outlines));

const field = 24;
const most = 128;

/// Where the pen has been: the points, and where each stroke of the pen ends in them.
const Outline = struct {
    points: [most][2]f32 = undefined,
    count: u32 = 0,
    ends: [16]u32 = undefined,
    strokes: u32 = 0,

    fn add(o: *Outline, p: [2]f32) void {
        o.points[o.count] = p;
        o.count += 1;
    }
    fn lift(o: *Outline) void {
        if (o.count == (if (o.strokes == 0) 0 else o.ends[o.strokes - 1])) return;
        o.ends[o.strokes] = o.count;
        o.strokes += 1;
    }
};

const Sign = struct { line: Outline, soft: ?Outline = null };

const table = made: {
    @setEvalBranchQuota(2_000_000);
    var t: std.EnumArray(Name, Sign) = .initUndefined();
    for (std.enums.values(Name)) |n| {
        const d = @field(outlines, @tagName(n));
        t.set(n, if (@TypeOf(d) == Drawn) .{ .line = trace(d.line), .soft = trace(d.soft) } else .{ .line = trace(d) });
    }
    break :made t;
};

/// How much of its colour a body has.
const softly = 0.22;

fn styleOf(n: Name, wide: f32, color: draw.Color, scale: f32) draw.canvas.PathStyle {
    const width: f32 = switch (n) {
        .more => 3.6,
        .link => 3.2,
        else => 1.75,
    };
    return .{ .stroke = color, .stroke_width = width * wide / field, .sharp = sharpness(n, width * wide / field * scale) };
}
fn softOf(style: draw.canvas.PathStyle, color: draw.Color) draw.canvas.PathStyle {
    return .{ .fill = color.withAlpha(color.a * softly), .sharp = style.sharp };
}

/// Draws sign `n` in the square `box`, its straight lines on whole pixels.
pub fn stroke(canvas: *draw.Canvas, n: Name, box: draw.Rect, color: draw.Color) void {
    const q = table.getPtrConst(n);
    const style = styleOf(n, box.w, color, canvas.scale.factor());
    if (q.soft) |*o| canvas.symbol(box, .{ field, field }, o.points[0..o.count], o.ends[0..o.strokes], softOf(style, color));
    canvas.symbol(box, .{ field, field }, q.line.points[0..q.line.count], q.line.ends[0..q.line.strokes], style);
}

/// The same into a list of what to draw. `scale`: device pixels in a unit.
pub fn add(list: *draw.List, n: Name, box: draw.Rect, color: draw.Color, scale: f32) error{OutOfMemory}!void {
    const q = table.getPtrConst(n);
    const style = styleOf(n, box.w, color, scale);
    if (q.soft) |*o| try addOne(list, o, box, softOf(style, color));
    try addOne(list, &q.line, box, style);
}
fn addOne(list: *draw.List, o: *const Outline, box: draw.Rect, style: draw.canvas.PathStyle) error{OutOfMemory}!void {
    var parts: [16][]const [2]f32 = undefined;
    var from: u32 = 0;
    for (o.ends[0..o.strokes], 0..) |end, i| {
        parts[i] = o.points[from..end];
        from = end;
    }
    try list.path(box, .{ field, field }, parts[0..o.strokes], style);
}

/// Straight lines a whole number of pixels thick have no grey beside them. Halfway there where that
/// would take more than a fifth of them: at 1.25×, 16 pixels wide, they would look thin beside the
/// words. Round and slanted ones have grey beside them whatever they are, and would only get fainter.
fn sharpness(n: Name, thick: f32) f32 {
    return switch (n) {
        .back, .forward, .expand, .close, .search, .recent, .star, .pin, .code, .edit, .show, .restore, .check, .cut, .info, .person, .people, .globe, .link, .collapse, .help, .moon => 0.5,
        else => if (@max(1, @round(thick)) < 0.8 * thick) 0.75 else 1,
    };
}

/// The arrow of something that opens: down at 0, up at 1, and on its way between them.
pub fn chevron(canvas: *draw.Canvas, box: draw.Rect, up: f32, color: draw.Color) void {
    const by = 3.5 * (1 - 2 * up);
    const points = [_][2]f32{ .{ 5, 12.5 - by }, .{ 12, 12.5 + by }, .{ 19, 12.5 - by } };
    canvas.stroke(box, .{ field, field }, &points, &.{3}, false, 1.75 * box.w / field, color);
}

const Reader = struct {
    s: []const u8,
    i: usize = 0,

    /// The next number, or null where a letter comes next.
    fn number(r: *Reader) ?f32 {
        while (r.i < r.s.len and (r.s[r.i] == ' ' or r.s[r.i] == ',')) r.i += 1;
        const from = r.i;
        var dot = false;
        while (r.i < r.s.len) : (r.i += 1) switch (r.s[r.i]) {
            '0'...'9' => {},
            '-' => if (r.i != from) break,
            '.' => if (dot) break else {
                dot = true;
            },
            else => break,
        };
        return if (r.i == from) null else std.fmt.parseFloat(f32, r.s[from..r.i]) catch unreachable;
    }
};

/// The points of SVG path data; the commands M L H V Q A Z, in both cases.
fn trace(d: []const u8) Outline {
    var o: Outline = .{};
    var r: Reader = .{ .s = d };
    var at: [2]f32 = .{ 0, 0 };
    var start = at;
    while (r.i < d.len) {
        var c = d[r.i];
        r.i += 1;
        if (c == 'z' or c == 'Z') {
            at = start;
            o.add(at);
            o.lift();
            continue;
        }
        while (r.number()) |first| {
            const by: [2]f32 = if (std.ascii.isLower(c)) at else .{ 0, 0 };
            switch (std.ascii.toLower(c)) {
                'm' => {
                    o.lift();
                    at = .{ by[0] + first, by[1] + r.number().? };
                    start = at;
                    o.add(at);
                    c -= 1; // more numbers are lines
                },
                'l' => {
                    at = .{ by[0] + first, by[1] + r.number().? };
                    o.add(at);
                },
                'h' => {
                    at[0] = by[0] + first;
                    o.add(at);
                },
                'v' => {
                    at[1] = by[1] + first;
                    o.add(at);
                },
                'q' => {
                    const mid: [2]f32 = .{ by[0] + first, by[1] + r.number().? };
                    const to: [2]f32 = .{ by[0] + r.number().?, by[1] + r.number().? };
                    const steps: u32 = @trunc(@min(12, 3 + @sqrt((to[0] - at[0]) * (to[0] - at[0]) + (to[1] - at[1]) * (to[1] - at[1])) / 2));
                    for (1..steps + 1) |i| {
                        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                        const u = 1 - t;
                        o.add(.{ u * u * at[0] + 2 * u * t * mid[0] + t * t * to[0], u * u * at[1] + 2 * u * t * mid[1] + t * t * to[1] });
                    }
                    at = to;
                },
                'a' => {
                    const radii: [2]f32 = .{ first, r.number().? };
                    _ = r.number(); // no outline here has a turned ellipse
                    const large = r.number().? != 0;
                    const sweep = r.number().? != 0;
                    const to: [2]f32 = .{ by[0] + r.number().?, by[1] + r.number().? };
                    arc(&o, at, to, radii, large, sweep);
                    at = to;
                },
                else => unreachable,
            }
        }
    }
    o.lift();
    return o;
}

/// An SVG arc from `a` to `b` (its appendix on implementing them, without the turn).
fn arc(o: *Outline, a: [2]f32, b: [2]f32, radii: [2]f32, large: bool, sweep: bool) void {
    const hx = (a[0] - b[0]) / 2 / radii[0];
    const hy = (a[1] - b[1]) / 2 / radii[1];
    const half = hx * hx + hy * hy;
    // Radii too small to reach grow until they do.
    const grow = @sqrt(@max(1, half));
    const rx = radii[0] * grow;
    const ry = radii[1] * grow;
    const x = hx / grow;
    const y = hy / grow;
    const k = @sqrt(@max(0, 1 / (x * x + y * y) - 1)) * @as(f32, if (large == sweep) -1 else 1);
    const from = std.math.atan2(y - -k * x, x - k * y);
    const to = std.math.atan2(-y - -k * x, -x - k * y);
    var turn = to - from;
    if (sweep and turn < 0) turn += std.math.tau;
    if (!sweep and turn > 0) turn -= std.math.tau;
    const cx = k * y * rx + (a[0] + b[0]) / 2;
    const cy = -k * x * ry + (a[1] + b[1]) / 2;
    const steps: u32 = @trunc(@max(3, @ceil(@abs(turn) / std.math.tau * (8 + 1.6 * rx))));
    for (1..steps) |i| {
        const t = from + turn * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        o.add(.{ cx + rx * @cos(t), cy + ry * @sin(t) });
    }
    o.add(b);
}

test "a symbol's outline is what its path says" {
    const o = trace("M1 1h2m-1.5.5v.5-1M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0z");
    try std.testing.expectEqual(3, o.strokes);
    try std.testing.expectEqualSlices([2]f32, &.{ .{ 1, 1 }, .{ 3, 1 }, .{ 1.5, 1.5 }, .{ 1.5, 2 }, .{ 1.5, 1 } }, o.points[0..5]);
    // Every point of the circle is on it, and it goes all the way round.
    var top: f32 = 24;
    var low: f32 = 0;
    for (o.points[o.ends[1]..o.count]) |p| {
        try std.testing.expectApproxEqAbs(9, std.math.hypot(p[0] - 12, p[1] - 12), 0.001);
        top = @min(top, p[1]);
        low = @max(low, p[1]);
    }
    try std.testing.expect(top < 3.2 and low > 20.8);
}

test "every symbol is short enough for the quick stroke, and stays on its field" {
    for (std.enums.values(Name)) |n| {
        const q = table.getPtrConst(n);
        // More than 64 segments and zui strokes it the slow way.
        try std.testing.expect(q.line.count - q.line.strokes <= 64);
        for ([_]?*const Outline{ &q.line, if (q.soft) |*o| o else null }) |one| if (one) |o| {
            for (o.points[0..o.count]) |p| for (p) |v| try std.testing.expect(v > 0 and v < field);
        };
    }
}

test "a body is filled softly, in the colour of its lines" {
    var pixels: [32 * 32]u32 = undefined;
    var canvas: draw.Canvas = .init(&pixels, 32, 32, .argb8888, .one);
    for ([_]Name{ .folder, .back }, [_]bool{ true, false }) |n, filled| {
        canvas.clear(canvas.whole(), .black);
        stroke(&canvas, n, .{ .x = 0, .y = 0, .w = 32, .h = 32 }, .white);
        // Below the middle there is no line of either.
        const got = pixels[20 * 32 + 20] & 0xff;
        try std.testing.expect(if (filled) got > 40 and got < 70 else got == 0);
    }
}

test "straight lines have no grey beside them, but where that would make them thin" {
    for ([_]f32{ 1, 1.5, 2, 3 }) |k| try std.testing.expectEqual(1, sharpness(.list, 1.75 * 16.0 / 24.0 * k));
    try std.testing.expectEqual(0.75, sharpness(.list, 1.75 * 16.0 / 24.0 * 1.25));

    // Three lines and three dots before them: from the first line's start on, a row of pixels is
    // full or empty, wherever the symbol stands.
    var pixels: [64 * 64]u32 = undefined;
    for ([_]u32{ 120, 180, 240 }) |scale| for ([_]f32{ 0, 0.3, 0.5, 0.8 }) |off| {
        var canvas: draw.Canvas = .init(&pixels, 64, 64, .argb8888, .{ .per120 = scale });
        canvas.clear(canvas.whole(), .black);
        stroke(&canvas, .list, .{ .x = 4 + off, .y = 4 + off, .w = 16, .h = 16 }, .white);
        const x: usize = @trunc((4 + off + 11) * canvas.scale.factor());
        var full: u32 = 0;
        for (0..64) |y| switch (pixels[y * 64 + x]) {
            0xff000000 => {},
            0xffffffff => full += 1,
            else => return error.Grey,
        };
        try std.testing.expectEqual(3 * @as(u32, if (scale == 120) 1 else 2), full);
    };
}
