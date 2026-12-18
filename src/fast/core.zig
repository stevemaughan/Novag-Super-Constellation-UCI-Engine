//! HAND-WRITTEN. The fast engine F (docs/PHASE3_PLAN.md section 4): its state and the hand-over
//! with the reference engine R.
//!
//! F replaces the search tree only: R's lifted `EngineMain` and `PreScanRoot` call Search ($8657)
//! at $81D1 and $834F, and when `State.tree` is set those two JSRs call `treeEntry` instead
//! (tools/port/lift.py TREE_ENTRIES). Everything Search reaches is hand-written in src/fast/;
//! everything else (root evaluation, the Pre-Scan Heuristic, the root sort, the book, the game-move
//! path, the time allocator) stays R's lifted code, on the same image.
//!
//! The hand-over (what each side may assume):
//!   * at entry, R has pushed the JSR's return address on the 6502 stack in the image and left the
//!     registers in `State.r` (A = the maximum-ply argument; Search reads nothing else from them);
//!   * F works on the 4 KB image `State.ram` at the ROM's addresses. Search writes the two
//!     return-address bytes below the entry stack pointer. A read of a deeper tree frame
//!     hands the search back to R (see `inTreeStack` and `stackRead`).
//!   * at exit (a return, or `EndRun` / `Abandoned` from inside the tree) the per-ply fields are
//!     in the image and F leaves A X Y and the flags as R's Search leaves them at its RTS
//!     (EngineMain and PreScanRoot read none of them after the call: $81D4 LDA $1A, $8352 ...).
//!
//! Standard depth works directly on the packed RAM image. With -Dsplit-ply the per-ply
//! arrays (decision 15) are separate arrays (`Ply`), each with `cap` entries. In the
//! original they are 21-byte arrays packed side by side, so an index outside an array's own 21
//! entries reaches the neighbouring array, and three of them overlap other data (`ZP_MOVE_SLOT`
//! runs into the slot squares at $B0, `RAM_GEN_DIRCNT` into the per-slot base material at
//! $0AA3). For the separate layout only, `map` gives, for each image byte inside a
//! per-ply array, the array and index that hold it, and every access F makes through `rd`/`wr`
//! goes there. An access by array and index (`ply.get`) that falls outside the array's own window
//! is turned back into its address and goes the same way.
//!
//! In extended iterations (DEV-025), indices 20..33 use State.tail in either layout.
//! On error.Unsupported, treeEntry restores the entry snapshot. R replays ordinary
//! iterations. Beyond R's limit, the search stops with the last completed result.

const std = @import("std");
const ref = @import("../ref/ref.zig");
const rom = @import("../rom.zig");
pub const split_ply = @import("ref_config").split_ply;

pub const State = ref.State;
pub const Regs = ref.Regs;

/// How a search in F can end other than by returning: R's exits, and the cases F hands to R.
pub const Err = ref.Exit || error{
    /// A case F cannot follow on its own data (see `treeEntry`). Raised
    /// for: a make or unmake through slot 0 (a stale PV move's castling or en passant flag whose
    /// second man is missing: docs/PHASE3_PLAN.md section 8), and a square test that reads the part
    /// of the stack page the original's tree writes (`stackRead`).
    Unsupported,
};

/// One per-ply array of the original: its first byte, and the index range of the image bytes it
/// holds by itself (`lo` <= index < `hi`; lo can be negative: RAM_BEST_SC holds index -1).
pub const Array = struct {
    name: []const u8,
    base: u16,
    lo: i8,
    hi: i8,
};

/// The per-ply arrays, in address order. Each holds the image bytes from `base + lo` up to the next
/// array's first byte (or 21 entries), so that together they hold every byte of the original's
/// packed arrays exactly once.
pub const arrays = [_]Array{
    .{ .name = "ZP_PLY_FLAGS", .base = 0x3F, .lo = 0, .hi = 21 },
    .{ .name = "ZP_MOVE_FROM", .base = 0x54, .lo = 0, .hi = 21 },
    .{ .name = "ZP_MOVE_TO", .base = 0x69, .lo = 0, .hi = 21 },
    .{ .name = "ZP_GEN_PHASE", .base = 0x7E, .lo = 0, .hi = 21 },
    .{ .name = "ZP_CAPT_SLOT", .base = 0x93, .lo = 0, .hi = 21 },
    .{ .name = "ZP_MOVE_SLOT", .base = 0xA8, .lo = 0, .hi = 21 }, // $A8-$BC; $B0+ are also slot squares 0..$C
    .{ .name = "RAM_PV_LEN", .base = 0x0200, .lo = 0, .hi = 21 },
    .{ .name = "RAM_SAVE_PVAL_H", .base = 0x09A0, .lo = 0, .hi = 21 },
    .{ .name = "RAM_SAVE_PVAL_L", .base = 0x09B5, .lo = 0, .hi = 20 }, // $09C9 is RAM_INC_SC_HI[0]
    .{ .name = "RAM_INC_SC_HI", .base = 0x09C9, .lo = 0, .hi = 21 },
    .{ .name = "RAM_INC_SC_LO", .base = 0x09DE, .lo = 0, .hi = 22 }, // to $09F3
    .{ .name = "RAM_BEST_SC_HI", .base = 0x09F5, .lo = -1, .hi = 21 }, // $09F4-$0A09
    .{ .name = "RAM_BEST_SC_LO", .base = 0x0A0B, .lo = -1, .hi = 21 }, // $0A0A-$0A1F
    .{ .name = "RAM_KILLER1_FR", .base = 0x0A20, .lo = 0, .hi = 21 },
    .{ .name = "RAM_KILLER1_TO", .base = 0x0A35, .lo = 0, .hi = 21 },
    .{ .name = "RAM_KILLER2_FR", .base = 0x0A4A, .lo = 0, .hi = 21 },
    .{ .name = "RAM_KILLER2_TO", .base = 0x0A5F, .lo = 0, .hi = 21 },
    .{ .name = "RAM_REM_DEPTH", .base = 0x0A74, .lo = 0, .hi = 21 },
    .{ .name = "RAM_GEN_DIRIDX", .base = 0x0A89, .lo = 0, .hi = 21 },
    // $0A9E-$0AB2: its entries 5 to 20 are also the base material of slots 0 to $F ($0AA3 + slot)
    .{ .name = "RAM_GEN_DIRCNT", .base = 0x0A9E, .lo = 0, .hi = 21 },
};

const ply_data = @import("../ply.zig");
pub const A = ply_data.A;

comptime {
    std.debug.assert(@typeInfo(A).@"enum".field_names.len == arrays.len);
}

/// Entries per array (decision 15: 34, for the extended depth mode), with `off` entries below
/// index 0 (RAM_BEST_SC's index -1, and the reads two and three plies back from ply 1).
pub const cap = ply_data.entries;
pub const off = 4;
pub const len = cap + off;

/// For each image address: 0, or 1 + the array holding it in the low byte's high bits.
/// Encoded as (array + 1) << 8 | (index + off).
const map: [0x1000]u16 = blk: {
    @setEvalBranchQuota(100000);
    var m: [0x1000]u16 = @splat(0);
    for (arrays, 0..) |ar, k| {
        var i: i16 = ar.lo;
        while (i < ar.hi) : (i += 1) {
            const addr: u16 = @intCast(@as(i32, ar.base) + i);
            if (m[addr] != 0) @compileError("per-ply arrays overlap");
            m[addr] = @as(u16, k + 1) << 8 | @as(u16, @intCast(i + off));
        }
    }
    break :blk m;
};

/// The per-ply arrays (decision 15).
pub const Ply = struct {
    v: [arrays.len][len]u8 = @splat(@splat(0)),

    /// Copies every array's bytes from the image (the hand-over at entry).
    pub fn load(p: *Ply, ram: *const [0x1000]u8) void {
        if (!split_ply) return;
        for (arrays, 0..) |ar, k| {
            var i: i16 = ar.lo;
            while (i < ar.hi) : (i += 1) p.v[k][@intCast(i + off)] = ram[@intCast(@as(i32, ar.base) + i)];
        }
    }

    /// Writes every array's bytes back to the image (the hand-over at exit).
    pub fn store(p: *const Ply, ram: *[0x1000]u8) void {
        if (!split_ply) return;
        for (arrays, 0..) |ar, k| {
            var i: i16 = ar.lo;
            while (i < ar.hi) : (i += 1) ram[@intCast(@as(i32, ar.base) + i)] = p.v[k][@intCast(i + off)];
        }
    }
};

/// Hand-written blocks executed (decision 18), by file and line; only in builds with coverage.
pub const coverage = @import("builtin").is_test;
pub const cov_files = [_][]const u8{ "search.zig", "movegen.zig", "eval.zig", "core.zig" };
pub var cov_hits: [cov_files.len][8192]bool = @splat(@splat(false));

fn covFile(comptime file: []const u8) usize {
    @setEvalBranchQuota(10000);
    inline for (cov_files, 0..) |f, i| {
        if (comptime std.mem.endsWith(u8, file, f)) return i;
    }
    @compileError("coverage: unknown file " ++ file);
}

/// Marks a hand-written block as executed. Every block (each arm of a branch the ROM takes or
/// falls through) starts with `cv(@src())`; src/fast/fast_test.zig lists those never executed.
pub inline fn cv(comptime src: std.builtin.SourceLocation) void {
    if (coverage) cov_hits[comptime covFile(src.file)][src.line] = true;
}

/// A lazy entry in the root target tables. Identity includes all four target
/// bytes, so a new root, takeback or ponder miss needs no cache invalidation.
pub const Target = struct {
    key: u32 = 0,
    valid: bool = false,
    hits: u8 = 0,
    distance: u8 = 0,
};

/// The fast engine's state: R's state (the image, registers, counters and observers) and F's own.
pub const F = Frame(false);
pub const Extended = Frame(true);

// Specialise the two layouts once at tree entry. Standard searches never
// pay an extra test at each access to a per-ply field.
fn Frame(comptime wide: bool) type {
    return struct {
        const Self = @This();
        pub const extended = wide;
        s: *State,
        targets: [3][2][128]Target = @splat(@splat(@splat(.{}))),
        /// The register file at routine boundaries: every routine leaves A X Y C Z N V as the original
        /// leaves them at its RTS, wherever a caller in the tree reads them.
        /// In the measured x86-64 build a 32-bit load of the 16-bit tree_top
        /// overlapped writes to A and X. Align the working copy separately.
        r: Regs align(if (@import("ref_config").align_regs) 16 else @alignOf(Regs)) = .{},
        p: Ply = .{},
        /// $0100 + the stack pointer at the tree's entry (`inTreeStack`).
        tree_top: u16 = 0x01BE,
        /// Observer calls made in the current search (for the replay by R: `treeEntry`).
        obs_calls: u64 = 0,
        /// Searches F handed to R, and why (`Unsupported`).
        deep_aborts: u64 = 0,
        fallbacks: u64 = 0,
        fallback_slot0: u64 = 0,
        fallback_stack: u64 = 0,
        /// Tests only: hand the search to R at this legal make (after its observation), to exercise
        /// the replay in `treeEntry`.
        force_fallback_at: u64 = std.math.maxInt(u64),
        /// Lockstep (src/fast/lockstep_test.zig): before every observation all the per-ply arrays are
        /// written back, so the observer sees the whole image as R's would be at the same point.
        lockstep: bool = false,

        // ---- the image, through the per-ply map ----

        /// Any byte of the image (or the ROM above $2000), with the per-ply arrays where they are.
        pub inline fn rd(f: *Self, addr: u16) u8 {
            if (addr >= 0x1000) return f.s.read(addr);
            if (!split_ply) return f.s.ram[addr];
            const m = map[addr];
            if (m != 0) return f.p.v[(m >> 8) - 1][m & 0xFF];
            return f.s.ram[addr];
        }

        pub inline fn wr(f: *Self, addr: u16, val: u8) void {
            if (addr >= 0x1000) return f.s.write(addr, val);
            if (!split_ply) {
                f.s.ram[addr] = val;
                return;
            }
            const m = map[addr];
            if (m != 0) {
                f.p.v[(m >> 8) - 1][m & 0xFF] = val;
            } else f.s.ram[addr] = val;
        }

        /// Zero page, with the 6502's wrap of `zp + index` inside page 0.
        pub inline fn zp(f: *Self, base: u8, x: u8) u8 {
            return f.rd(base +% x);
        }

        pub inline fn zpw(f: *Self, base: u8, x: u8, val: u8) void {
            f.wr(base +% x, val);
        }

        /// `base,X` absolute indexed (no wrap: the 6502 carries into the high byte).
        pub inline fn ab(f: *Self, base: u16, x: u8) u8 {
            return f.rd(base + x);
        }

        pub inline fn abw(f: *Self, base: u16, x: u8, val: u8) void {
            f.wr(base + x, val);
        }

        /// A per-ply array entry by index (index = the ply, or ply + k for the original's `base+k,X`).
        pub inline fn get(f: *Self, comptime a: A, i: i16) u8 {
            if (wide and i > ply_data.standard) return f.s.tail.get(a, i);
            const ar = arrays[@backingInt(a)];
            if (split_ply and i >= ar.lo and i < ar.hi) return f.p.v[@backingInt(a)][@intCast(i + off)];
            return f.rd(@intCast(@as(i32, ar.base) + i));
        }

        pub inline fn set(f: *Self, comptime a: A, i: i16, val: u8) void {
            if (wide and i > ply_data.standard) return f.s.tail.set(a, i, val);
            const ar = arrays[@backingInt(a)];
            if (split_ply and i >= ar.lo and i < ar.hi) {
                f.p.v[@backingInt(a)][@intCast(i + off)] = val;
            } else f.wr(@intCast(@as(i32, ar.base) + i), val);
        }

        /// Whether `addr` lies in the part of the stack page that the original's tree writes and F
        /// does not model. `tree_top` = $0100 + the stack pointer at the tree's entry (Search's return
        /// address just above it, pushed by R's lifted JSR in both engines: SP $BC from PreScanRoot,
        /// $BE from EngineMain). The tree pushes at most 22 bytes below it (an upper bound from the
        /// listing: JSR 2, PHA/PHP 1, tail jumps and both dispatch tables followed;
        /// %TEMP%\sconst_step7f\movegen\stackdepth.py); 32 bytes are kept as the region. Its top two
        /// bytes, `tree_top` and `tree_top - 1`, hold the return address of Search's JSR that is
        /// running, which F's Search writes as the original's JSR does (search.zig `call`), so a read
        /// there is exact. Below the region the image holds what R's root code and the game left
        /// there, the same in F and R; above it are the root's own return addresses and the user
        /// interface's stack (decision 23).
        pub inline fn inTreeStack(f: *const Self, addr: u16) bool {
            // The unmodelled interval is [top - 31, top - 2]. Subtracting
            // backwards makes addresses above it wrap outside 0..29.
            if (@import("ref_config").stack_range) return f.tree_top -% addr -% 2 < 30;
            return addr + 2 <= f.tree_top and addr + 32 > f.tree_top;
        }

        /// An absolute indexed read `base,X` that may reach the stack page (no wrap): a read of the
        /// tree's own stack region is handed to R.
        pub inline fn absRd(f: *Self, base: u16, idx: u8) Err!u8 {
            const addr = base + idx;
            if (f.inTreeStack(addr)) return f.stackRead();
            return f.rd(addr);
        }

        pub inline fn absWr(f: *Self, base: u16, idx: u8, val: u8) Err!void {
            const addr = base + idx;
            if (f.inTreeStack(addr)) {
                _ = try f.stackRead();
                return;
            }
            f.wr(addr, val);
        }

        /// BOARD_SLOT ($0108 + X) for a square that may be off the board: the next row's board bytes,
        /// the stack page (`inTreeStack`), or for X >= $F8 RAM_PV_LEN[0..7] at $0200-$0207.
        pub inline fn boardSlot(f: *Self, x: u8) Err!u8 {
            return f.absRd(0x0108, x);
        }

        pub fn stackRead(f: *Self) Err!u8 {
            f.fallback_stack += 1;
            return error.Unsupported;
        }

        /// An observation, as R makes it at the same point (src/ref/state.zig `observe`). The shell's
        /// observer reads ply 1's move from the image ($55/$6A, `info currmove`) and R's make log the
        /// current ply's ($54/$69 + ZP_PLY), so those bytes are written back first (the image's
        /// copies of the per-ply arrays are otherwise not kept up to date while F searches).
        pub inline fn observe(f: *Self, comptime what: ref.Observation, r: Regs) void {
            if (split_ply) {
                f.s.ram[0x55] = f.get(.from, 1);
                f.s.ram[0x6A] = f.get(.to, 1);
                const ply = f.s.ram[0x22];
                if (!wide or ply <= ply_data.standard) {
                    f.s.ram[@as(u8, 0x54) +% ply] = f.zp(0x54, ply);
                    f.s.ram[@as(u8, 0x69) +% ply] = f.zp(0x69, ply);
                }
            }
            f.obs_calls += 1;
            if (f.lockstep) f.p.store(&f.s.ram);
            f.s.observe(what, r);
        }

        /// The legal make at $875A: the observation, R's make counter and log, and the stop request
        /// and make limit, as `State.onMake`.
        pub inline fn onMake(f: *Self, r: Regs) Err!void {
            f.observe(.make, r);
            const s = f.s;
            if (s.makes == f.force_fallback_at) {
                cv(@src());
                f.force_fallback_at = std.math.maxInt(u64);
                return error.Unsupported;
            }
            if (s.makes >= s.make_limit or (s.stop_request != null and s.stop_request.?.load(.monotonic))) {
                return error.Abandoned;
            }
        }

        /// The interventions that fall in F's code count as R counts them (`State.ivCount`).
        pub inline fn ivCount(f: *Self, comptime index: u4, changed: bool) void {
            f.s.ivCount(index, changed);
        }
    };
}

// ---- small routines shared by the tree ----

/// Port of FlipSideToMove ($85DA-$85E0): ZP_SIDE ^= $30; A = the new side, Z N from it.
pub inline fn flipSide(f: anytype) void {
    const a = f.s.ram[0x27] ^ 0x30;
    f.s.ram[0x27] = a;
    f.r.a = a;
    f.r.zn(a);
}

/// Port of SetSearchStop ($829D-$82A3), as the tree calls it (JSR from $8990, or reached from
/// sub_8291 called at $9088): never with the return address $8133, so with the baseline's STOPNOW
/// (decision 21) the stop acts at once: $38 bit 0 is set and the run ends at $8134, registers as
/// they were at $829D and the stack pointer where the original's is. Without it: A = $38 | 1,
/// stored, Z N from it, and return.
pub fn setSearchStop(f: anytype) Err!void {
    cv(@src());
    if (f.s.opts.stopnow) {
        cv(@src());
        f.s.ram[0x38] |= 0x01;
        f.ivCount(7, true);
        // the run ends two JSRs below Search, where the original's stack pointer is: Search's
        // JSR NextMove ($86F8) or SavePVLine ($8831), then the JSR at $8990 or $9088
        f.s.sp = @truncate(f.tree_top - 0x0100 - 4);
        return error.EndRun;
    }
    const a = f.s.ram[0x38] | 0x01;
    f.s.ram[0x38] = a;
    f.r.a = a;
    f.r.zn(a);
}

/// Port of sub_8291 ($8291-$829C, falling into SetSearchStop): unless the level is 7 or the
/// iteration is 1, stop. With the baseline's STOP8291 (decision 20) it returns at once ($82A3),
/// registers unchanged, and counts as the oracle does (changed: the original would have stopped).
pub fn sub8291(f: anytype) Err!void {
    cv(@src());
    const ram = &f.s.ram;
    if (f.s.opts.stop8291) {
        cv(@src());
        f.ivCount(5, ram[0xBD] != 7 and ram[0x21] != 1);
        return;
    }
    // $8291 LDA $BD / CMP #7 / BEQ $82A3; $8297 LDA $21 / CMP #1 / BEQ $82A3
    f.r.a = ram[0xBD];
    f.r.cmp(f.r.a, 0x07);
    if (f.r.z) {
        cv(@src());
        return;
    }
    f.r.a = ram[0x21];
    f.r.cmp(f.r.a, 0x01);
    if (f.r.z) {
        cv(@src());
        return;
    }
    return setSearchStop(f);
}

/// Port of GetRootMoveIdx ($9177-$9180): X = ZP_ROOT_COUNT - ZP_ROOT_REM - 1 (CLC; SBC), Y =
/// RAM_ROOT_ORDER[X]; flags from the LDY, C from the SBC.
pub fn getRootMoveIdx(f: anytype) void {
    cv(@src());
    const ram = &f.s.ram;
    f.r.a = ram[0x24];
    f.r.c = false;
    f.r.sbc(ram[0x25]);
    f.r.x = f.r.a;
    f.r.y = f.rd(0x0B6F + @as(u16, f.r.x));
    f.r.zn(f.r.y);
}

pub const pawn_call: std.lang.CallModifier = if (@import("ref_config").inline_pawns) .always_inline else .auto;

/// Port of StepAndCheckEnemyPawn ($A20D-$A217), falling into IsEnemyPawn: $0C += pawn step of
/// ZP_SIDE ($8632 + side), Y = the new square.
pub inline fn stepAndCheckEnemyPawn(f: anytype) Err!void {
    return @call(pawn_call, pawnStep, .{f});
}

/// StepAndCheckEnemyPawn ($A20D-$A217), including the ADC flags.
fn pawnStep(f: anytype) Err!void {
    cv(@src());
    f.r.a = f.s.ram[0x0C];
    f.r.y = f.s.ram[0x27];
    f.r.c = false;
    f.r.adc(rom.read(0x8632 + @as(u16, f.r.y)));
    f.s.ram[0x0C] = f.r.a;
    f.r.y = f.r.a;
    return isEnemyPawn(f);
}

/// Port of IsEnemyPawn ($A218-$A22F): C = 1 iff square Y holds a pawn of the side not in ZP_SIDE.
/// A = 0 unless the square is off the board (A = Y & $88, nonzero); X = the slot read, when the
/// square is on the board. Z N from A.
pub inline fn isEnemyPawn(f: anytype) Err!void {
    return @call(pawn_call, enemyPawn, .{f});
}

/// IsEnemyPawn ($A218-$A22F). The $88 test keeps $0108,Y below $0180.
fn enemyPawn(f: anytype) Err!void {
    cv(@src());
    const y = f.r.y;
    f.r.c = false;
    f.r.a = y & 0x88;
    f.r.zn(f.r.a);
    if (!f.r.z) {
        cv(@src());
        return;
    }
    f.r.x = if (@import("ref_config").inline_pawns) f.ab(0x0108, y) else try f.boardSlot(y);
    f.r.zn(f.r.x);
    if (f.r.z) {
        cv(@src());
        return; // $A221 BEQ $A22F: A = 0, Z set
    }
    const t = f.zp(0xD0, f.r.x);
    if (t == 0 and f.r.x & f.s.ram[0x27] == 0) {
        cv(@src());
        f.r.c = true;
    }
    f.r.a = 0;
    f.r.zn(0);
}

/// Port of sub_C7E2 ($C7E2-$C7E8): A = ZP_SLOT_SQ[Y], compared with the king's home square
/// $85E5 + Y (C Z N from the CMP).
pub fn subC7E2(f: anytype) void {
    cv(@src());
    f.r.a = f.zp(0xB0, f.r.y);
    f.r.cmp(f.r.a, rom.read(0x85E5 + @as(u16, f.r.y)));
}

// ---- the hand-over ----

/// An observer that drops the first `skip` calls (the replay by R of a search F began).
const Replay = struct {
    inner: ?ref.state.Observer,
    inner_ctx: ?*anyopaque,
    skip: u64,
};

fn replayObserver(s: *State, what: ref.Observation, r: Regs) void {
    const rp: *Replay = @ptrCast(@alignCast(s.observer_ctx.?));
    if (rp.skip > 0) {
        cv(@src());
        rp.skip -= 1;
        // The caller has seen this observation, but its clock and its stop must still act: R's
        // replay of a long iteration takes several times as long as F took over it.
        if (what == .make) {
            if (s.replay_poll) |poll| {
                s.observer_ctx = rp.inner_ctx;
                defer s.observer_ctx = @ptrCast(rp);
                poll(s);
            }
        }
        return;
    }
    if (rp.inner) |o| {
        cv(@src());
        s.observer_ctx = rp.inner_ctx;
        defer s.observer_ctx = @ptrCast(rp);
        o(s, what, r);
    }
}

/// `State.tree`: Search ($8657) by F, entered as by the JSR (the return address is on the stack).
/// `State.tree_ctx` must point at an `F`.
/// Searches run by F, in every F of the process (a test reads it to know that F ran). A machine
/// word, because the 32-bit targets have no 64-bit atomic operations; only differences are read.
pub var entries: std.atomic.Value(usize) = .init(0);

pub fn treeEntry(s: *State) ref.Exit!void {
    const f: *F = @ptrCast(@alignCast(s.tree_ctx.?));
    _ = entries.fetchAdd(1, .monotonic);
    if (s.extended_depth and s.ram[0x21] > 18 and s.iterationLimit() == 31) {
        // An extended iteration has no possible relay to the original tree.
        // Keep the last completed iteration if a malformed move would require one.
        const saved = s.*;
        var deep: Extended = .{ .s = s, .r = s.r, .tree_top = 0x0100 + @as(u16, s.sp), .force_fallback_at = f.force_fallback_at };
        deep.p.load(&s.ram);
        @import("search.zig").search(&deep) catch |err| switch (err) {
            error.Unsupported => {
                f.force_fallback_at = deep.force_fallback_at;
                f.deep_aborts += 1;
                const makes = s.makes;
                s.* = saved;
                s.makes = makes;
                return error.Abandoned;
            },
            else => |e| {
                deep.p.store(&s.ram);
                s.r = deep.r;
                return @as(ref.Exit, @errorCast(e));
            },
        };
        deep.p.store(&s.ram);
        s.r = deep.r;
        return;
    }
    f.s = s;
    f.r = s.r;
    f.obs_calls = 0;
    f.tree_top = 0x0100 + @as(u16, s.sp);
    const saved = s.*;
    f.p.load(&s.ram);
    @import("search.zig").search(f) catch |e| switch (e) {
        error.Unsupported => {
            cv(@src());
            // Redo the search by R from the state F started from; the observer sees only what F
            // did not already show it (F and R agree up to this point: src/fast/fast_test.zig).
            f.fallbacks += 1;
            const skip = f.obs_calls;
            s.* = saved;
            var rp: Replay = .{ .inner = s.observer, .inner_ctx = s.observer_ctx, .skip = skip };
            s.observer = replayObserver;
            s.observer_ctx = @ptrCast(&rp);
            defer {
                s.observer = rp.inner;
                s.observer_ctx = rp.inner_ctx;
            }
            return ref.g.sub8657(s);
        },
        else => |x| {
            cv(@src());
            f.p.store(&s.ram);
            s.r = f.r;
            return @as(ref.Exit, @errorCast(x));
        },
    };
    f.p.store(&s.ram);
    s.r = f.r;
}

/// Points `s` at F: its JSRs to Search run `treeEntry` with `f`.
pub fn attach(s: *State, f: *F) void {
    f.s = s;
    s.tree = treeEntry;
    s.tree_ctx = @ptrCast(f);
}

pub fn detach(s: *State) void {
    s.tree = null;
    s.tree_ctx = null;
}
