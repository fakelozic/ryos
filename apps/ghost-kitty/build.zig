//! `zig build -Doptimize=safe` builds ghost-kitty into zig-out/bin. An experiment: see README.md.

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
    // Without its C++ parts: nearly as fast (measured 2026-12-27), and then nothing but libc is needed.
    module.addImport("vt", b.dependency("ghostty", .{ .target = target, .optimize = optimize, .simd = false }).module("ghostty-vt"));
    const exe = b.addExecutable(.{ .name = "ghost-kitty", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);
    b.step("test", "Run every unit test").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
}
