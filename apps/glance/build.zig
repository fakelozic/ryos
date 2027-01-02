//! `zig build -Doptimize=safe` builds glance into zig-out/bin, `zig build test` runs every unit
//! test, `zig build shots -- DIR` draws the floating window's corners into DIR. Links glibc, for
//! loading the picture libraries when they are needed and libxkbcommon at start.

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
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    module.addImport("zui", zui);
    // That a picture was opened is written where Files and Text Editor write it.
    const shared = b.createModule(.{ .root_source_file = b.path("../shared/root.zig") });
    shared.addImport("zui", zui);
    module.addImport("shared", shared);
    const exe = b.addExecutable(.{ .name = "glance", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    // `zig build shots -- DIR`: the floating window's corners, drawn without a screen.
    const shots_module = b.createModule(.{
        .root_source_file = b.path("src/shots.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    shots_module.addImport("zui", b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui"));
    const run_shots = b.addRunArtifact(b.addExecutable(.{ .name = "shots", .root_module = shots_module }));
    run_shots.addPassthruArgs();
    b.step("shots", "Draw the floating window's corners into a folder of PNGs").dependOn(&run_shots.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    b.step("test", "Run every unit test").dependOn(&b.addRunArtifact(tests).step);
}
