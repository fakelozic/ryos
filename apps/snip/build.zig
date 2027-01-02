//! `zig build -Doptimize=safe` builds snip into zig-out/bin, `zig build test` runs every unit test, `zig build shots -- DIR`
//! draws what is seen, with a made-up screen, into DIR, `zig build bench` measures pulling. Links glibc, for libxkbcommon, which it loads while running.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui_dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
    const zui = zui_dep.module("zui");
    // How RyOS's window program hands over the frozen screen. ryokenstein has the same file.
    const protocols = @import("zui").protocols(b, zui_dep, &.{b.path("protocols/ryo-still-v1.xml")});
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("zui").packageVersion(b, @embedFile("build.zig.zon")));
    const Make = struct {
        fn module(owner: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, o: std.lang.Optimize, lib: *std.Build.Module, more: *std.Build.Module, opts: *std.Build.Step.Options, cut: bool) *std.Build.Module {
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
            m.addImport("protocols", more);
            m.addOptions("build_options", opts);
            return m;
        }
    };
    const exe = b.addExecutable(.{ .name = "snip", .root_module = Make.module(b, "src/main.zig", target, optimize, zui, protocols, options, strip) });
    exe.pie = true;
    b.installArtifact(exe);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/scenes.zig", target, optimize, zui, protocols, options, false) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw what is seen, with a made-up screen, into a folder of PNGs").dependOn(&run.step);

    const bench = b.addExecutable(.{ .name = "bench", .root_module = Make.module(b, "src/bench.zig", target, optimize, zui, protocols, options, false) });
    b.step("bench", "Measure the pictures while an area is pulled").dependOn(&b.addRunArtifact(bench).step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = Make.module(b, "src/tests.zig", target, optimize, zui, protocols, options, false), .filters = filters });
    const test_step = b.step("test", "Run every unit test, and build the app");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&exe.step);
}
