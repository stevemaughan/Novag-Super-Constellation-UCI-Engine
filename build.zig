//! Build of the Novag Super Constellation UCI engine (Zig 0.17.1, .zigversion).
//!
//! In the working project, which is inside a synced folder, build through tools/port/zb.cmd,
//! which puts the Zig cache and the install prefix under %TEMP%\sconst_zig. Steps:
//!   zig build                  the `supercon` executable
//!   zig build run              run it
//!   zig build test             every test, in Debug and in ReleaseSafe
//!   zig build test-debug       every test, Debug only
//!   zig build test-safe        every test, ReleaseSafe only
//!   zig build unverified       count the UNVERIFIED tags under src/ (fails unless zero,
//!                              or -Dallow-unverified=true)
//!   zig build integrity        reference/ against CHECKSUMS.txt, the ROM bytes, and every
//!                              generated file under src/ against its generator (skipped
//!                              when reference/ is absent; needs Python when present)
//!   zig build check            test + unverified + integrity
//!   zig build test-report      run the tests and print what they report (counts, skips)
//!   zig build ref-fuzz         run R on a case file (tools/port/fuzz_ref.py)
//!   zig build release          every shipped executable, ReleaseFast, into <prefix>/release/

const std = @import("std");

/// The golden files the tests read; a change to any of them re-runs the tests.
const golden_files = [_][]const u8{ "manifest.json", "searches.json", "book.json", "states.json", "makes.json", "makes.bin", "levels.bin" };

/// The engine's compile-time switches (src/fast/, src/ref/): the name in `ref_config`, the `-D`
/// option, its help text and its default. One table, so that `zig build release` builds with the
/// same defaults as `zig build`.
const Switch = struct { field: []const u8, flag: []const u8, help: []const u8, default: bool };
const switches = [_]Switch{
    .{ .field = "capture_scan", .flag = "capture-scan", .help = "Skip non-attacking mailbox slots in UCI play", .default = true },
    .{ .field = "split_ply", .flag = "split-ply", .help = "F: use the original separate per-ply array mapping", .default = false },
    .{ .field = "target_cache", .flag = "target-cache", .help = "F: cache root target evaluations", .default = true },
    .{ .field = "local_regs", .flag = "local-regs", .help = "F: keep move generation and legality registers local", .default = true },
    .{ .field = "align_regs", .flag = "align-regs", .help = "F: align the working registers separately from the stack address", .default = true },
    .{ .field = "local_stack", .flag = "local-stack", .help = "F: keep the Search return-address location local", .default = true },
    .{ .field = "local_dispatch", .flag = "local-dispatch", .help = "F: dispatch EvalPiece from the two ROM bytes directly", .default = true },
    .{ .field = "local_delta", .flag = "local-delta", .help = "F: keep dynamic values and the incremental score local through EvalMoveDelta", .default = true },
    .{ .field = "pawn_walk", .flag = "pawn-walk", .help = "F: scan a file for an enemy pawn using a local square", .default = true },
    .{ .field = "local_knight", .flag = "local-knight", .help = "F: keep the knight fork count and slot cursors local", .default = true },
    .{ .field = "inline_pawns", .flag = "inline-pawns", .help = "F: inline pawn probes and read on-board slots directly", .default = true },
    .{ .field = "stack_range", .flag = "stack-range", .help = "F: use one unsigned stack interval check", .default = true },
    .{ .field = "local_victims", .flag = "local-victims", .help = "F: scan fresh capture targets with local cursors", .default = true },
    .{ .field = "capture_probes", .flag = "capture-probes", .help = "F: bound both pawn slot probes once per fresh capture scan", .default = true },
    .{ .field = "capture_ray", .flag = "capture-ray", .help = "F: use a direct ray between on-board endpoints during fresh capture scans", .default = true },
    .{ .field = "vector_attackers", .flag = "vector-attackers", .help = "F: test 16 capture slots together on x86-64 AVX-512 VBMI targets", .default = true },
    .{ .field = "inline_checks", .flag = "inline-checks", .help = "F: inline piece and discovered-check tests", .default = true },
    .{ .field = "inline_piece_load", .flag = "inline-piece-load", .help = "F: inline the slot and square load before testing a piece attack", .default = true },
    .{ .field = "inline_unmake", .flag = "inline-unmake", .help = "F: inline UnmakeMove at the two Search return paths", .default = true },
    .{ .field = "vector_checks", .flag = "vector-checks", .help = "F: also use the attacker slot filter in IsSquareAttacked", .default = true },
    .{ .field = "pin_ray", .flag = "pin-ray", .help = "F: walk the on-board ray from the king to a vacated square directly", .default = true },
    .{ .field = "masked_board", .flag = "masked-board", .help = "F: access the masked make and unmake squares directly", .default = true },
    .{ .field = "board_slots", .flag = "board-slots", .help = "F: skip the stack test for board slot addresses below $0180", .default = true },
    .{ .field = "local_ray", .flag = "local-ray", .help = "F: test the experimental local sliding ray walk", .default = false },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The engine's compile-time switches (`switches`, above) and the reference engine's: cycle
    // counting for the reference mode (decision 11) is off in every build but `ref-fuzz`.
    var switch_values: [switches.len]bool = undefined;
    inline for (switches, &switch_values) |s, *v| v.* = b.option(bool, s.flag, s.help) orelse s.default;
    // -Dwin7=true builds the engine for Windows 7 and 8: src/uci/win7_io.zig in place of
    // std.Io.Threaded, which needs Windows 10 (docs/UCI.md, "Windows 7 build"). Windows targets
    // only, ReleaseFast or ReleaseSafe; use -Dtarget=x86_64-windows.win7 or x86-windows.win7.
    const win7 = b.option(bool, "win7", "Build the engine for Windows 7 (Windows targets only)") orelse false;
    const ref_config = engineConfig(b, &switch_values, win7);

    const exe = b.addExecutable(.{
        .name = "supercon",
        .root_module = b.createModule(.{
            .root_source_file = b.path(if (win7) "src/main_win7.zig" else "src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addOptions("ref_config", ref_config);
    b.installArtifact(exe);
    const run_exe = b.addRunArtifact(exe);
    run_exe.addPassthruArgs();
    b.step("run", "Run the engine").dependOn(&run_exe.step);

    // Where the tests find the golden files and reference/ (absolute paths at make time).
    // -Dreference-dir points the reference checks elsewhere, e.g. at a missing folder to see the skip.
    const reference_dir: std.Build.LazyPath = if (b.option([]const u8, "reference-dir", "Folder holding the reference files (default: reference)")) |p|
        b.graph.cwdRelativePath(p)
    else
        b.path("reference");
    const test_config = b.addOptions();
    test_config.addOptionPathUntracked("golden_dir", b.path("tests/golden"));
    test_config.addOptionPathUntracked("reference_dir", reference_dir);
    // The scenario inputs the golden files were recorded from (Set Up's men, the keys pressed).
    test_config.addOptionPathUntracked("corpus_path", b.path("tests/scenarios/corpus.json"));
    // The time manager's vectors (tools/port/uci_time/gen_timecontrol_vectors.py).
    test_config.addOptionPathUntracked("timecontrol_dir", b.path("tests/timecontrol"));
    // Match ordinary UCI play. -Dshell-engine=reference exercises R through the same shell.
    const shell_engine = b.option([]const u8, "shell-engine", "The engine the shell's tests run on: fast (default) or reference") orelse "fast";
    test_config.addOption([]const u8, "shell_engine", shell_engine);
    // F against R on generated positions (src/fast/compare_test.zig)
    test_config.addOption(u64, "fast_compare_games", b.option(u64, "fast-compare-games", "F compare: games to generate (default 8)") orelse 8);
    test_config.addOption(u64, "fast_compare_seed", b.option(u64, "fast-compare-seed", "F compare: seed (default 1)") orelse 1);
    test_config.addOption(u8, "fast_compare_max_level", b.option(u8, "fast-compare-max-level", "F compare: highest Training level (default 4)") orelse 4);
    test_config.addOptionPathUntracked("fixes_dir", b.path("tools/port/fixes"));

    const test_step = b.step("test", "Run every test in Debug and ReleaseSafe");
    const show = b.addExecutable(.{
        .name = "show_files",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/port/show_files.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const report = b.addRunArtifact(show);
    report.stdio = .inherit;
    b.step("test-report", "Run every test and print the counts the tests report").dependOn(&report.step);
    const modes = [_]struct { mode: std.builtin.OptimizeMode, step: []const u8, desc: []const u8 }{
        .{ .mode = .Debug, .step = "test-debug", .desc = "Run every test in Debug" },
        .{ .mode = .ReleaseSafe, .step = "test-safe", .desc = "Run every test in ReleaseSafe" },
    };
    for (modes) |m| {
        const mod = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = m.mode,
        });
        mod.addOptions("test_config", test_config);
        mod.addOptions("ref_config", ref_config);
        if (m.mode == .debug) {
            const levels = b.addTest(.{ .name = "levels", .root_module = mod, .filters = &.{"regular levels"} });
            const run_levels = b.addRunArtifact(levels);
            run_levels.stdio = .inherit;
            run_levels.addFileInput(b.path("tests/golden/levels.bin"));
            b.step("test-levels", "Check regular levels against timed ROM recordings").dependOn(&run_levels.step);
        }
        const tests = b.addTest(.{ .name = m.step, .root_module = mod });
        const run_tests = b.addRunArtifact(tests);
        // Run the test binary on its own (not through the build runner's test protocol) with its
        // output captured: a passing run prints nothing, a failing one prints all of it, and
        // `test-report` prints it on request.
        run_tests.stdio = .infer_from_args;
        const test_log = run_tests.captureStdErr(.{});
        report.addArg(m.step);
        report.addFileArg(test_log);
        for (golden_files) |f| run_tests.addFileInput(b.path(b.fmt("tests/golden/{s}", .{f})));
        run_tests.addFileInput(b.path("tests/scenarios/corpus.json"));
        for ([_][]const u8{ "timecontrol.zst", "timecontrol_fixed.zst", "timecontrol_sc.zst" }) |f|
            run_tests.addFileInput(b.path(b.fmt("tests/timecontrol/{s}", .{f})));
        const mode_step = b.step(m.step, m.desc);
        mode_step.dependOn(&run_tests.step);
        test_step.dependOn(&run_tests.step);
        // A read of an unpopulated ROM address must panic when runtime safety is on.
        const probe = romProbe(b, target, m.mode);
        probe.addCheck(.{ .expect_stderr_match = "panic: ROM read of $80C9, which is not in src/rom_data.zig" });
        probe.addCheck(.{ .expect_term = if (@import("builtin").os.tag == .windows) .{ .exited = 3 } else .{ .signal = .ABRT } });
        mode_step.dependOn(&probe.step);
        test_step.dependOn(&probe.step);
    }
    // Original archived corpus. Keep this independent of the format 2 loader.
    const archive_mod = b.createModule(.{
        .root_source_file = b.path("src/format1_test.zig"),
        .target = target,
        .optimize = .Debug,
    });
    archive_mod.addOptions("test_config", test_config);
    archive_mod.addOptions("ref_config", ref_config);
    const archive = b.addTest(.{ .name = "format1", .root_module = archive_mod, .filters = &.{"format 1 with hardware"} });
    const replay = b.addRunArtifact(archive);
    replay.stdio = .inherit;
    replay.addFileInput(b.path("tests/golden/format1.bin"));
    b.step("test-format1", "Replay format 1 with interrupts and every intervention off").dependOn(&replay.step);
    test_step.dependOn(&replay.step);

    // ... and read zero when it is off.
    const probe_fast = romProbe(b, target, .ReleaseFast);
    probe_fast.addCheck(.{ .expect_stderr_exact = "rom.read($80C9) = $00\n" });
    probe_fast.expectExitCode(0);
    test_step.dependOn(&probe_fast.step);

    const allow_unverified = b.option(bool, "allow-unverified", "Report UNVERIFIED tags without failing (zig build unverified)") orelse false;
    const counter = b.addExecutable(.{
        .name = "count_unverified",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/port/count_unverified.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const run_counter = b.addRunArtifact(counter);
    run_counter.addDirectoryArg2(b.path("src"), .{ .make_absolute = true });
    if (allow_unverified) run_counter.addArg("--allow");
    run_counter.has_side_effects = true;
    run_counter.stdio = .inherit; // its report is output, not an error message
    const unverified_step = b.step("unverified", "Count the UNVERIFIED tags under src/ (AGENTS.md section 2.7)");
    unverified_step.dependOn(&run_counter.step);

    const python = b.option([]const u8, "python", "Python used by `zig build integrity` (default: python)") orelse "python";
    const integrity = b.addExecutable(.{
        .name = "integrity",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/port/integrity.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{
                .name = "reference_check",
                .module = b.createModule(.{ .root_source_file = b.path("src/reference_check.zig") }),
            }},
        }),
    });
    const run_integrity = b.addRunArtifact(integrity);
    run_integrity.addDirectoryArg2(b.path("."), .{ .make_absolute = true });
    run_integrity.addDirectoryArg2(reference_dir, .{ .make_absolute = true });
    run_integrity.addArg(python);
    run_integrity.has_side_effects = true;
    run_integrity.stdio = .inherit;
    const integrity_step = b.step("integrity", "Check reference/ and every generated file under src/ (skipped without reference/)");
    integrity_step.dependOn(&run_integrity.step);

    // The lifter's fuzz (tools/port/fuzz_ref.py, gate C of step 2) runs R on a case file with cycle
    // counting on: src/ref/fuzz_runner.zig, ReleaseSafe.
    const fuzz_cases = b.option([]const u8, "ref-fuzz-cases", "ref-fuzz: the case file (absolute path)") orelse "";
    const fuzz_out = b.option([]const u8, "ref-fuzz-out", "ref-fuzz: the result file (absolute path)") orelse "";
    const fuzz_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    fuzz_mod.addOptions("test_config", test_config);
    const fuzz_cycles = b.option(bool, "ref-fuzz-cycles", "ref-fuzz: count cycles (default true)") orelse true;
    const fuzz_makes = b.option([]const u8, "ref-fuzz-makes", "ref-fuzz: also write every case's make log here (absolute path)") orelse "";
    fuzz_mod.addOptions("ref_config", refConfig(b, fuzz_cycles, fuzz_cases, fuzz_out, fuzz_makes));
    const fuzz_tests = b.addTest(.{ .name = "ref-fuzz", .root_module = fuzz_mod, .filters = &.{"ref fuzz runner"} });
    const run_fuzz = b.addRunArtifact(fuzz_tests);
    run_fuzz.stdio = .infer_from_args;
    _ = run_fuzz.captureStdErr(.{});
    run_fuzz.has_side_effects = true;
    b.step("ref-fuzz", "Run R on -Dref-fuzz-cases, writing -Dref-fuzz-out (tools/port/fuzz_ref.py)").dependOn(&run_fuzz.step);

    // The fast engine F's tests alone (src/fast_tests.zig), for a quick loop while F is built:
    // -Dfast-mode=debug|safe (default debug), -Dfast-filter=TEXT; output always shown.
    const fast_mode = b.option(std.builtin.OptimizeMode, "fast-mode", "fast-test: optimize mode (default Debug)") orelse .debug;
    const fast_filter = b.option([]const u8, "fast-filter", "fast-test: run only tests whose name contains this");
    const fast_mod = b.createModule(.{
        .root_source_file = b.path("src/fast_tests.zig"),
        .target = target,
        .optimize = fast_mode,
    });
    fast_mod.addOptions("test_config", test_config);
    fast_mod.addOptions("ref_config", ref_config);
    const fast_tests = b.addTest(.{
        .name = "fast-test",
        .root_module = fast_mod,
        .filters = if (fast_filter) |t| b.dupeStrings(&.{t}) else &.{},
    });
    const fast_step = b.step("fast-test", "Run the fast engine's tests only (-Dfast-mode, -Dfast-filter)");
    const jobs = b.option(u8, "fast-compare-jobs", "Independent test processes with consecutive seeds, games per process") orelse 1;
    if (jobs == 0) @panic("fast-compare-jobs must be positive");
    const job_report = b.addRunArtifact(show);
    job_report.stdio = .inherit;
    for (0..jobs) |i| {
        const run_fast = b.addRunArtifact(fast_tests);
        run_fast.setEnvironmentVariable("SCONST_COMPARE_JOB", b.fmt("{d}", .{i}));
        for (golden_files) |f| run_fast.addFileInput(b.path(b.fmt("tests/golden/{s}", .{f})));
        if (jobs == 1) {
            run_fast.stdio = .inherit;
            run_fast.has_side_effects = true;
            fast_step.dependOn(&run_fast.step);
        } else {
            // An inherited terminal serialises the workers. Collect their reports instead.
            run_fast.stdio = .infer_from_args;
            job_report.addArg(b.fmt("comparison job {d}", .{i}));
            job_report.addFileArg(run_fast.captureStdErr(.{}));
        }
    }
    if (jobs > 1) fast_step.dependOn(&job_report.step);

    // R's game driver on generated games (tools/port/compare_driver.py): src/ref/drive_runner.zig,
    // ReleaseSafe.
    const drive_script = b.option([]const u8, "ref-drive-script", "ref-drive: the game script (absolute path)") orelse "";
    const drive_out = b.option([]const u8, "ref-drive-out", "ref-drive: the output file (absolute path)") orelse "";
    const drive_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    drive_mod.addOptions("test_config", test_config);
    drive_mod.addOptions("ref_config", refConfigDrive(b, false, "", "", "", drive_script, drive_out));
    const drive_tests = b.addTest(.{ .name = "ref-drive", .root_module = drive_mod, .filters = &.{"ref drive runner"} });
    const run_drive = b.addRunArtifact(drive_tests);
    run_drive.stdio = .infer_from_args;
    _ = run_drive.captureStdErr(.{});
    run_drive.has_side_effects = true;
    b.step("ref-drive", "Play -Dref-drive-script through R's game driver, writing -Dref-drive-out (tools/port/compare_driver.py)").dependOn(&run_drive.step);

    // `zig build release` (decision 39): the builds that are shipped, each ReleaseFast, stripped,
    // for the baseline processor of its target, with every switch at its default, in
    // <prefix>/release/ (tools/port/zb.cmd: %TEMP%\sconst_zig\out\release). docs/PORT_STATUS.md,
    // "Release builds", says how far each has been run.
    const release_step = b.step("release", "Build every shipped executable into <prefix>/release/");
    var default_values: [switches.len]bool = undefined;
    inline for (switches, &default_values) |s, *v| v.* = s.default;
    for (release_targets) |rt| {
        const query = std.Target.Query.parse(.{ .arch_os_abi = rt.triple, .cpu_features = rt.cpu }) catch @panic("bad release target");
        const rexe = b.addExecutable(.{
            .name = rt.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(if (rt.win7) "src/main_win7.zig" else "src/main.zig"),
                .target = b.resolveTargetQuery(query),
                .optimize = .ReleaseFast,
                .strip = true,
            }),
        });
        rexe.root_module.addOptions("ref_config", engineConfig(b, &default_values, rt.win7));
        const install = b.addInstallArtifact(rexe, .{ .dest_dir = .{ .override = .{ .custom = "release" } } });
        release_step.dependOn(&install.step);
    }

    const check_step = b.step("check", "test, unverified and integrity");
    check_step.dependOn(test_step);
    check_step.dependOn(unverified_step);
    check_step.dependOn(integrity_step);
}

/// The shipped builds (decision 39): the release formats of MChess Pro 8. Each is built for the
/// baseline processor of its target, so the Windows and Linux 64-bit Intel files run on every
/// 64-bit processor (and F's AVX-512 capture screen is not compiled in). The Linux and Android
/// files are static. The two Windows 7 builds run on Windows 7 and 8, which the standard Windows
/// builds do not (src/uci/win7_io.zig); the 32-bit one also runs on 64-bit Windows. Linux for
/// 32-bit ARM is for ARMv7-A processors with NEON and hardware floating point, as Stockfish's
/// ARCH=armv7-neon; it is the file in the package for Millennium's Phoenix
/// (tools/scripts/make_phoenix_package.py).
const ReleaseTarget = struct { name: []const u8, triple: []const u8, cpu: []const u8 = "baseline", win7: bool = false };
const release_targets = [_]ReleaseTarget{
    .{ .name = "supercon-windows-x64", .triple = "x86_64-windows" },
    .{ .name = "supercon-windows-x86", .triple = "x86-windows" },
    .{ .name = "supercon-windows-arm64", .triple = "aarch64-windows" },
    .{ .name = "supercon-windows7-x64", .triple = "x86_64-windows.win7", .win7 = true },
    .{ .name = "supercon-windows7-x86", .triple = "x86-windows.win7", .win7 = true },
    .{ .name = "supercon-macos-arm64", .triple = "aarch64-macos" },
    .{ .name = "supercon-linux-x64", .triple = "x86_64-linux-musl" },
    .{ .name = "supercon-linux-arm64", .triple = "aarch64-linux-musl" },
    .{ .name = "supercon-linux-armv7", .triple = "arm-linux-musleabihf", .cpu = "generic+v7a+neon" },
    .{ .name = "supercon-android-arm64", .triple = "aarch64-linux-android" },
};

/// The options module `ref_config` of the engine: the reference engine's settings for play and
/// the compile-time switches at `values` (in the order of `switches`).
fn engineConfig(b: *std.Build, values: *const [switches.len]bool, win7: bool) *std.Build.Step.Options {
    const o = refConfigAll(b, false, "", "", "", "", "", win7);
    inline for (switches, values) |s, v| o.addOption(bool, s.field, v);
    return o;
}

/// The options module `ref_config` of src/ref/ (state.zig, fuzz_runner.zig).
fn refConfig(b: *std.Build, count_cycles: bool, fuzz_cases: []const u8, fuzz_out: []const u8, fuzz_makes: []const u8) *std.Build.Step.Options {
    return refConfigDrive(b, count_cycles, fuzz_cases, fuzz_out, fuzz_makes, "", "");
}

/// `refConfig` with the game-driver runner's files (src/ref/drive_runner.zig).
fn refConfigDrive(b: *std.Build, count_cycles: bool, fuzz_cases: []const u8, fuzz_out: []const u8, fuzz_makes: []const u8, drive_script: []const u8, drive_out: []const u8) *std.Build.Step.Options {
    return refConfigAll(b, count_cycles, fuzz_cases, fuzz_out, fuzz_makes, drive_script, drive_out, false);
}

/// `refConfigDrive` with the Windows 7 switch (src/uci/win7_io.zig, src/uci/pipe_io.zig).
fn refConfigAll(b: *std.Build, count_cycles: bool, fuzz_cases: []const u8, fuzz_out: []const u8, fuzz_makes: []const u8, drive_script: []const u8, drive_out: []const u8, win7: bool) *std.Build.Step.Options {
    const o = b.addOptions();
    o.addOption(bool, "win7", win7);
    o.addOption(bool, "count_cycles", count_cycles);
    o.addOption([]const u8, "fuzz_cases", fuzz_cases);
    o.addOption([]const u8, "fuzz_out", fuzz_out);
    o.addOption([]const u8, "fuzz_makes", fuzz_makes);
    o.addOption([]const u8, "drive_script", drive_script);
    o.addOption([]const u8, "drive_out", drive_out);
    return o;
}

/// tools/port/rom_probe.zig built in `mode`, run with its output checked by the caller.
fn romProbe(b: *std.Build, target: std.Build.ResolvedTarget, mode: std.builtin.OptimizeMode) *std.Build.Step.Run {
    const exe = b.addExecutable(.{
        .name = b.fmt("rom_probe_{t}", .{mode}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/port/rom_probe.zig"),
            .target = target,
            .optimize = mode,
            .imports = &.{.{ .name = "rom", .module = b.createModule(.{ .root_source_file = b.path("src/rom.zig") }) }},
        }),
    });
    const run = b.addRunArtifact(exe);
    run.setName(b.fmt("rom probe ({t}): unpopulated read", .{mode}));
    return run;
}
