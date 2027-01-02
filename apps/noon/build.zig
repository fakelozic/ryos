//! `zig build -Doptimize=safe` builds noon into zig-out/bin, `zig build test` runs every unit
//! test, `zig build shots -- DIR` draws the window with made-up alarms into DIR, `zig build zones`
//! compares its time zones with Python's. Links glibc, for the libraries it loads while running:
//! libxkbcommon, and libpulse when something rings.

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
    const exe = b.addExecutable(.{ .name = "noon", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/scenes.zig", target, optimize, zui, false) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw the window with made-up alarms into a folder of PNGs").dependOn(&run.step);

    const probe = b.addExecutable(.{ .name = "zone-probe", .root_module = Make.module(b, "src/zone_probe.zig", target, optimize, zui, false) });
    const compare = b.addSystemCommand(&.{ "/usr/bin/python3", "tools/zones.py" });
    compare.addArtifactArg(probe);
    b.step("zones", "Compare the time zones with Python's").dependOn(&compare.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    const test_step = b.step("test", "Run every unit test, and build the app");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&exe.step);
}
