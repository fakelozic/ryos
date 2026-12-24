//! The parts of the desktop that nobody sees: one folder and one small program for each job. See README.md.
//!
//! `zig build -Doptimize=safe` builds all programs into zig-out/bin. For each part there is `zig build NAME`,
//! `zig build test-NAME` and `zig build bench-NAME`; `zig build test` runs every test.

const std = @import("std");

const Part = struct {
    /// Its folder, its main file, and the module others import. The program is ryo-NAME.
    name: []const u8,
    program: bool = true,
    /// One that runs for a moment, for people, has nothing to measure.
    bench: bool = true,
    /// Other programs for the same job: WORD is main_WORD.zig, and becomes ryo-NAME.WORD.
    others: []const []const u8 = &.{},
    /// Other parts' modules it uses.
    uses: []const []const u8 = &.{},
};

/// Whoever is used comes before.
const parts = [_]Part{
    .{ .name = "line", .program = false },
    .{ .name = "apps", .program = false },
    .{ .name = "pictures", .program = false },
    .{ .name = "walls", .program = false },
    .{ .name = "markup", .program = false },
    .{ .name = "bus", .program = false },
    .{ .name = "sound", .uses = &.{"line"}, .others = &.{"alsa"} },
    .{ .name = "tray", .uses = &.{ "line", "bus", "apps", "pictures", "markup" } },
    .{ .name = "start", .uses = &.{"line"} },
    .{ .name = "ask", .uses = &.{ "line", "start" } },
    .{ .name = "part", .uses = &.{ "line", "start" }, .bench = false },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    const all = b.step("test", "Run every test");

    var modules: [parts.len]*std.Build.Module = undefined;
    for (parts, &modules) |part, *module| {
        const Make = struct {
            fn from(o: *std.Build, file: []const u8, options: std.Build.Module.CreateOptions, z: *std.Build.Module, p: Part, made: []const *std.Build.Module) *std.Build.Module {
                var with = options;
                with.root_source_file = o.path(o.fmt("{s}/{s}", .{ p.name, file }));
                const m = o.createModule(with);
                m.addImport("zui", z);
                for (p.uses) |name| for (parts[0..made.len], made) |other, its| if (std.mem.eql(u8, other.name, name)) m.addImport(name, its);
                return m;
            }
        };
        const made = modules[0 .. module - &modules[0]];
        const options: std.Build.Module.CreateOptions = .{ .target = target, .optimize = optimize, .strip = strip, .link_libc = true, .stack_protector = if (release) true else null };
        const main = b.fmt("{s}.zig", .{part.name});
        // What others build in keeps its symbols if they keep theirs: Zig 0.17.1 crashes on a program with only some of them.
        var others = options;
        others.strip = null;
        module.* = Make.from(b, main, others, zui, part, made);
        b.modules.put(b.allocator, part.name, module.*) catch @panic("OOM");

        const tests = b.addTest(.{ .name = b.fmt("test-{s}", .{part.name}), .root_module = Make.from(b, main, .{ .target = target, .optimize = optimize, .link_libc = true }, zui, part, made), .filters = filters });
        const run = b.addRunArtifact(tests);
        b.step(b.fmt("test-{s}", .{part.name}), b.fmt("Run the tests of {s}", .{part.name})).dependOn(&run.step);
        all.dependOn(&run.step);

        if (part.bench) {
            const bench = b.addExecutable(.{ .name = b.fmt("bench-{s}", .{part.name}), .root_module = Make.from(b, "bench.zig", options, zui, part, made) });
            bench.root_module.addImport(part.name, module.*);
            const measure = b.addRunArtifact(bench);
            measure.addPassthruArgs();
            b.step(b.fmt("bench-{s}", .{part.name}), b.fmt("Measure {s}", .{part.name})).dependOn(&measure.step);
        }

        if (!part.program) continue;
        const exe = b.addExecutable(.{ .name = b.fmt("ryo-{s}", .{part.name}), .root_module = Make.from(b, "main.zig", options, zui, part, made) });
        exe.root_module.addImport(part.name, module.*);
        exe.pie = true;
        b.installArtifact(exe);
        b.step(part.name, b.fmt("Build ryo-{s}", .{part.name})).dependOn(&b.addInstallArtifact(exe, .{}).step);
        // It compiles, too.
        run.step.dependOn(&exe.step);
        for (part.others) |word| {
            const other = b.addExecutable(.{ .name = b.fmt("ryo-{s}.{s}", .{ part.name, word }), .root_module = Make.from(b, b.fmt("main_{s}.zig", .{word}), options, zui, part, made) });
            other.root_module.addImport(part.name, module.*);
            other.pie = true;
            b.installArtifact(other);
            run.step.dependOn(&other.step);
        }
    }
}
