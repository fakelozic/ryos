//! `zig build -Doptimize=safe` builds buzz into zig-out/bin, `zig build test` runs every unit
//! test, `zig build shots` draws it into shots.png. Links glibc, for loading libxkbcommon.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui_dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
    const zui = zui_dep.module("zui");
    // The tests and shots draw with zui's Inter, the same everywhere; the app takes the desktop's
    // fonts.
    const test_font = zui_dep.path("assets/fonts/Inter-Medium.ttf");
    const Make = struct {
        fn module(owner: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, o: std.lang.Optimize, lib: *std.Build.Module, font: std.Build.LazyPath, strip: bool) *std.Build.Module {
            const m = owner.createModule(.{
                .root_source_file = owner.path(root),
                .target = t,
                .optimize = o,
                .strip = strip,
                .link_libc = true,
                .stack_protector = if (o != .debug) true else null,
            });
            m.addImport("zui", lib);
            m.addAnonymousImport("test_font", .{ .root_source_file = font });
            return m;
        }
    };
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const module = Make.module(b, "src/main.zig", target, optimize, zui, test_font, strip);
    const exe = b.addExecutable(.{ .name = "buzz", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/shots.zig", target, optimize, zui, test_font, false) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw buzz into shots.png").dependOn(&run.step);

    const torture = b.addExecutable(.{ .name = "torture", .root_module = Make.module(b, "src/torture.zig", target, optimize, zui, test_font, false) });
    const torment = b.addSystemCommand(&.{"tests/torture.sh"});
    torment.addArtifactArg(torture);
    b.step("torture", "Kill moves halfway and fill a disk, and count the files").dependOn(&torment.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    b.step("test", "Run every unit test").dependOn(&b.addRunArtifact(tests).step);
}
