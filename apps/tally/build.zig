//! `zig build -Doptimize=safe` builds tally into zig-out/bin, `zig build test` runs every
//! unit test, `zig build shots -- DIR` draws every scene into DIR (default tally-shots). Links
//! glibc, for loading libxkbcommon.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    const Make = struct {
        fn module(owner: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, o: std.lang.Optimize, lib: *std.Build.Module, strip: bool) *std.Build.Module {
            const m = owner.createModule(.{
                .root_source_file = owner.path(root),
                .target = t,
                .optimize = o,
                .strip = strip,
                .error_tracing = o == .debug,
                .link_libc = true,
                .stack_protector = if (o != .debug) true else null,
            });
            m.addImport("zui", lib);
            return m;
        }
    };
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const module = Make.module(b, "src/main.zig", target, optimize, zui, strip);
    const exe = b.addExecutable(.{ .name = "tally", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    // The tests and the pictures draw with zui's Inter, the same everywhere; the app takes the
    // desktop's fonts.
    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/scenes.zig", target, optimize, zui, false) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw every scene into a folder of PNGs").dependOn(&run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    const test_step = b.step("test", "Run every unit test, and build the app (the tests leave `main` out)");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&exe.step);
}
