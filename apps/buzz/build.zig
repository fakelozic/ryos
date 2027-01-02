//! `zig build -Doptimize=safe` builds buzz into zig-out/bin, `zig build test` runs every unit
//! test, `zig build shots -- FOLDER [WORD]` draws it in every state, `zig build speed` times it.
//! Links glibc, for loading libxkbcommon.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui_dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
    const zui = zui_dep.module("zui");
    // What a window needs to hang on another app's (parent.zig).
    const foreign = @import("zui").protocols(b, zui_dep, &.{b.path("protocols/xdg-foreign-unstable-v2.xml")});
    const Make = struct {
        fn module(owner: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, o: std.lang.Optimize, lib: *std.Build.Module, strip: bool, more: *std.Build.Module) *std.Build.Module {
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
            // Glance's picture reading, for thumbnails.
            const decode = owner.createModule(.{ .root_source_file = owner.path("../glance/src/decode.zig") });
            decode.addImport("zui", lib);
            m.addImport("decode", decode);
            // Files and the Trash, which Text Editor has too.
            const shared = owner.createModule(.{ .root_source_file = owner.path("../shared/root.zig") });
            shared.addImport("zui", lib);
            m.addImport("shared", shared);
            m.addAnonymousImport("logo.png", .{ .root_source_file = owner.path("packaging/buzz-64.png") });
            m.addImport("foreign", more);
            return m;
        }
    };
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const module = Make.module(b, "src/main.zig", target, optimize, zui, strip, foreign);
    const exe = b.addExecutable(.{ .name = "buzz", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/shots.zig", target, optimize, zui, false, foreign) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw buzz in every state, into a folder").dependOn(&run.step);

    const speed = b.addExecutable(.{ .name = "speed", .root_module = Make.module(b, "src/speed.zig", target, optimize, zui, false, foreign) });
    b.step("speed", "Time a redraw and a folder of 10,000 files").dependOn(&b.addRunArtifact(speed).step);

    const torture = b.addExecutable(.{ .name = "torture", .root_module = Make.module(b, "src/torture.zig", target, optimize, zui, false, foreign) });
    const torment = b.addSystemCommand(&.{"tests/torture.sh"});
    torment.addArtifactArg(torture);
    b.step("torture", "Kill moves halfway and fill a disk, and count the files").dependOn(&torment.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    // The tests' own helper for thumbnails: it reads pictures, and crashes or hangs when told to.
    const reader = b.addExecutable(.{ .name = "test-reader", .root_module = Make.module(b, "src/test_reader.zig", target, optimize, zui, false, foreign) });
    const test_module = Make.module(b, "src/main.zig", target, optimize, zui, strip, foreign);
    const paths = b.addOptions();
    paths.addOptionPath("reader", reader.getEmittedBin());
    test_module.addOptions("test_paths", paths);
    test_module.addAnonymousImport("buzz_desktop", .{ .root_source_file = b.path("packaging/buzz.desktop") });
    const runner: std.Build.Step.Compile.TestRunner = .{ .path = b.path("../shared/test_runner.zig"), .mode = .simple };
    const tests = b.addTest(.{ .root_module = test_module, .filters = filters, .test_runner = runner });
    const step = b.step("test", "Run every unit test");
    step.dependOn(&b.addRunArtifact(tests).step);
    const shared_tests = b.addTest(.{ .name = "shared", .root_module = Make.module(b, "../shared/root.zig", target, optimize, zui, strip, foreign), .filters = filters, .test_runner = runner });
    step.dependOn(&b.addRunArtifact(shared_tests).step);
}
