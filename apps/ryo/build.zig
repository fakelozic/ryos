//! Our small apps, each a program of its own in a folder of its own, and what they have in common (frame). `zig build` builds them
//! all into zig-out/bin, `zig build test-crashes` runs one's tests, `zig build test` all, `zig build shots-crashes -- FOLDER`
//! draws one without a window. They link glibc, for the libraries it loads while they run.

const std = @import("std");

/// The folders. The program of each is called ryo- and its name.
const apps = [_][]const u8{ "calendar", "crashes", "disks", "info", "reminders", "tips" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse (optimize != .debug);
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const version = b.addOptions();
    version.addOption([]const u8, "version", @import("zui").packageVersion(b, @embedFile("build.zig.zon")));
    const all = b.step("test", "Run every test, and build the apps");
    const make: Make = .{ .b = b, .target = target, .optimize = optimize, .strip = strip, .zui = zui };
    const shared = make.module("../shared/root.zig");
    const frame = make.module("frame/root.zig");
    frame.addImport("shared", shared);
    // Entries and reminders, for the two apps that show them and the program that rings.
    const agenda = make.module("agenda/root.zig");
    agenda.addImport("shared", shared);
    const planner = make.module("planner/root.zig");
    planner.addImport("frame", frame);
    planner.addImport("agenda", agenda);
    const rings = make.module("agenda/main.zig");
    rings.addImport("shared", shared);
    rings.addImport("agenda", agenda);
    rings.addOptions("version", version);
    const agenda_exe = b.addExecutable(.{ .name = "ryo-agenda", .root_module = rings });
    agenda_exe.pie = true;
    b.installArtifact(agenda_exe);
    // Only the two that show entries know of them.
    const both = [_]std.Build.Module.Import{ .{ .name = "frame", .module = frame }, .{ .name = "agenda", .module = agenda }, .{ .name = "planner", .module = planner } };
    for (apps) |name| {
        const with: []const std.Build.Module.Import = if (std.mem.eql(u8, name, "calendar") or std.mem.eql(u8, name, "reminders")) &both else both[0..1];
        const logo = b.path(b.fmt("{s}/ryo-{s}-64.png", .{ name, name }));
        const own = struct {
            fn own(m: Make, root: []const u8, knows: []const std.Build.Module.Import, logo_: std.Build.LazyPath, version_: *std.Build.Step.Options) *std.Build.Module {
                const it = m.module(root);
                for (knows) |x| it.addImport(x.name, x.module);
                it.addAnonymousImport("logo", .{ .root_source_file = logo_ });
                it.addOptions("version", version_);
                return it;
            }
        }.own;
        const main = own(make, b.fmt("{s}/main.zig", .{name}), with, logo, version);
        const exe = b.addExecutable(.{ .name = b.fmt("ryo-{s}", .{name}), .root_module = main });
        exe.pie = true;
        b.installArtifact(exe);
        const shots = b.addExecutable(.{ .name = b.fmt("shots-{s}", .{name}), .root_module = own(make, b.fmt("{s}/scenes.zig", .{name}), with, logo, version) });
        const run = b.addRunArtifact(shots);
        run.addPassthruArgs();
        b.step(b.fmt("shots-{s}", .{name}), b.fmt("Draw {s} into a folder of PNGs", .{name})).dependOn(&run.step);
        const step = b.step(b.fmt("test-{s}", .{name}), b.fmt("Run the tests of {s}", .{name}));
        step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = name, .root_module = main, .filters = filters })).step);
        step.dependOn(&exe.step);
        all.dependOn(step);
    }
    for ([_]struct { []const u8, *std.Build.Module }{ .{ "frame", frame }, .{ "shared", shared }, .{ "agenda", agenda }, .{ "planner", planner } }) |x| {
        const step = b.step(b.fmt("test-{s}", .{x[0]}), b.fmt("Run the tests of {s}", .{x[0]}));
        step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = x[0], .root_module = x[1], .filters = filters })).step);
        all.dependOn(step);
    }
}

const Make = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    strip: bool,
    zui: *std.Build.Module,

    fn module(m: Make, root: []const u8) *std.Build.Module {
        const it = m.b.createModule(.{
            .root_source_file = m.b.path(root),
            .target = m.target,
            .optimize = m.optimize,
            .strip = m.strip,
            .error_tracing = m.optimize == .debug,
            .link_libc = true,
            .stack_protector = if (m.optimize != .debug) true else null,
        });
        it.addImport("zui", m.zui);
        return it;
    }
};
