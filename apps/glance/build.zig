//! `zig build -Doptimize=safe` builds glance into zig-out/bin, `zig build test` runs every unit
//! test. Links glibc, for loading the picture libraries when they are needed and libxkbcommon at start.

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
        .link_libc = true,
        .stack_protector = if (release) true else null,
    });
    module.addImport("zui", b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui"));
    const exe = b.addExecutable(.{ .name = "glance", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    b.step("test", "Run every unit test").dependOn(&b.addRunArtifact(tests).step);
}
