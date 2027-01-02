//! `zig build -Doptimize=safe` builds ghost-kitty into zig-out/bin. See README.md.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release,
        .error_tracing = optimize == .debug,
        .link_libc = true,
        .stack_protector = if (release) true else null,
    });
    const zui_dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
    const zui = zui_dep.module("zui");
    module.addImport("zui", zui);
    // What the apps of RyOS have in common: here the colour themes.
    const shared = b.createModule(.{ .root_source_file = b.path("../shared/root.zig") });
    shared.addImport("zui", zui);
    module.addImport("shared", shared);
    // To say what shines through the window, where the window program is RyOS's.
    module.addImport("frost", @import("zui").protocols(b, zui_dep, &.{b.path("protocols/ryo-frost-v1.xml")}));
    // Without its C++ parts: nearly as fast (measured 2026-12-27), and then nothing but libc is needed. Built as
    // Ghostty builds it for itself, for speed: all output goes through it.
    module.addImport("vt", b.dependency("ghostty", .{ .target = target, .optimize = if (optimize == .safe) .fast else optimize, .simd = false }).module("ghostty-vt"));
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("zui").packageVersion(b, @embedFile("build.zig.zon")));
    module.addOptions("build_options", options);
    const exe = b.addExecutable(.{ .name = "ghost-kitty", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);
    const bench = b.addExecutable(.{ .name = "ghost-kitty-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench.zig"),
        .target = target,
        .optimize = optimize,
        .strip = false,
        .link_libc = true,
        .stack_protector = if (release) true else null,
        .imports = &.{ .{ .name = "shared", .module = shared }, .{ .name = "zui", .module = module.import_table.get("zui").? }, .{ .name = "vt", .module = module.import_table.get("vt").? } },
    }) });
    const run = b.addRunArtifact(bench);
    run.addPassthruArgs();
    b.step("bench", "Time each step on files of output, without a window").dependOn(&run.step);
    b.step("bench-build", "Build that").dependOn(&b.addInstallArtifact(bench, .{}).step);
    b.step("test", "Run every unit test").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
}
