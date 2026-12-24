//! The text of a file with choices in it, such as `settings.zon`: reads it, and changes single entries. Everything
//! else in the text stays as it is: what a newer version put there, what has a mistake, and what a person wrote
//! beside it. What nobody chose isn't written, so whoever else reads the file can tell that nobody did.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;

const Text = struct {
    ast: Ast,
    zoir: Zoir,
    fn of(a: Allocator, text: [:0]const u8) error{ OutOfMemory, Broken }!Text {
        const ast = try Ast.parse(a, text, .{ .mode = .zon });
        const zoir = try std.zig.ZonGen.generate(a, ast, .{ .parse_str_lits = false });
        return if (zoir.hasCompileErrors()) error.Broken else .{ .ast = ast, .zoir = zoir };
    }
    fn under(x: *const Text, node: Zoir.Node.Index, name: []const u8) ?Zoir.Node.Index {
        switch (node.get(&x.zoir)) {
            .struct_literal => |s| for (s.names, 0..) |n, i| if (std.mem.eql(u8, n.get(&x.zoir), name)) return s.vals.at(@intCast(i)),
            else => {},
        }
        return null;
    }
    /// From its first byte to after its last.
    fn span(x: *const Text, node: Zoir.Node.Index) [2]usize {
        const n = node.getAstNode(&x.zoir);
        const last = x.ast.lastToken(n);
        return .{ x.ast.tokenStart(x.ast.firstToken(n)), x.ast.tokenStart(last) + x.ast.tokenSlice(last).len };
    }
};

/// All of it lies in `a`, an arena. An entry that isn't understood counts as not chosen, and only that one.
pub fn read(T: type, a: Allocator, text: [:0]const u8) error{ OutOfMemory, Broken }!T {
    const x = try Text.of(a, text);
    var c: T = .{};
    try take(T, a, &x, .root, &c);
    return c;
}

fn take(T: type, a: Allocator, x: *const Text, node: Zoir.Node.Index, to: *T) error{OutOfMemory}!void {
    switch (node.get(&x.zoir)) {
        .struct_literal => {},
        else => return,
    }
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| if (x.under(node, name)) |its| {
        if (@typeInfo(F) == .@"struct") try take(F, a, x, its, &@field(to, name)) else {
            var notes: std.zon.parse.Diagnostics = undefined;
            if (std.zon.parse.fromZoir(F, .{ .arena = a, .ast = &x.ast, .zoir = &x.zoir, .node = its, .diagnostics = &notes, .ignore_unknown_fields = true })) |v| {
                @field(to, name) = v;
            } else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ParseZon => {},
            }
        }
    };
}

/// `text` with every entry changed that is different between `was` and `next`, and nothing else.
pub fn change(T: type, a: Allocator, text: [:0]const u8, was: *const T, next: *const T) error{ OutOfMemory, Broken }![:0]const u8 {
    var out = text;
    try differences(T, a, &out, &.{}, was, next);
    return out;
}

fn differences(T: type, a: Allocator, text: *[:0]const u8, comptime path: []const []const u8, was: *const T, next: *const T) error{ OutOfMemory, Broken }!void {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        const here = path ++ &[_][]const u8{name};
        const old, const new = .{ &@field(was, name), &@field(next, name) };
        if (@typeInfo(F) == .@"struct") {
            try differences(F, a, text, here, old, new);
        } else if (!same(F, old.*, new.*)) {
            var w: std.Io.Writer.Allocating = .init(a);
            std.zon.stringify.serialize(new.*, .{ .whitespace = false }, &w.writer) catch return error.OutOfMemory;
            text.* = try put(a, text.*, here, w.written());
        }
    }
}

fn put(a: Allocator, text: [:0]const u8, path: []const []const u8, value: []const u8) error{ OutOfMemory, Broken }![:0]const u8 {
    const x = try Text.of(a, text);
    var node: Zoir.Node.Index = .root;
    for (path, 0..) |name, i| {
        if (x.under(node, name)) |its| {
            node = its;
            continue;
        }
        // Not there yet: it comes first in what is around it.
        var w: std.Io.Writer.Allocating = .init(a);
        const say = &w.writer;
        put: {
            for (path[i..], 0..) |n, k| say.print("{s}.{f} = ", .{ if (k == 0) "" else ".{ ", std.zig.fmtId(n) }) catch break :put;
            say.writeAll(value) catch break :put;
            for (path[i + 1 ..]) |_| say.writeAll(" }") catch break :put;
            const from, const to = x.span(node);
            switch (node.get(&x.zoir)) {
                .struct_literal, .empty_literal => {
                    const open = from + (std.mem.findScalar(u8, text[from..to], '{') orelse return error.Broken) + 1;
                    return try std.fmt.allocPrintSentinel(a, "{s}\n    {s},{s}", .{ text[0..open], w.written(), text[open..] }, 0);
                },
                // Something else has its place.
                else => return try std.fmt.allocPrintSentinel(a, "{s}.{{ {s} }}{s}", .{ text[0..from], w.written(), text[to..] }, 0),
            }
        }
        return error.OutOfMemory;
    }
    const from, const to = x.span(node);
    return try std.fmt.allocPrintSentinel(a, "{s}{s}{s}", .{ text[0..from], value, text[to..] }, 0);
}

/// Whether two values say the same, wherever their words lie.
pub fn same(T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!same(p.child, x, y)) return false;
            return true;
        },
        .optional => |o| return if (a == null or b == null) a == null and b == null else same(o.child, a.?, b.?),
        .@"struct" => |s| {
            inline for (s.field_names) |f| if (!same(@FieldType(T, f), @field(a, f), @field(b, f))) return false;
            return true;
        },
        else => return a == b,
    }
}

const t = std.testing;

const Trial = struct {
    mode: enum { dark, light } = .dark,
    speed: u16 = 130,
    keyboard: struct { layout: []const u8 = "us", rate: u8 = 35 } = .{},
    pins: []const []const u8 = &.{},
    place: ?enum { left, right } = null,
};

test "only what was changed is written, and nothing else in the file is touched" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none: Trial = .{};
    var next = none;
    next.pins = &.{ "buzz", "a \"b\"" };
    try t.expectEqualStrings(".{\n    .pins = .{\"buzz\",\"a \\\"b\\\"\"},}", try change(Trial, a, ".{}", &none, &next));
    // A later version's entry, a mistake, and a person's words stay.
    const text = ".{ // mine\n    .tomorrow = .{ .x = 3 },\n    .mode = .violet,\n    .keyboard = .{ .rate = 9, .side = 1 }, .speed = 7 }";
    const was = try read(Trial, a, text);
    try t.expect(was.mode == .dark and was.speed == 7 and was.keyboard.rate == 9);
    next = was;
    next.keyboard.layout = "de";
    next.speed = 0;
    const out = try change(Trial, a, text, &was, &next);
    for ([_][]const u8{ "// mine", ".tomorrow = .{ .x = 3 }", ".mode = .violet", ".side = 1", ".rate = 9", ".layout = \"de\"", ".speed = 0" }) |w| try t.expectEqual(1, std.mem.count(u8, out, w));
    try t.expect(same(Trial, next, try read(Trial, a, out)));
    // What has its place, but is something else.
    const odd = try change(Trial, a, ".{ .keyboard = 4 }", &none, &.{ .keyboard = .{ .layout = "fr" } });
    try t.expectEqualStrings("fr", (try read(Trial, a, odd)).keyboard.layout);
    for ([_][:0]const u8{ "", ".{", ".{ .mode = }", "}" }) |broken| {
        try t.expectError(error.Broken, read(Trial, a, broken));
        try t.expectError(error.Broken, change(Trial, a, broken, &none, &next));
    }
}
