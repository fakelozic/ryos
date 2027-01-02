//! folio: a keyboard-first Markdown and text editor for Linux, on zui.
//!
//!   zig build -Doptimize=safe     zig-out/bin/folio
//!   zig build test                every test (core and app)
//!   zig build test-core           src/core only: documents, editing, the disk (no window)
//!   zig build test-app            the window, input routing and drawing (headless)
//!   zig build run -- FILE         build and open FILE (inside a sandbox, see README)
//!   zig build replay              the replay scripts in tests/replay (also part of test-core)
//!   zig build test-window         the window on private, invisible Mutter and KWin (tests/window)
//!   zig build bench -Doptimize=ReleaseSafe   what each input costs while writing (src/bench.zig)
//!   scripts/check.sh              everything to run before a commit
//!
//! Two parts:
//!   core  src/core/**   documents, editor commands, disk. Imports zui for text helpers only.
//!   app   src/**        everything else: the zui window, input routing, drawing.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const release = optimize != .debug;
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};
    const strip = b.option(bool, "strip", "Leave out symbols (default: in release builds)") orelse release;

    const version = b.addOptions();
    version.addOption([]const u8, "version", "0.1.0-dev");
    // The commit in build.zig.zon, so that `--version` can't name another.
    const zui_url = @import("build.zig.zon").dependencies.zui.url;
    version.addOption([]const u8, "zui", zui_url[std.mem.findScalarLast(u8, zui_url, '#').? + 1 ..]);

    const core = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    core.addImport("zui", zui);

    // Files and the Trash, which Files has too.
    const shared = b.createModule(.{ .root_source_file = b.path("../shared/root.zig") });
    shared.addImport("zui", zui);

    const app = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .error_tracing = optimize == .debug,
        .link_libc = true, // libxkbcommon is loaded with dlopen
        .stack_protector = if (release) true else null,
    });
    app.addImport("zui", zui);
    app.addImport("core", core);
    app.addImport("shared", shared);
    app.addOptions("build_options", version);
    // The commit it was built from, for `--version` (git, when it is there).
    const git = b.addSystemCommand(&.{ "sh", "-c", "c=$(git rev-parse --short=7 HEAD 2>/dev/null) || exit 0; " ++
        "[ -z \"$(git status --porcelain -- . 2>/dev/null)\" ] || c=\"$c with changes\"; printf %s \"$c\"" });
    git.setCwd(b.path("."));
    git.has_side_effects = true;
    app.addAnonymousImport("commit", .{ .root_source_file = git.captureStdOut(.{}) });
    for ([_][]const u8{ "OFL-JetBrainsMono", "OFL-Inter", "OFL-Geist", "UFL-Ubuntu-copyright", "UFL-Ubuntu" }) |name| {
        app.addAnonymousImport(name, .{ .root_source_file = b.path(b.fmt("assets/fonts/{s}.txt", .{name})) });
    }

    const exe = b.addExecutable(.{ .name = "folio", .root_module = app });
    exe.pie = true;
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Build and run folio").dependOn(&run.step);

    const test_all = b.step("test", "Run every test, and build the app");
    test_all.dependOn(&exe.step);

    // --- core (owner: core agent) -------------------------------------------------------------
    {
        const tests = b.addTest(.{ .name = "core", .root_module = core, .filters = filters });
        const step = b.step("test-core", "Run the core tests (no window), replays included");
        step.dependOn(&b.addRunArtifact(tests).step);
        test_all.dependOn(step);

        // `zig build replay`: every tests/replay/*.replay through the editor (src/core/replay.zig).
        const replay_exe = b.addExecutable(.{ .name = "replay", .root_module = b.createModule(.{
            .root_source_file = b.path("src/core/replay_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }) });
        const replay = b.addRunArtifact(replay_exe);
        // The runner lists the folder itself, and scripts read fixtures: run every time.
        replay.has_side_effects = true;
        replay.addDirectoryArg(b.path("tests/replay"));
        const replay_step = b.step("replay", "Run the replay scripts in tests/replay");
        replay_step.dependOn(&replay.step);
        step.dependOn(&replay.step);

        // zig build vim-compare -- SEED CASES: random keys against a real nvim (compare_main.zig).
        const compare_exe = b.addExecutable(.{ .name = "vim-compare", .root_module = b.createModule(.{
            .root_source_file = b.path("src/core/compare_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }) });
        const compare = b.addRunArtifact(compare_exe);
        compare.has_side_effects = true;
        compare.addFileArg(b.path("tests/nvim/run.lua"));
        compare.setCwd(b.path("."));
        compare.addArg(".zig-cache/vim-compare");
        compare.addPassthruArgs();
        b.step("vim-compare", "Compare random keys with a real nvim: zig build vim-compare -- SEED CASES").dependOn(&compare.step);
        // It must keep compiling.
        step.dependOn(&compare_exe.step);
    }

    // --- app (owner: app agent) ---------------------------------------------------------------
    {
        addFonts(b, app);

        const tests = b.addTest(.{ .name = "app", .root_module = app, .filters = filters });
        const step = b.step("test-app", "Run the app tests (headless)");
        step.dependOn(&b.addRunArtifact(tests).step);
        test_all.dependOn(step);

        // zig build shots -- DIR: PNGs of the view without a screen (src/shots.zig).
        const shots_mod = b.createModule(.{
            .root_source_file = b.path("src/shots.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        shots_mod.addImport("zui", zui);
        shots_mod.addImport("core", core);
        shots_mod.addImport("shared", shared);
        addFonts(b, shots_mod);
        const shots = b.addExecutable(.{ .name = "folio-shots", .root_module = shots_mod });
        const run_shots = b.addRunArtifact(shots);
        run_shots.addFileArg(b.path("fixtures/journal/binsar.md"));
        run_shots.addPassthruArgs();
        b.step("shots", "Draw the view at the reference's sizes: zig build shots -- DIR").dependOn(&run_shots.step);
        // The shots must keep compiling.
        step.dependOn(&shots.step);

        // zig build test-window: the built binary on private compositors (scripts/window-e2e.sh).
        const window = b.addSystemCommand(&.{ "sh", "scripts/window-e2e.sh" });
        window.setCwd(b.path("."));
        window.addArtifactArg(exe);
        window.has_side_effects = true;
        b.step("test-window", "Run the window checks on private, invisible Mutter and KWin").dependOn(&window.step);

        // zig build bench: src/bench.zig, told the commit measured (and whether Folio's files
        // differ from it) by git, only when the bench runs.
        const bench_mod = b.createModule(.{
            .root_source_file = b.path("src/bench.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        bench_mod.addImport("zui", zui);
        bench_mod.addImport("core", core);
        bench_mod.addImport("shared", shared);
        bench_mod.addOptions("build_options", version);
        addFonts(b, bench_mod);
        const bench = b.addExecutable(.{ .name = "folio-bench", .root_module = bench_mod });
        const commit = b.addSystemCommand(&.{ "sh", "-c", "c=$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown); " ++
            "[ -z \"$(git status --porcelain -- . 2>/dev/null)\" ] || c=\"$c with changes\"; echo \"$c\"" });
        commit.setCwd(b.path("."));
        commit.has_side_effects = true;
        const run_bench = b.addRunArtifact(bench);
        run_bench.addFileArg(commit.captureStdOut(.{}));
        run_bench.has_side_effects = true;
        b.step("bench", "Measure what each input costs while writing (use -Doptimize=ReleaseSafe)").dependOn(&run_bench.step);
        step.dependOn(&bench.step);
    }

    // `-Dcheck-run=<id>`: scripts/check.sh passes a fresh id, so every test run step runs again
    // and prints its count instead of "cached" (only the run is redone, not the compile). From zui.
    if (b.option([]const u8, "check-run", "Rerun every test (scripts/check.sh sets a fresh id)")) |id| {
        for (test_all.dependencies.items) |dep| {
            for (dep.dependencies.items) |inner| {
                if (inner.cast(std.Build.Step.Run)) |run_step| run_step.setEnvironmentVariable("FOLIO_CHECK_RUN", id);
            }
        }
    }
}

/// The faces `src/view/fonts.zig` embeds.
fn addFonts(b: *std.Build, module: *std.Build.Module) void {
    for ([_][2][]const u8{ .{ "jb", "JetBrainsMono" }, .{ "inter", "Inter" }, .{ "geist", "Geist" }, .{ "ubuntu", "Ubuntu" } }) |family| {
        for ([_][2][]const u8{ .{ "regular", "Regular" }, .{ "bold", "Bold" }, .{ "italic", "Italic" } }) |style| {
            module.addAnonymousImport(b.fmt("font_{s}_{s}", .{ family[0], style[0] }), .{
                .root_source_file = b.path(b.fmt("assets/fonts/{s}-{s}.ttf", .{ family[1], style[1] })),
            });
        }
    }
}
