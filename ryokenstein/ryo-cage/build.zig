//! `zig build` builds ryo-cage into zig-out/bin, `zig build test` runs every test.
//! Release: `-Doptimize=safe`.

const std = @import("std");
const zui_build = @import("zui");

/// What apps may ask for beside zui's own set: from wayland-protocols, and ours.
const more = [_][]const u8{
    "linux-dmabuf-v1",                        "linux-drm-syncobj-v1",    "pointer-constraints-unstable-v1",
    "relative-pointer-unstable-v1",           "presentation-time",       "primary-selection-unstable-v1",
    "keyboard-shortcuts-inhibit-unstable-v1", "ext-data-control-v1",     "ext-idle-notify-v1",
    "idle-inhibit-unstable-v1",               "xdg-foreign-unstable-v2", "content-type-v1",
    "alpha-modifier-v1",
    // Our own.
    "ryo-desk-v1",                            "xwayland-shell-v1",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const fuzz_rounds = b.option(usize, "fuzz-rounds", "Rounds per fuzz test (default 300)") orelse 300;
    const options = b.addOptions();
    options.addOption(usize, "fuzz_rounds", fuzz_rounds);
    options.addOption(u64, "seed", b.option(u64, "seed", "Where the random tests start (default 5)") orelse 5);
    const real_card = b.option([]const u8, "card", "The graphics card the tests draw with, such as /dev/dri/renderD128 (default: a pretend one, Mesa's)") orelse "";
    options.addOption([]const u8, "card", real_card);

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release,
        .stack_protector = if (release) true else null,
        .link_libc = true,
    });
    module.addOptions("build_options", options);
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
    module.addImport("zui", zui.module("zui"));
    const parts = b.dependency("parts", .{ .target = target, .optimize = optimize });
    for ([_][]const u8{ "pictures", "walls" }) |name| module.addImport(name, parts.module(name));
    var files: [more.len]std.Build.LazyPath = undefined;
    for (more, &files) |name, *file| file.* = b.path(b.fmt("protocols/{s}.xml", .{name}));
    module.addImport("more", zui_build.protocols(b, zui, &files));
    for ([_][]const u8{ "libinput", "libudev", "xkbcommon" }) |name| module.linkSystemLibrary(name, .{});
    const exe = b.addExecutable(.{ .name = "ryo-cage", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    // An app that draws at every beat, for measuring (scripts/vm).
    const spin = b.addExecutable(.{ .name = "spin", .root_module = b.createModule(.{
        .root_source_file = b.path("scripts/vm/spin.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });
    spin.root_module.addImport("zui", module.import_table.get("zui").?);
    b.step("spin", "Build the app that never rests").dependOn(&b.addInstallArtifact(spin, .{}).step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    const run = b.addRunArtifact(tests);
    // Without a card, Mesa draws with the processor, also where NVIDIA's driver is there. The two are strict
    // about different things, so every test counts with both.
    if (real_card.len == 0) {
        run.setEnvironmentVariable("__EGL_VENDOR_LIBRARY_FILENAMES", "/usr/share/glvnd/egl_vendor.d/50_mesa.json");
        run.setEnvironmentVariable("EGL_LOG_LEVEL", "fatal");
    }
    b.step("test", "Run every test").dependOn(&run.step);
}
