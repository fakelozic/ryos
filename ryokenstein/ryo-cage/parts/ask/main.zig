//! ryo-ask: talks with a part by hand, to look into it.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const ask = @import("ask");
const sys = zui.os.sys;

pub fn main(init: std.process.Init.Minimal) u8 {
    zui.os.signals.ignorePipe();
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const args = init.args.toSlice(gpa) catch return fail("out of memory", .{});
    const todo = ask.arguments(args[@min(1, args.len)..]) orelse {
        std.debug.print("{s}", .{ask.usage});
        return 2;
    };
    const env: sys.Environ = .of(init.environ);
    switch (todo) {
        .help => sys.writeAll(1, ask.usage) catch return 1,
        .table => {
            var out: std.Io.Writer.Allocating = .init(gpa);
            ask.table(gpa, env, &out.writer, 2 * std.time.ns_per_s) catch |err| return fail("{s}", .{switch (err) {
                error.NotThere => "ryo-start isn't running, so there is nothing to list.",
                error.Silent => "ryo-start doesn't answer.",
                error.NoFolder => "XDG_RUNTIME_DIR isn't set.",
                error.WriteFailed => "out of memory",
            }});
            sys.writeAll(1, out.written()) catch return 1;
        },
        .listen => |name| return talk(env, name, 0, "", null),
        .send => |s| {
            const all = ask.joined(gpa, s.lines) catch return fail("out of memory", .{});
            return talk(env, s.name, null, all, 200 * std.time.ns_per_ms);
        },
        .time => |what| {
            const took = ask.time(gpa, env, what.name, what.n) catch |err| return switch (err) {
                error.NotThere => nobody(what.name),
                error.Silent => fail("{s} doesn't answer.", .{what.name}),
                error.NoFolder => fail("XDG_RUNTIME_DIR isn't set.", .{}),
                error.OutOfMemory => fail("out of memory", .{}),
            };
            var buf: [200]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "{d} pings to {s}: usually {d} µs, 99 of 100 within {d} µs, at worst {d} µs\n", .{
                what.n, what.name, took.usually / 1000, took.most / 1000, took.worst / 1000,
            }) catch unreachable;
            sys.writeAll(1, text) catch return 1;
        },
    }
    return 0;
}

fn talk(env: sys.Environ, name: []const u8, in: ?sys.fd_t, first: []const u8, quiet: ?u64) u8 {
    const fd = line.place.call(env, name) catch |err| return if (err == error.NoFolder) fail("XDG_RUNTIME_DIR isn't set.", .{}) else nobody(name);
    defer sys.close(fd);
    const how = ask.talk(fd, in, 1, first, quiet) catch |err| return fail("{s}", .{sys.describe(err)});
    return switch (how) {
        .heard => 0,
        .silent => fail("{s} doesn't answer.", .{name}),
        .unsent => fail("{s} didn't take in all of it.", .{name}),
    };
}

fn nobody(name: []const u8) u8 {
    return fail("Nobody answers as {s}. Is ryo-start running?", .{name});
}

fn fail(comptime format: []const u8, args: anytype) u8 {
    std.debug.print("ryo-ask: " ++ format ++ "\n", args);
    return 1;
}
