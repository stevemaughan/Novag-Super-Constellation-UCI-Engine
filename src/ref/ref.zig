//! The reference engine R (docs/PHASE3_PLAN.md section 3): the original's thinking path,
//! translated one 6502 instruction at a time by tools/port/lift.py into gen_*.zig.
//!
//! HAND-WRITTEN: this interface, state.zig (the state, memory, stack and flag helpers) and the
//! tests below. Everything under gen_*.zig is generated and never edited by hand.
//!
//! A lifted routine is entered as by a JSR: its return address must already be on the 6502 stack
//! in `State.ram` (use `jsr`, which pushes it, or push it yourself). `engineMain` needs none, since
//! EngineMain resets the stack ($80CB TXS). A run ends with `error.EndRun` when it reaches $8134,
//! where the original idles until an interrupt switches away from the search.
//!
//! Entry points (gen_index.zig): `engineMain` (a search, the legality run when the caller has set
//! $3A bit 1 and $0234 as sub_FC42 does, or a ponder run), `bookProbe` (sub_7900), `bookSelect`
//! (sub_A086), and the pure routines of the game-move path (`gameMove` = sub_F144 and the routines
//! it calls, `sideFlip`, the end-of-game checks); every other lifted routine through `g.byAddress`.

const std = @import("std");
pub const state = @import("state.zig");
pub const g = @import("gen_index.zig");
pub const options = @import("gen_options.zig");

pub const State = state.State;
pub const Regs = state.Regs;
pub const Options = options.Options;
pub const Exit = state.Exit;
pub const Observation = state.Observation;

/// How a run of EngineMain ended.
pub const RunEnd = enum {
    /// It reached $8134: the result is in RAM ($0800/$0801 best move, $09F6:$0A0C score, ...).
    ended,
    /// `State.make_limit` was reached: the run was abandoned at a legal make.
    abandoned,
};

/// Runs EngineMain ($80C9) on `s` until it reaches $8134.
pub fn engineMain(s: *State) Exit!RunEnd {
    g.engineMain(s) catch |e| switch (e) {
        error.EndRun => return .ended,
        error.Abandoned => return .abandoned,
        else => return e,
    };
    // EngineMain has no RTS: it can only end at $8134.
    unreachable;
}

/// The legality run of a user move: EngineMain on the $8121-$8131 path, which the caller selects
/// by setting $3A bit 1 and the maximum ply in $0234, as the user interface's sub_FC42 does before
/// it resumes the search coroutine ($FC42-$FC52; A = 2 at the user-move site $FCCD).
pub fn legalityRun(s: *State) Exit!RunEnd {
    std.debug.assert(s.ram[0x3A] & 0x02 != 0);
    return engineMain(s);
}

/// Calls the lifted routine `entry` as a JSR would from `ret - 3`: pushes `ret - 1`, runs it and
/// checks the return address it leaves.
pub fn jsr(s: *State, entry: *const fn (*State) Exit!void, ret: u16) Exit!void {
    s.pushRet(ret);
    try entry(s);
    try s.popRet(ret, ret -% 3);
}

test "R: the index lists every entry point once, in address order" {
    var prev: u32 = 0;
    for (g.entries) |e| {
        try std.testing.expect(@as(u32, e.addr) > prev or prev == 0);
        prev = e.addr;
        try std.testing.expect(g.byAddress(e.addr) != null);
    }
    try std.testing.expectEqual(@as(usize, g.entry_count), g.entries.len);
    try std.testing.expect(g.byAddress(0x0000) == null);
}

test "R: the golden baseline preset is the oracle's mask" {
    const b = Options.golden_baseline;
    try std.testing.expectEqual(b, Options.fromMask(Options.baseline_mask, 0));
    try std.testing.expect(!Options.original.ponder and !Options.original.fix_killer_double_push);
    try std.testing.expect(!b.rng and !b.fix_killer_double_push and !b.fix_king_passed_pawn_branch);
}

test "R: sub_FC8D on a hand-made history entry" {
    // sub_FC8D ($FC8D-$FC95): LDA $0400,X / ORA $04FF,X / AND #$77 / RTS.
    var ram: [0x1000]u8 = @splat(0);
    ram[0x0405] = 0x80;
    ram[0x0504] = 0x13;
    var s = State.init(&ram, .{});
    s.r.x = 5;
    s.sp = 0xF0;
    try jsr(&s, g.byAddress(0xFC8D).?, 0x1234);
    try std.testing.expectEqual(@as(u8, 0x13), s.r.a);
    try std.testing.expect(!s.r.z and !s.r.n);
    try std.testing.expectEqual(@as(u8, 0xF0), s.sp);
    // The JSR's return address ($1233) is left below the stack pointer, as on the 6502.
    try std.testing.expectEqual(@as(u8, 0x12), s.ram[0x1F0]);
    try std.testing.expectEqual(@as(u8, 0x33), s.ram[0x1EF]);
}

test "R: a corrupted return address is detected" {
    // sub_FB13 ($FB13-$FB1A): PHA / LDA #0 / STA $0100,X / PLA / RTS. With X = $F0 and SP = $F2 the
    // STA lands on the JSR's own return address (at $01F1/$01F2): the RTS would go elsewhere.
    var ram: [0x1000]u8 = @splat(0);
    var s = State.init(&ram, .{});
    s.r.x = 0xF2;
    s.sp = 0xF2;
    try std.testing.expectError(error.StackMismatch, jsr(&s, g.byAddress(0xFB13).?, 0x4000));
}

test "DEV-001: VerifyKillerMove and a White double pawn push, original and fixed" {
    // VerifyKillerMove ($8CE8-$8D42), Y = the killer's to-square, $0E its from-square. A White pawn
    // (slot $18, type 0) on e2 ($64) with e3 and e4 empty, killer e2-e4 ($64-$44), side $10.
    // $8D0B ADC $F0 leaves C = 1, so without the CLC the second step ($8D14) gives $45, not $44.
    var ram: [0x1000]u8 = @splat(0);
    ram[0x0108 + 0x64] = 0x18;
    ram[0xD0 + 0x18] = 0;
    ram[0x27] = 0x10;
    ram[0x0E] = 0x64;
    var results: [2]bool = undefined;
    for ([_]bool{ false, true }, 0..) |fix, i| {
        var s = State.init(&ram, .{ .fix_killer_double_push = fix });
        s.r.y = 0x44;
        s.sp = 0xF0;
        try jsr(&s, g.byAddress(0x8CE8).?, 0x1234);
        results[i] = s.r.c;
    }
    try std.testing.expect(!results[0]); // the original rejects the killer (C = 0)
    try std.testing.expect(results[1]); // the fix accepts it (C = 1)
}

test "DEV-003: EvalKing's passed-pawn interception loop, original and fixed" {
    // EvalKing ($9920-$99DC) for White ($27 = $10): king alone ($0B38 = $1E) on e3 ($54) in an
    // endgame ($3C bit 7), no capture at ply 1, the passed pawn in $0BBD a Black slot ($25) that
    // stands on none of e4, e5, e6. The original's $99D5 BMI is never taken, so $99D7 adds $20 to
    // the score in $08:$09; the fix exits at $99DC without it.
    var ram: [0x1000]u8 = @splat(0);
    ram[0x27] = 0x10;
    ram[0xB0 + 0x10] = 0x54;
    ram[0x3C] = 0x80;
    ram[0x22] = 1;
    ram[0x0B38] = 0x1E;
    ram[0x0BBD] = 0x25;
    var score: [2]u16 = undefined;
    for ([_]bool{ false, true }, 0..) |fix, i| {
        var s = State.init(&ram, .{ .fix_king_passed_pawn_branch = fix });
        s.sp = 0xF0;
        try jsr(&s, g.byAddress(0x9920).?, 0x1234);
        score[i] = (@as(u16, s.ram[0x08]) << 8) | s.ram[0x09];
    }
    try std.testing.expectEqual(score[1] +% 0x20, score[0]);
}

test "DEV-005: EvalMovedPiece's oscillation test on stale moves, original and baseline" {
    // EvalMovedPiece ($A238-$A275) at synthetic ply 2 ($1A != 0 skips EvalPiece, so $08:$09 = 0),
    // for White's slot $12. The stale move registers hold a move and its reversal: from[2] = to[0]
    // and to[2] = from[0], so the original's $A241-$A24F subtracts $10. The baseline skips the test
    // for sub_A5F9's call only (JSR at $A6F6); the search's call (JSR at $88BA) keeps it.
    var ram: [0x1000]u8 = @splat(0);
    ram[0x1A] = 1;
    ram[0x22] = 2;
    ram[0x54 + 0] = 0x64;
    ram[0x69 + 0] = 0x44;
    ram[0x54 + 2] = 0x44;
    ram[0x69 + 2] = 0x64;
    ram[0xA8 + 2] = 0x12;
    ram[0x0AA3 + 0x12] = 0x03; // base material $0340
    ram[0x0AC3 + 0x12] = 0x40;
    const Case = struct { on: bool, ret: u16, want: u16, applied: u64 };
    for ([_]Case{
        .{ .on = false, .ret = 0xA6F9, .want = 0x0330, .applied = 0 }, // the original
        .{ .on = true, .ret = 0xA6F9, .want = 0x0340, .applied = 1 }, // the baseline, root set-up
        .{ .on = true, .ret = 0x88BD, .want = 0x0330, .applied = 0 }, // the baseline, in the search
    }) |c| {
        var s = State.init(&ram, .{ .dev005 = c.on });
        s.sp = 0xF0;
        try jsr(&s, g.byAddress(0xA238).?, c.ret);
        const value = (@as(u16, s.ram[0x0AE3 + 0x12]) << 8) | s.ram[0x0B03 + 0x12];
        try std.testing.expectEqual(c.want, value);
        try std.testing.expectEqual(c.applied, s.iv_applied[2]);
        try std.testing.expectEqual(c.applied, s.iv_changed[2]);
        // The stale bytes keep their values for any other reader.
        try std.testing.expectEqualSlices(u8, ram[0x54..0x58], s.ram[0x54..0x58]);
        try std.testing.expectEqualSlices(u8, ram[0x69..0x6D], s.ram[0x69..0x6D]);
    }
}

test "Q11: a square test reads the user interface's stack off the board, and any byte there is safe" {
    // sub_C800 ($C800-$C813): LDA BOARD_SLOT,X with X = $F6, a square above rank 8, reads $01FE,
    // the top of the user interface's stack (docs/OPEN_QUESTIONS.md Q11). Holding a Black slot
    // ($25) there, with White to move ($27 = $10), sends the type byte $D0 + $25 = $F5 to
    // $C80F LDA $EC78,X: with $F0 in $F5 that reads $ED68, in the boot code (rom_data_ranges.txt,
    // TBL_PIECE_MASK_OVERRUN_2). Found with tools/port/compare_fast.py, seed 77031.
    var ram: [0x1000]u8 = @splat(0);
    ram[0x0108 + 0xF6] = 0x25;
    ram[0xD0 + 0x25] = 0xF0;
    ram[0x27] = 0x10;
    var s = State.init(&ram, .{});
    s.r.x = 0xF6;
    s.sp = 0xE0;
    try jsr(&s, g.byAddress(0xC800).?, 0x1234);
    try std.testing.expectEqual(@import("../rom.zig").read(0xED68), s.r.a);
}
