//! A list gets a name and a colour, or goes to the Trash.

const std = @import("std");
const frame = @import("frame");
const agenda = @import("agenda");
const Desk = @import("desk.zig").Desk;
const toneOf = @import("desk.zig").toneOf;
const shared = frame.shared;
const sys = @import("zui").os.sys;
const Frame = frame.Frame;
const Colour = agenda.store.Colour;
const no_trash = "It couldn’t be moved to the Trash.";
const colours = std.enums.values(Colour);

pub const Lists = struct {
    /// What it is called in this app: a list, a calendar.
    what: []const u8,
    field: frame.Field = .{},
    colour: Colour = .blue,
    /// The one that is changed. Empty: a new one.
    id_buf: [256]u8 = undefined,
    id: []const u8 = "",
    state: enum { closed, name, remove } = .closed,
    fresh: bool = false,

    pub fn deinit(l: *Lists, gpa: std.mem.Allocator) void {
        l.field.deinit(gpa);
    }
    pub fn make(l: *Lists, d: *const Desk, f: *Frame) void {
        l.field.set(d.gpa, "", 0);
        l.colour = d.store.freeColour();
        l.id = "";
        l.open(f);
    }
    pub fn change(l: *Lists, d: *const Desk, f: *Frame, it: *const agenda.store.List) void {
        if (it.id.len > l.id_buf.len) return;
        @memcpy(l.id_buf[0..it.id.len], it.id);
        l.id = l.id_buf[0..it.id.len];
        l.field.set(d.gpa, it.name, it.name.len);
        l.colour = it.look();
        l.open(f);
    }
    fn open(l: *Lists, f: *Frame) void {
        l.state = .name;
        l.fresh = true;
        f.ui.refresh();
    }

    /// Draws what is open. Gives the list that was made just now.
    pub fn view(l: *Lists, d: *Desk, f: *Frame) ?*agenda.store.List {
        switch (l.state) {
            .closed => return null,
            .name => return l.naming(d, f),
            .remove => {
                l.removing(d, f);
                return null;
            },
        }
    }
    fn naming(l: *Lists, d: *Desk, f: *Frame) ?*agenda.store.List {
        const new = l.id.len == 0;
        const it = if (new) null else d.store.list(l.id) orelse {
            l.state = .closed;
            return null;
        };
        const name = std.mem.trim(u8, l.field.text(), " ");
        const q = f.question(.{
            .title = f.fmt("{s} {s}", .{ if (new) "New" else "Change", l.what }),
            .yes = if (new) "Add" else "Save",
            .more = if (new) 32 + 14 + 26 else 32 + 14 + 26 + 12 + 28,
            .wide = 340,
            .can = name.len > 0,
        });
        if (l.fresh) f.edit(&l.field);
        l.fresh = false;
        _ = f.fieldIn("list name", &l.field, "Name", null, .{ .x = q.x, .y = q.y, .w = q.w, .h = 32 }, "");
        const step = 38;
        for (colours, 0..) |c, i| {
            const r: frame.Rect = .{ .x = q.x + step * @as(f32, @floatFromInt(i)), .y = q.y + 46, .w = 26, .h = 26 };
            const p = f.press("colour", i, r);
            if (p.hit) l.colour = c;
            const ink = of(c).on(&f.pal);
            f.element("colour", i);
            f.circle(r.x + 13, r.y + 13, 9, ink);
            if (l.colour == c) f.hoop(r.x + 13, r.y + 13, 12.5, 1.5, ink) else if (p.over) f.hoop(r.x + 13, r.y + 13, 12.5, 1.5, f.pal.line);
            if (p.ring) f.ring(r, 13);
        }
        if (!new) if (f.buttonIn("remove list", 0, f.fmt("Delete {s}…", .{l.what}), .trash, .{ .x = q.x, .y = q.y + 84, .w = q.w, .h = 28 }, .{ .how = .bare })) {
            l.state = .remove;
            f.ui.refresh();
            return null;
        };
        if (q.said == .nothing) return null;
        l.state = .closed;
        if (q.said == .no) return null;
        if (it) |x| {
            _ = d.did(f, d.store.change(x, name, l.colour));
            return null;
        }
        return if (d.store.newList(name, l.colour)) |x| x else |e| {
            _ = d.did(f, e);
            return null;
        };
    }
    fn removing(l: *Lists, d: *Desk, f: *Frame) void {
        const it = d.store.list(l.id) orelse {
            l.state = .closed;
            return;
        };
        var n: [2]usize = .{ 0, 0 };
        for (it.files.items) |x| for (x.entries) |e| {
            n[@backingInt(e.kind)] += 1;
        };
        const q = f.question(.{
            .title = f.fmt("Delete “{s}”?", .{it.name}),
            .words = if (n[0] + n[1] == 0) "There is nothing in it." else f.fmt("It goes to the Trash with everything in it: {s}.", .{counted(f, n)}),
            .yes = "Delete",
            .danger = true,
        });
        if (q.said == .nothing) return;
        l.state = .closed;
        if (q.said == .no) return;
        const path = d.store.pathOf(it, "") orelse return;
        const home = (sys.appFolder(d.env, "XDG_DATA_HOME", ".local/share", "Trash") catch null) orelse return f.say(no_trash);
        const trash: shared.trash.Trash = .{ .gpa = d.gpa, .home = std.mem.span(home.z()) };
        if (trash.put(path.slice())) |ref| ref.free(d.gpa) else |_| return f.say(no_trash);
        _ = d.did(f, if (d.store.refresh()) |_| {} else |e| e);
    }
    fn counted(f: *Frame, n: [2]usize) []const u8 {
        const one = [2][]const u8{ "entry", "reminder" };
        const many = [2][]const u8{ "entries", "reminders" };
        if (n[0] > 0 and n[1] > 0) return f.fmt("{d} {s} and {d} {s}", .{ n[0], if (n[0] == 1) one[0] else many[0], n[1], if (n[1] == 1) one[1] else many[1] });
        const i: usize = if (n[0] > 0) 0 else 1;
        return f.fmt("{d} {s}", .{ n[i], if (n[i] == 1) one[i] else many[i] });
    }
};
fn of(c: Colour) frame.Tone {
    return switch (c) {
        inline else => |x| @field(frame.Tone, @tagName(x)),
    };
}
