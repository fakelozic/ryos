//! `zig build` builds ryos into zig-out/bin, `zig build test` runs every test.
//! Links glibc (localtime), libjpeg and libpng (wallpaper, PNG icons), librsvg and cairo (SVG
//! icons), libxkbcommon (keyboard) and PAM (lock).

const std = @import("std");

/// The Wayland protocols the shell speaks, turned into Zig at build time (tools/scanner.zig).
const protocols = [_][]const u8{
    "protocols/wayland.xml",
    "protocols/xdg-shell.xml",
    "protocols/wlr-layer-shell-unstable-v1.xml",
    "protocols/xdg-output-unstable-v1.xml",
    "protocols/viewporter.xml",
    "protocols/fractional-scale-v1.xml",
    "protocols/ext-background-effect-v1.xml",
    "protocols/cursor-shape-v1.xml",
    "protocols/wlr-foreign-toplevel-management-unstable-v1.xml",
    "protocols/wlr-virtual-pointer-unstable-v1.xml",
    "protocols/ext-session-lock-v1.xml",
    "protocols/virtual-keyboard-unstable-v1.xml",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;

    const scanner = b.addExecutable(.{
        .name = "scanner",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/scanner.zig"),
            .target = b.graph.host,
            .optimize = .debug,
        }),
    });
    const scan = b.addRunArtifact(scanner);
    const generated = scan.addOutputFileArg("protocol.zig");
    for (protocols) |xml| scan.addFileArg(b.path(xml));
    const protocol = b.createModule(.{ .root_source_file = generated });

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = release,
        .link_libc = true,
        .stack_protector = if (release) true else null,
    });
    module.addImport("protocol", protocol);
    module.addAnonymousImport("inter.ttf", .{ .root_source_file = b.path("assets/Inter-Medium.ttf") });
    module.addAnonymousImport("inter-bold.ttf", .{ .root_source_file = b.path("assets/Inter-Bold.ttf") });
    module.addAnonymousImport("mono.ttf", .{ .root_source_file = b.path("assets/JetBrainsMonoNerdFontMono-Regular.ttf") });
    // JPEG and PNG through the system libraries, behind a small C file (see src/c/image.c).
    module.addCSourceFile(.{ .file = b.path("src/c/image.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-O2" } });
    module.linkSystemLibrary("libjpeg", .{});
    module.linkSystemLibrary("libpng16", .{});
    // SVG icons through the system librsvg (src/c/svg.c), drawn with cairo.
    module.addCSourceFile(.{ .file = b.path("src/c/svg.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-O2" } });
    module.linkSystemLibrary("librsvg-2.0", .{});
    module.linkSystemLibrary("cairo", .{});
    module.linkSystemLibrary("xkbcommon", .{});
    module.linkSystemLibrary("pam", .{});
    const exe = b.addExecutable(.{ .name = "ryos", .root_module = module });
    exe.pie = true;
    b.installArtifact(exe);

    // Test tool for the nested session: a virtual pointer that clicks (tools/click.zig).
    const api = b.createModule(.{ .root_source_file = b.path("src/tools_api.zig"), .target = target, .optimize = optimize, .link_libc = true });
    api.addImport("protocol", protocol);
    const click_mod = b.createModule(.{ .root_source_file = b.path("tools/click.zig"), .target = target, .optimize = optimize, .link_libc = true });
    click_mod.linkSystemLibrary("xkbcommon", .{});
    click_mod.addImport("ryos", api);
    b.installArtifact(b.addExecutable(.{ .name = "ryos-click", .root_module = click_mod }));

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run ryos").dependOn(&run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    b.step("test", "Run every test").dependOn(&b.addRunArtifact(tests).step);
}
