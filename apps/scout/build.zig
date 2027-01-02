//! `zig build -Doptimize=safe` builds scout and scout-engine into zig-out/bin, `zig build test` runs every unit
//! test, `zig build shots -- DIR` draws the window with made-up files into DIR. Links glibc, for the libraries it
//! loads while running: libxkbcommon, and librsvg for icons.
//!
//! The part that reads the folders and looks through the names is a program of its own (engine/),
//! without the C library: it starts quicker and takes less memory.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("zui").packageVersion(b, @embedFile("build.zig.zon")));
    const Make = struct {
        fn module(owner: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, o: std.lang.Optimize, lib: *std.Build.Module, cut: bool) *std.Build.Module {
            const m = owner.createModule(.{
                .root_source_file = owner.path(root),
                .target = t,
                .optimize = o,
                .strip = cut,
                .error_tracing = o == .debug,
                .link_libc = true,
                .stack_protector = if (o != .debug) true else null,
            });
            m.addImport("zui", lib);
            const shared = owner.createModule(.{ .root_source_file = owner.path("../shared/root.zig") });
            shared.addImport("zui", lib);
            m.addImport("shared", shared);
            return m;
        }
    };
    const module = Make.module(b, "src/main.zig", target, optimize, zui, strip);
    module.addOptions("build_options", options);
    const exe = b.addExecutable(.{ .name = "scout", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const engine_module = b.createModule(.{ .root_source_file = b.path("engine/main.zig"), .target = target, .optimize = optimize, .strip = strip, .error_tracing = optimize == .debug });
    // Of zui only the part that talks to Linux. The window asks for the C library by itself.
    const os = zui.import_table.get("os").?;
    os.link_libc = false;
    engine_module.addImport("os", os);
    const engine = b.addExecutable(.{ .name = "scout-engine", .root_module = engine_module });
    b.installArtifact(engine);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/scenes.zig", target, optimize, zui, false) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw the window with made-up files into a folder of PNGs").dependOn(&run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    const test_step = b.step("test", "Run every unit test, and build the app");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_module, .filters = filters })).step);
    test_step.dependOn(&exe.step);
    test_step.dependOn(&engine.step);
}
