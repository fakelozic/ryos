//! `zig build -Doptimize=safe` builds ryo-panel and ryo-settings into zig-out/bin, `zig build test` runs every
//! test (`test-settings` only those of Settings), `zig build shots -- DIR` and `settings-shots -- DIR` draw every
//! scene of theirs into DIR, without a screen.

const std = @import("std");
const zui_build = @import("zui");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
    // The one description of our line, kept by the window program.
    const line = b.path("../../ryo-cage/protocols/ryo-desk-v1.xml");
    // Settings hears every key while a shortcut is chosen, and the panel of all that is copied.
    const desk = zui_build.protocols(b, zui, &.{ line, b.path("../../ryo-cage/protocols/keyboard-shortcuts-inhibit-unstable-v1.xml"), b.path("../../ryo-cage/protocols/ext-data-control-v1.xml") });

    const Make = struct {
        fn module(o: *std.Build, root: []const u8, t: std.Build.ResolvedTarget, m: std.lang.Optimize, strip: bool, lib: *std.Build.Module, extra: *std.Build.Module) *std.Build.Module {
            const mod = o.createModule(.{
                .root_source_file = o.path(root),
                .target = t,
                .optimize = m,
                .strip = strip,
                .link_libc = true,
                .stack_protector = if (m != .debug) true else null,
            });
            mod.addImport("zui", lib);
            mod.addImport("desk", extra);
            const parts = o.dependency("parts", .{ .target = t, .optimize = m });
            for ([_][]const u8{ "line", "sound", "tray", "apps", "pictures", "walls", "markup" }) |name| mod.addImport(name, parts.module(name));
            return mod;
        }
    };
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;
    const module = Make.module(b, "src/main.zig", target, optimize, strip, zui.module("zui"), desk);
    const exe = b.addExecutable(.{ .name = "ryo-panel", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    const shots = b.addExecutable(.{ .name = "shots", .root_module = Make.module(b, "src/scenes.zig", target, optimize, false, zui.module("zui"), desk) });
    const run = b.addRunArtifact(shots);
    run.addPassthruArgs();
    b.step("shots", "Draw every scene into a folder of PNGs").dependOn(&run.step);

    const settings = Make.module(b, "src/settings.zig", target, optimize, strip, zui.module("zui"), desk);
    const settings_exe = b.addExecutable(.{ .name = "ryo-settings", .root_module = settings });
    settings_exe.pie = true;
    b.installArtifact(settings_exe);
    b.step("settings", "Build only ryo-settings").dependOn(&b.addInstallArtifact(settings_exe, .{}).step);
    const settings_shots = b.addExecutable(.{ .name = "settings-shots", .root_module = Make.module(b, "src/settings_shots.zig", target, optimize, false, zui.module("zui"), desk) });
    const settings_run = b.addRunArtifact(settings_shots);
    settings_run.addPassthruArgs();
    b.step("settings-shots", "Draw every page of Settings into a folder of PNGs").dependOn(&settings_run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    // They take the longest: a run of their own, beside the others.
    const skip = b.option(bool, "skip-scenes", "Leave out the tests that play every scene") orelse false;
    const options = b.addOptions();
    options.addOption(bool, "skip_scenes", skip);
    module.addOptions("options", options);
    shots.root_module.addOptions("options", options);
    settings.addOptions("options", options);
    settings_shots.root_module.addOptions("options", options);
    const step = b.step("test", "Run every test, and build the program");
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module, .filters = filters })).step);
    step.dependOn(&exe.step);

    const settings_step = b.step("test-settings", "Run the tests of Settings, and build it");
    settings_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "settings-test", .root_module = settings, .filters = filters })).step);
    settings_step.dependOn(&settings_exe.step);
    step.dependOn(settings_step);
}
