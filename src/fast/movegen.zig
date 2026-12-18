//! HAND-WRITTEN. The fast engine F's move generation, make/unmake and attack tests, ported from
//! the ROM ($896D-$8C95 NextMove and its phases, $8C96-$8D42 castling and killers, $8D4B-$8EC0
//! make/unmake, $8EC1-$8FBD attacks and checks; docs/arch/20-position-make-unmake.md and
//! 21-movegen-attacks.md).
//!
//! Hot routines keep working registers local. Publish the result to F.r on every exit,
//! including stops. When calling a routine that reads F.r, pass the register state
//! through callWithRegs. Scratch bytes and aliased fields stay in the shared image.

const std = @import("std");
const core = @import("core.zig");
const rom = @import("../rom.zig");

const Err = core.Err;
const Regs = core.Regs;
/// core.cv for this file (row 1 of core.cov_files), without core's comptime file lookup, which
/// exceeds the default evaluation branch quota in a function as long as nextMove.
inline fn cv(comptime src: std.builtin.SourceLocation) void {
    comptime std.debug.assert(std.mem.endsWith(u8, core.cov_files[1], "movegen.zig"));
    if (core.coverage) core.cov_hits[1][src.line] = true;
}

// ---- memory helpers for indexes that may be wild (core.zig `inTreeStack`) ----

/// An absolute indexed read `base,Y` (no wrap). A read of the tree's stack region is handed to R.
inline fn absRd(f: anytype, base: u16, idx: u8) Err!u8 {
    return f.absRd(base, idx);
}

inline fn absWr(f: anytype, base: u16, idx: u8, val: u8) Err!void {
    return f.absWr(base, idx, val);
}

/// BOARD_SLOT,Y ($0108 + Y), through the per-ply map (Y >= $F8 reaches RAM_PV_LEN[0..7]).
inline fn bslot(f: anytype, y: u8) Err!u8 {
    // $0108 + $77 = $017F. Include gaps in the mailbox, which can
    // contain board bytes. Higher indices can reach the stack and PV.
    if (@import("ref_config").board_slots and y <= 0x77) return f.ab(0x0108, y);
    return f.boardSlot(y);
}

/// MakeMove and UnmakeMove ($8D4B-$8D77, $8E0E-$8E2C) mask both
/// squares with $77. This bound does not apply to the slot read here.
inline fn maskedSlot(f: anytype, square: u8) Err!u8 {
    std.debug.assert(square & 0x88 == 0);
    if (@import("ref_config").masked_board) return f.ab(0x0108, square);
    return bslot(f, square);
}

/// BOARD_SLOT stores at $8D57, $8D74, $8E15 and $8E26 only.
inline fn setMaskedSlot(f: anytype, square: u8, slot: u8) Err!void {
    std.debug.assert(square & 0x88 == 0);
    if (@import("ref_config").masked_board) return f.abw(0x0108, square, slot);
    return absWr(f, 0x0108, square, slot);
}

test "F movegen: board slot reads include holes, stack handovers and PV length bytes" {
    // BOARD_SLOT,Y is absolute. The last eight byte indices reach
    // $0200-$0207, including when the per-ply map is split.
    const ref = @import("../ref/ref.zig");
    var m: [0x1000]u8 = @splat(0);
    for (0..256) |i| m[0x108 + i] = @as(u8, @intCast(i)) ^ 0x5A;
    var s = core.State.init(&m, ref.Options.golden_baseline);
    var f: core.F = .{ .s = &s };
    f.p.load(&s.ram);
    for ([_]u16{ 0x1BC, 0x1BE }) |top| {
        f.tree_top = top;
        for (0..256) |i| {
            const square: u8 = @intCast(i);
            const addr = 0x108 + i;
            if (addr + 2 <= top and addr + 32 > top) {
                try std.testing.expectError(error.Unsupported, bslot(&f, square));
            } else {
                try std.testing.expectEqual(m[addr], try bslot(&f, square));
            }
        }
    }
    try std.testing.expectEqual(@as(u64, 60), f.fallback_stack);
}

/// A slot that a make or unmake would write through. Slot 0 (a stale castling or en passant flag
/// whose second man is missing) is handed to R (core.Err.Unsupported).
inline fn throughSlot(f: anytype, slot: u8) Err!void {
    if (slot == 0) {
        f.fallback_slot0 += 1;
        return error.Unsupported;
    }
}

inline fn lda(r: *Regs, v: u8) void {
    r.a = v;
    r.zn(v);
}

inline fn ldx(r: *Regs, v: u8) void {
    r.x = v;
    r.zn(v);
}

inline fn ldy(r: *Regs, v: u8) void {
    r.y = v;
    r.zn(v);
}

const local_regs = @import("ref_config").local_regs;
const check_call: std.lang.CallModifier = if (@import("ref_config").inline_checks) .always_inline else .auto;

/// Pass the registers through a nested ROM call, including an early EndRun.
inline fn callWithRegs(f: anytype, r: *Regs, comptime routine: anytype) @TypeOf(routine(f)) {
    if (!local_regs) return routine(f);
    f.r = r.*;
    defer r.* = f.r;
    return routine(f);
}

/// INC zp,X
inline fn incZ(f: anytype, r: *Regs, comptime field: core.A) void {
    const v = f.get(field, r.x) +% 1;
    f.set(field, r.x, v);
    r.zn(v);
}

/// DEC zp,X
inline fn decZ(f: anytype, r: *Regs, comptime field: core.A) void {
    const v = f.get(field, r.x) -% 1;
    f.set(field, r.x, v);
    r.zn(v);
}

/// INC abs,X / DEC abs,X (the per-ply arrays above page 0, X = ply)
inline fn incA(f: anytype, r: *Regs, comptime field: core.A) void {
    const v = f.get(field, r.x) +% 1;
    f.set(field, r.x, v);
    r.zn(v);
}

inline fn decA(f: anytype, r: *Regs, comptime field: core.A) void {
    const v = f.get(field, r.x) -% 1;
    f.set(field, r.x, v);
    r.zn(v);
}

inline fn ram(f: anytype) *[0x1000]u8 {
    return &f.s.ram;
}

// ---- NextMove ----

// The 19 jump-table entries share their capture continuations. A stage
// transition within a call does not re-read the table. Only the saved ROM
// phase determines where the next call resumes.
const Stage = enum {
    dispatch,
    start,
    pv,
    captures,
    next_victim,
    first_pawn,
    second_pawn,
    pawn_capture,
    pieces,
    resume_pieces,
    victim_done,
    en_passant,
    other_pawn,
    promotions,
    next_promotion,
    killer1,
    killer2,
    king_side,
    queen_side,
    quiet,
    next_piece,
    piece_done,
    resume_quiet,
    next_direction,
    step,
    done,
    recapture,
    promote,
    underpromotion,
};

/// The phase table at $8947 (TBL_NEXTMOVE_JMP). The two final sets of
/// capture phases differ only in what happens when a victim is exhausted.
const phase_target = [19]Stage{
    .start,      .captures,    .second_pawn,    .pieces,        .resume_pieces,
    .other_pawn, .promotions,  .next_promotion, .killer1,       .killer2,
    .king_side,  .queen_side,  .quiet,          .resume_quiet,  .underpromotion,
    .recapture,  .second_pawn, .pieces,         .resume_pieces,
};

const CaptureResult = enum { pawn, piece, exhausted };

const builtin = @import("builtin");
const vector_attackers = @import("ref_config").vector_attackers and
    builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and
    std.Target.x86.featureSetHasAll(builtin.cpu.features, .{ .ssse3, .avx512f, .avx512bw, .avx512vbmi });

/// NextMove / sub_8A5D ($8A6A-$8A81). Each lane is one piece slot in the
/// original list. The two ROM lookups are independent of blockers.
const Attackers = struct {
    const Slots = @Vector(16, u8);
    const Half = @Vector(64, u8);
    squares: Half,
    masks: Slots,
    live: u16,

    const piece_masks: Slots = blk: {
        var masks: [16]u8 = undefined;
        for (0..16) |i| masks[i] = rom.read(0xEC78 + i);
        break :blk masks;
    };

    // VPERMI2B selects one of 128 bytes by the low seven bits of FROM.
    // Include the holes in the mailbox, since stale moves can reach them.
    const rows: [128][2]Half = blk: {
        @setEvalBranchQuota(1_000_000);
        var table: [128][2]Half = undefined;
        for (0..128) |to| {
            for (0..128) |from| {
                const delta = @as(u8, from) -% @as(u8, to); // ROM byte index
                table[to][from / 64][from % 64] = rom.read(0xEB00 + @as(u16, delta));
            }
        }
        break :blk table;
    };

    /// $8A5D-$8A79. The two lists stay fixed throughout one fresh scan.
    inline fn init(m: *const [0x1000]u8, side: u8, highest: u8) ?Attackers {
        const squares: Slots = m[0xB0 + @as(usize, side) ..][0..16].*;
        const kinds: Slots = m[0xD0 + @as(usize, side) ..][0..16].*;
        const present: u16 = @bitCast(squares < @as(Slots, @splat(128)));
        const live = present & (@as(u16, 0xFFFF) >> @as(u4, @truncate(~highest)));
        // PSHUFB uses a four-bit index. A larger live type must read the
        // actual byte beyond the mask table via the original path (DEV-010).
        const large: u16 = @bitCast(kinds >= @as(Slots, @splat(16)));
        if (live & large != 0) return null;
        const masks = asm ("vpshufb %[kinds], %[table], %[out]"
            : [out] "=x" (-> Slots),
            : [kinds] "x" (kinds),
              [table] "x" (piece_masks),
        );
        const widen = comptime std.simd.join(std.simd.iota(i32, 16), @as(@Vector(48, i32), @splat(-1)));
        return .{ .squares = @shuffle(u8, squares, @as(Slots, @splat(0)), widen), .masks = masks, .live = live };
    }

    /// $8A74-$8A81. Keep the slot order for the subsequent ray tests.
    inline fn candidates(self: Attackers, to: u8) u16 {
        const row = &rows[to];
        const attacks = asm ("vpermi2b %[high], %[low], %[indices]"
            : [indices] "=v" (-> Half),
            : [high] "v" (row[1]),
              [low] "v" (row[0]),
              [squares] "0" (self.squares),
        );
        const flags: Slots = @shuffle(u8, attacks, undefined, std.simd.iota(i32, 16));
        const possible: u16 = @bitCast((flags & self.masks) != @as(Slots, @splat(0)));
        return self.live & possible;
    }

    /// $8A68 and $8F12 both visit the highest remaining slot first.
    inline fn takeHighest(hits: *u16, side: u8) u8 {
        const index: u4 = @intCast(15 - @clz(hits.*));
        hits.* ^= @as(u16, 1) << index;
        return side + index;
    }
};

test "F movegen: vector slot filter equals the ROM for every type, source and target" {
    if (!vector_attackers) return;
    var m: [0x1000]u8 = @splat(0);
    // Put each of the 16 table indices in a different lane. Rotate the
    // source squares so reversed lanes and either half of the row are tested.
    for (0..16) |i| m[0xE0 + i] = @intCast(i);
    for (0..128) |start| {
        for (0..16) |i| m[0xC0 + i] = @intCast((start + i) % 128);
        const attackers = Attackers.init(&m, 0x10, 0x1F).?;
        for (0..128) |target| {
            const to: u8 = @intCast(target);
            var expected: u16 = 0;
            for (0..16) |i| {
                const delta = m[0xC0 + i] -% to; // $8A74 wraps
                if (rom.read(0xEB00 + @as(u16, delta)) & rom.read(0xEC78 + @as(u16, @intCast(i))) != 0)
                    expected |= @as(u16, 1) << @intCast(i);
            }
            try std.testing.expectEqual(expected, attackers.candidates(to));
        }
    }
    m[0xEF] = 0x10;
    try std.testing.expect(Attackers.init(&m, 0x10, 0x1F) == null);
    try std.testing.expect(Attackers.init(&m, 0x10, 0x1E) != null);
    m[0xCF] = 0x80;
    try std.testing.expect(Attackers.init(&m, 0x10, 0x1F) != null);
}

/// Port of NextMove / sub_89F1 ($89FB-$8AAC), starting at a fresh victim.
/// Resume phases and the single-target recapture retain their own entry points.
/// Return null before changing state if the slot scan can cross a list boundary.
inline fn scanVictims(f: anytype, r: *Regs) Err!?CaptureResult {
    const m = ram(f);
    const ply = r.x;
    const side = m[0x27];
    const enemy = side ^ 0x30;
    const highest = f.ab(0x0243, side);
    const last = f.ab(0x0244, enemy);
    var victim = f.get(.capt, ply);
    // Only live lists with an ordinary king have a predictable last probe.
    // A stale PV can remove either king (DEV-021).
    if ((side != 0x10 and side != 0x20) or highest & 0xF0 != side or
        victim & 0xF0 != enemy or last & 0xF0 != enemy or victim > last) return null;
    const king = m[0xB0 + @as(usize, side)];
    if (king >= 0x80 or m[0xD0 + @as(usize, side)] != 1) return null;

    const attackers = if (vector_attackers) Attackers.init(m, side, highest) orelse return null;
    // $8A18/$8A37. For to < $80 the two wrapped indices together span
    // $0F..$90 for White and $EF..$FF or $00..$70 for Black. Adding
    // $0108 misses the unmodelled stack ($019D..$01BC) for both entry
    // paths. The slot value itself is unbounded, so keep absRd below.
    const bounded_probes = @import("ref_config").capture_probes;
    if (bounded_probes and f.tree_top -% 0x1BC > 2) return null;
    const offset = rom.read(0x8631 + @as(u16, side));
    var scanned: ?u8 = null;
    while (victim != last) {
        victim += 1;
        const to = m[0xB0 + @as(usize, victim)];
        if (to >= 0x80) continue;
        // $8A18 and $8A37 wrap in Y. Keep the ROM's off-board reads and
        // pawn order, including the phase to resume after a promotion.
        const first = to -% offset;
        inline for (0..2) |probe| {
            const from = first +% @as(u8, 2 * probe);
            const pawn = if (bounded_probes) f.ab(0x0108, from) else try bslot(f, from);
            if (pawn & side != 0 and try absRd(f, 0x00D0, pawn) == 0 and from & 0x88 == 0) {
                cv(@src());
                f.set(.capt, ply, victim);
                f.set(.to, ply, to);
                f.set(.from, ply, from);
                if (scanned != null) f.set(.mslot, ply, side);
                if (probe == 1) f.set(.phase, ply, 3);
                r.y = pawn;
                r.a = to;
                r.c = true;
                r.sbc(offset);
                return .pawn;
            }
        }
        // $8A5D. The bounded slots above keep both lists outside the
        // packed ply fields. Walk down through the king in original order.
        var hits = if (vector_attackers) attackers.candidates(to);
        var slot = highest;
        while (true) {
            if (vector_attackers) {
                if (hits == 0) break;
                slot = Attackers.takeHighest(&hits, side);
            }
            const from = m[0xB0 + @as(usize, slot)];
            if (vector_attackers or from < 0x80) {
                const delta = from -% to; // 8-bit ROM table index
                const attack = rom.read(0xEB00 + @as(u16, delta));
                const kind = m[0xD0 + @as(usize, slot)];
                if (vector_attackers or attack & rom.read(0xEC78 + @as(u16, kind)) != 0) {
                    cv(@src());
                    r.y = delta;
                    r.c = from >= to;
                    r.v = false; // both squares are nonnegative signed bytes
                    lda(r, attack & 6);
                    const step_piece = !r.z;
                    if (!step_piece) {
                        cv(@src());
                        // Even a blocked ray leaves both scratch bytes.
                        m[0x08] = to;
                        m[0x0B] = rom.read(0xEC00 + @as(u16, delta));
                        r.y = from;
                        // SlideRayClear ($8EE4-$8EF5) between two board
                        // squares. The ROM step stays on the ray, so V
                        // remains clear. At the target Y is one step short.
                        // A stale endpoint can index beyond the step table.
                        if (@import("ref_config").capture_ray and (from | to) & 0x88 == 0) {
                            const step = m[0x0B];
                            while (true) {
                                const next = r.y -% step;
                                r.c = next == to;
                                if (r.c) {
                                    cv(@src());
                                    r.a = to;
                                    break;
                                }
                                r.y = next;
                                r.a = f.ab(0x0108, next);
                                if (r.a != 0) {
                                    cv(@src());
                                    break;
                                }
                                cv(@src());
                            }
                            ldx(r, m[0x22]);
                        } else try callWithRegs(f, r, slideRayClear);
                    }
                    if (step_piece or r.c) {
                        cv(@src());
                        f.set(.capt, ply, victim);
                        f.set(.to, ply, to);
                        f.set(.from, ply, from);
                        f.set(.mslot, ply, slot);
                        f.set(.phase, ply, 4);
                        return .piece;
                    }
                }
            }
            if (!vector_attackers) {
                if (slot == side) break;
                slot -= 1;
            }
        }
        scanned = to;
        r.v = false;
    }
    // A failed scan ends with the king. Absent victims do not overwrite
    // that move, and an entirely empty list leaves the previous move intact.
    if (scanned) |to| {
        cv(@src());
        f.set(.mslot, ply, side);
        f.set(.from, ply, king);
        f.set(.to, ply, to);
    }
    f.set(.capt, ply, last);
    r.y = enemy;
    r.c = true; // CMP $0244,Y at $8A02, consumed by the en passant sum
    return .exhausted;
}

/// Port of NextMove ($896D-$8980) and its phase handlers ($8981-$8C29, $8C55-$8C95): the next
/// pseudo-legal move at ply X (X = ZP_PLY on entry, as Search calls it at $86F8). The move is left in
/// ZP_MOVE_FROM/TO[X]; ZP_GEN_PHASE[X] = $FF when there is none. Registers as at the RTS taken.
pub fn nextMove(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    const m = ram(f);
    sw: switch (Stage.dispatch) {
        .dispatch => {
            cv(@src());
            // $896D. The jump address doubles as scratch data.
            r.y = r.asl(f.get(.phase, r.x));
            m[0x08] = rom.read(0x8947 + @as(u16, r.y));
            lda(r, rom.read(0x8948 + @as(u16, r.y)));
            m[0x09] = r.a;
            if (r.y > 0x24) {
                cv(@src());
                return f.s.badDispatch(0x897B, @as(u16, m[0x08]) | (@as(u16, m[0x09]) << 8));
            }
            continue :sw phase_target[r.y >> 1];
        },
        .start => {
            cv(@src());
            // $8981-$89D8. Only a root iteration consumes the sorted list.
            r.cmp(r.x, 1);
            if (!r.z) {
                cv(@src());
                incZ(f, r, .phase);
                lda(r, m[0x23]);
                continue :sw if (r.z) .captures else .pv;
            }
            if (m[0x21] == 0) continue :sw .captures;
            lda(r, f.rd(0x09F6));
            r.cmp(r.a, 0xE0);
            if (r.c) {
                cv(@src());
                try callWithRegs(f, r, core.setSearchStop);
            }
            m[0x25] -%= 1;
            if (m[0x25] >= 0x80) {
                cv(@src());
                ldx(r, m[0x22]);
                continue :sw .done;
            }
            callWithRegs(f, r, core.getRootMoveIdx);
            f.wr(0x09DF, ~f.ab(0x0354, r.y));
            r.a = ~f.ab(0x0306, r.y);
            r.c = false;
            r.adc(m[0x0218]);
            f.wr(0x09CA, r.a);
            r.a = m[0x23];
            if (f.rd(0x40) & 2 != 0 or r.a == 0) {
                cv(@src());
                r.x = 0;
                while (true) {
                    f.abw(0x021A, r.x, f.ab(0x0838, r.y));
                    f.abw(0x0222, r.x, f.ab(0x08B0, r.y));
                    r.x +%= 1;
                    r.y = f.ab(0x0928, r.y);
                    if (r.y == 0) break;
                }
                m[0x23] = r.x;
                r.a = 0;
            }
            ldx(r, m[0x22]);
            continue :sw if (r.z) .done else .pv;
        },
        .pv => {
            cv(@src());
            // DEV011 (decision 27): a PV move from an empty square is not played.
            if (f.s.opts.dev011 and r.x >= 2 and ram(f)[0x0108 + @as(u16, f.rd(0x0219 + @as(u16, r.x)) & 0x77)] == 0) {
                cv(@src());
                ram(f)[0x23] = 0;
                f.ivCount(8, true);
                continue :sw .captures;
            }
            f.observe(.pv_play, r.*);
            lda(r, f.rd(0x0219 + @as(u16, r.x)));
            f.set(.from, r.x, r.a);
            lda(r, f.rd(0x0221 + @as(u16, r.x)));
            f.set(.to, r.x, r.a);
            const v = ram(f)[0x23] -% 1;
            ram(f)[0x23] = v;
            r.zn(v);
            lda(r, f.get(.flags, r.x) | 0x08);
            f.set(.flags, r.x, r.a);
            return;
        },
        .captures => {
            cv(@src());
            // $89F1. Victims ascend in the enemy's slot order.
            f.set(.capt, r.x, m[0x27] ^ 0x30);
            f.set(.phase, r.x, 2);
            continue :sw .next_victim;
        },
        .recapture => {
            cv(@src());
            // $8C21. Restricted captures start with the preceding mover.
            f.set(.capt, r.x, f.get(.mslot, @as(i16, r.x) - 1));
            incZ(f, r, .phase);
            continue :sw .first_pawn;
        },
        .next_victim => {
            cv(@src());
            if (@import("ref_config").local_victims and @import("ref_config").capture_scan) {
                if (try scanVictims(f, r)) |result| switch (result) {
                    .pawn => continue :sw .pawn_capture,
                    .piece => return,
                    .exhausted => continue :sw .en_passant,
                };
            }
            r.y = m[0x27] ^ 0x30;
            r.cmp(f.get(.capt, r.x), f.ab(0x0244, r.y));
            if (r.z) continue :sw .en_passant;
            incZ(f, r, .capt);
            continue :sw .first_pawn;
        },
        .first_pawn => {
            cv(@src());
            // $8A0C. The first probe records its square even when empty.
            const to = try absRd(f, 0x00B0, f.get(.capt, r.x));
            if (to >= 0x80) continue :sw .next_victim;
            f.set(.to, r.x, to);
            r.a = to;
            r.c = true;
            r.sbc(rom.read(0x8631 + @as(u16, m[0x27])));
            const from = r.a;
            f.set(.from, r.x, from);
            r.y = try bslot(f, from);
            if (r.y & m[0x27] != 0 and try absRd(f, 0x00D0, r.y) == 0 and from & 0x88 == 0)
                continue :sw .pawn_capture;
            continue :sw .second_pawn;
        },
        .second_pawn => {
            cv(@src());
            // $8A33. The second probe updates FROM only for an occupied square.
            incZ(f, r, .phase);
            const from = f.get(.from, r.x) +% 2;
            r.y = try bslot(f, from);
            if (r.y != 0) {
                f.set(.from, r.x, from);
                if (r.y & m[0x27] != 0 and try absRd(f, 0x00D0, r.y) == 0 and from & 0x88 == 0)
                    continue :sw .pawn_capture;
            }
            continue :sw .pieces;
        },
        .pawn_capture => {
            cv(@src());
            lda(r, f.get(.to, r.x) & 0x70);
            if (r.z) continue :sw .promote;
            r.cmp(r.a, 0x70);
            if (r.z) continue :sw .promote;
            return;
        },
        .pieces, .resume_pieces => |stage| {
            cv(@src());
            // $8A5D-$8AA9. Resume immediately below the attacker just tried.
            var slot = f.get(.mslot, r.x);
            if (stage == .pieces) {
                incZ(f, r, .phase);
                const highest = f.ab(0x0243, m[0x27]);
                // $8A66 falls through to DEC on a zero cursor.
                slot = if (highest == 0) 0xFF else highest;
            } else if (slot & 15 == 0) {
                continue :sw .victim_done;
            } else slot -= 1;
            const to = f.get(.to, r.x);
            while (true) {
                cv(@src());
                if (@import("ref_config").capture_scan)
                    slot = @import("../capture.zig").candidate(m, slot, to);
                f.set(.mslot, r.x, slot);
                const from = try absRd(f, 0x00B0, slot);
                if (from < 0x80) {
                    cv(@src());
                    f.set(.from, r.x, from);
                    r.a = from;
                    r.c = true;
                    r.sbc(to);
                    r.y = r.a;
                    const mask = rom.read(0xEC78 + @as(u16, f.zp(0xD0, slot)));
                    const attack = rom.read(0xEB00 + @as(u16, r.y));
                    r.x = m[0x22];
                    if (mask & attack != 0) {
                        cv(@src());
                        lda(r, attack & 6);
                        if (!r.z) return;
                        m[0x08] = to;
                        m[0x0B] = rom.read(0xEC00 + @as(u16, r.y));
                        r.y = from;
                        try callWithRegs(f, r, slideRayClear);
                        if (r.c) return;
                    }
                    if (slot & 15 == 0) break;
                } else if (f.s.opts.scanking and slot == 0x10) {
                    // DEV-021. A missing black king can still cross the slot boundary.
                    cv(@src());
                    f.ivCount(10, true);
                    break;
                }
                slot -%= 1;
            }
            continue :sw .victim_done;
        },
        .victim_done => {
            cv(@src());
            r.cmp(f.get(.phase, r.x), 0x10);
            if (r.c) continue :sw .done;
            f.set(.phase, r.x, 2);
            continue :sw .next_victim;
        },
        .en_passant => {
            cv(@src());
            // $8AAD. CMP at $8A02 leaves carry set for this sum.
            f.set(.phase, r.x, 4);
            lda(r, f.get(.from, @as(i16, r.x) - 1));
            if (!r.n) {
                r.adc(f.get(.to, @as(i16, r.x) - 1));
                if (r.a & 0x10 == 0) {
                    cv(@src());
                    ldy(r, f.get(.to, @as(i16, r.x) - 1));
                    try callWithRegs(f, r, core.isEnemyPawn);
                    ldx(r, m[0x22]);
                    if (r.c) {
                        cv(@src());
                        incZ(f, r, .phase);
                        r.y +%= 1;
                        try callWithRegs(f, r, tryEnPassant);
                        if (!r.z) return;
                        continue :sw .other_pawn;
                    }
                }
            }
            f.set(.phase, r.x, 6);
            continue :sw .promotions;
        },
        .other_pawn => {
            cv(@src());
            incZ(f, r, .phase);
            r.y = f.get(.to, @as(i16, r.x) - 1) -% 1;
            try callWithRegs(f, r, tryEnPassant);
            if (!r.z) return;
            f.set(.phase, r.x, 6);
            continue :sw .promotions;
        },
        .promotions => {
            cv(@src());
            // $8ADB-$8B16. Scan the seventh-rank list backwards.
            r.y = m[0x27];
            const count = f.ab(0x0246, r.y);
            if (count != 0) {
                incZ(f, r, .phase);
                f.set(.diridx, r.x, count);
                continue :sw .next_promotion;
            }
            f.set(.phase, r.x, 8);
            continue :sw .killer1;
        },
        .next_promotion => {
            cv(@src());
            while (true) {
                decA(f, r, .diridx);
                if (r.n) break;
                const index = f.get(.diridx, r.x) | m[0x27];
                const slot = f.ab(0x0247, index);
                r.y = slot;
                if (try absRd(f, 0x00D0, slot) != 0) continue;
                r.a = try absRd(f, 0x00B0, slot);
                if (r.a >= 0x80) continue;
                f.set(.from, r.x, r.a);
                r.c = false;
                r.adc(rom.read(0x8632 + @as(u16, m[0x27])));
                r.y = r.a;
                if (try bslot(f, r.y) != 0) continue;
                f.set(.to, r.x, r.y);
                continue :sw .promote;
            }
            f.set(.phase, r.x, 8);
            continue :sw .killer1;
        },
        .killer1, .killer2 => |stage| {
            cv(@src());
            // $8B17-$8B58. The first killer is also the quiescence boundary.
            if (stage == .killer1) {
                if (f.get(.flags, r.x) & 4 == 0) continue :sw .done;
                r.cmp(r.x, 1);
                if (r.z) {
                    f.set(.phase, r.x, 10);
                    continue :sw .king_side;
                }
            }
            incZ(f, r, .phase);
            const first = stage == .killer1;
            lda(r, if (first) f.get(.k1f, r.x) else f.get(.k2f, r.x));
            m[0x0E] = r.a;
            ldy(r, if (first) f.get(.k1t, r.x) else f.get(.k2t, r.x));
            try callWithRegs(f, r, verifyKillerMove);
            if (!r.c) {
                if (stage == .killer1) continue :sw .killer2;
                f.set(.phase, r.x, 10);
                continue :sw .king_side;
            }
            const flag: u8 = if (stage == .killer1) 0x10 else 0x20;
            f.set(.flags, r.x, f.get(.flags, r.x) | flag);
            f.set(.from, r.x, m[0x0E]);
            lda(r, m[0x0F]);
            f.set(.to, r.x, r.a);
            return;
        },
        .king_side, .queen_side => |stage| {
            cv(@src());
            // $8B59-$8B8E. Test the king side first.
            incZ(f, r, .phase);
            r.y = m[0x27];
            const short = stage == .king_side;
            const flag: u8 = if (short) 0x80 else 0x40;
            if (f.ab(0x0245, r.y) & flag != 0) {
                m[0x0E] = if (short) 1 else 0xFF;
                lda(r, if (short) 2 else 3);
                m[0x0F] = r.a;
                try callWithRegs(f, r, tryCastling);
                if (r.c) {
                    cv(@src());
                    if (!short) {
                        lda(r, r.a | 8);
                        f.set(.to, r.x, r.a);
                    }
                    return;
                }
            }
            continue :sw if (short) .queen_side else .quiet;
        },
        .quiet => {
            cv(@src());
            // $8B8F-$8BEA. Walk live slots down to the king, in ROM direction order.
            incZ(f, r, .phase);
            r.y = m[0x27];
            f.set(.mslot, r.x, f.ab(0x0244, r.y));
            continue :sw .next_piece;
        },
        .next_piece => {
            cv(@src());
            r.y = f.get(.mslot, r.x);
            const from = try absRd(f, 0x00B0, r.y);
            if (from >= 0x80) continue :sw .piece_done;
            f.set(.from, r.x, from);
            const side = m[0x27];
            r.y = (try absRd(f, 0x00D0, r.y)) | side;
            f.set(.dircnt, r.x, rom.read(0x8078 + @as(u16, r.y)));
            f.set(.diridx, r.x, rom.read(0x807E + @as(u16, r.y)));
            const kind = r.y & 0xCF;
            if (kind == 0) {
                cv(@src());
                r.y = side;
                const rank = from & 0xF0;
                r.cmp(rank, rom.read(0x85D9 + @as(u16, side)));
                if (r.z) continue :sw .piece_done;
                if (rank == rom.read(0x85E9 + @as(u16, side))) {
                    cv(@src());
                    r.a = from;
                    r.c = false;
                    r.adc(rom.read(0x8632 + @as(u16, side)));
                    r.y = r.a;
                    if (try bslot(f, r.y) != 0) continue :sw .piece_done;
                    incA(f, r, .dircnt);
                }
            }
            m[0x08] = if (kind >= 3) 0x80 else 0;
            f.set(.flags, r.x, (f.get(.flags, r.x) & 0x7F) | m[0x08]);
            f.set(.to, r.x, from);
            continue :sw .step;
        },
        .resume_quiet => {
            cv(@src());
            if (f.get(.flags, r.x) & 0x80 != 0) continue :sw .step;
            continue :sw .next_direction;
        },
        .step => {
            cv(@src());
            // $8BEF-$8C04. Resume a slider at its last destination.
            r.a = rom.read(0x80A5 + @as(u16, f.get(.diridx, r.x)));
            r.c = false;
            r.adc(f.get(.to, r.x));
            r.y = r.a;
            if (r.y & 0x88 != 0 or try bslot(f, r.y) != 0) continue :sw .next_direction;
            lda(r, 0);
            f.set(.to, r.x, r.y);
            return;
        },
        .next_direction => {
            cv(@src());
            incA(f, r, .diridx);
            decA(f, r, .dircnt);
            if (r.z) continue :sw .piece_done;
            f.set(.to, r.x, f.get(.from, r.x));
            continue :sw .step;
        },
        .piece_done => {
            cv(@src());
            if (f.get(.mslot, r.x) & 15 == 0) continue :sw .done;
            decZ(f, r, .mslot);
            continue :sw .next_piece;
        },
        .done => {
            cv(@src());
            lda(r, 0xFF);
            f.set(.phase, r.x, r.a);
            return;
        },
        .promote => {
            cv(@src());
            // $8C55-$8C95. Save the exact phase to resume after promotions.
            f.set(.dircnt, r.x, f.get(.phase, r.x));
            f.set(.phase, r.x, 14);
            lda(r, f.get(.from, r.x) | 0x88);
            f.set(.from, r.x, r.a);
            return;
        },
        .underpromotion => {
            cv(@src());
            if (f.get(.flags, r.x) & 4 != 0) {
                r.a = f.get(.to, r.x) & 0x88;
                r.c = false;
                r.adc(0x78);
                if (r.a & 0x88 != 0) {
                    cv(@src());
                    m[0x08] = r.a & 0x88;
                    lda(r, (f.get(.to, r.x) & 0x77) | m[0x08]);
                    f.set(.to, r.x, r.a);
                    return;
                }
            }
            f.set(.from, r.x, f.get(.from, r.x) & 0x77);
            f.set(.to, r.x, f.get(.to, r.x) & 0x77);
            f.set(.phase, r.x, f.get(.dircnt, r.x));
            continue :sw .dispatch;
        },
    }
}

/// Port of TryEnPassant ($8C2A-$8C54): Y = the square beside the enemy pawn that has just made a
/// double step. If a pawn of ZP_SIDE stands there, the move is the en passant capture: Z = 0. Else
/// Z = 1. X = ply.
pub fn tryEnPassant(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    lda(r, r.y & 0x88);
    if (!r.z) {
        cv(@src());
        lda(r, r.a & 0x00); // $8C52
        return;
    }
    lda(r, try bslot(f, r.y));
    if (r.z) {
        cv(@src());
        return;
    }
    ram(f)[0x08] = r.y;
    r.y = r.a;
    lda(r, r.a & ram(f)[0x27]);
    if (r.z) {
        cv(@src());
        return;
    }
    lda(r, try absRd(f, 0x00D0, r.y));
    r.cmp(r.a, 0x00);
    if (!r.z) {
        cv(@src());
        lda(r, r.a & 0x00);
        return;
    }
    lda(r, ram(f)[0x08] | 0x80);
    f.set(.from, r.x, r.a);
    lda(r, f.get(.from, @as(i16, r.x) - 1));
    r.c = false;
    r.adc(f.get(.to, @as(i16, r.x) - 1));
    r.a = r.lsr(r.a);
    f.set(.to, r.x, r.a);
    if (!r.z) {
        cv(@src());
        return;
    }
    cv(@src());
    lda(r, r.a & 0x00);
}

/// Port of TryCastling ($8C96-$8CE7): Y = ZP_SIDE, $0E = the king's step (+1 O-O, -1 O-O-O), $0F =
/// the squares to cross (2 or 3). C = 1 with the castling move in ZP_MOVE_FROM/TO[X] (A = the
/// to-square with bit 7), else C = 0. X = ply.
pub fn tryCastling(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    lda(r, f.get(.flags, r.x) & 0x01);
    if (!r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    lda(r, 0x02);
    ram(f)[0x0D] = r.a;
    core.subC7E2(f);
    if (!r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    while (true) {
        cv(@src());
        // $8CA5
        r.c = false;
        r.adc(ram(f)[0x0E]);
        r.y = r.a;
        lda(r, try bslot(f, r.y));
        if (!r.z) {
            cv(@src());
            r.c = false;
            return;
        }
        ram(f)[0x10] = r.y;
        lda(r, ram(f)[0x0D]);
        if (!r.z) {
            cv(@src());
            ram(f)[0x08] = r.y;
            try isSquareAttacked(f);
            if (r.c) {
                cv(@src());
                r.c = false;
                return;
            }
        }
        // $8CBB
        lda(r, ram(f)[0x10]);
        ram(f)[0x0D] -%= 1;
        const v = ram(f)[0x0F] -% 1;
        ram(f)[0x0F] = v;
        r.zn(v);
        if (r.z) break;
    }
    cv(@src());
    r.c = false;
    r.adc(ram(f)[0x0E]);
    r.y = r.a;
    lda(r, try bslot(f, r.y));
    if (r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    r.y = r.a;
    lda(r, try absRd(f, 0x00D0, r.y));
    r.cmp(r.a, 0x03);
    if (!r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    r.y = ram(f)[0x27];
    lda(r, rom.read(0x85E5 + @as(u16, r.y)) | 0x80);
    f.set(.from, r.x, r.a);
    lda(r, ram(f)[0x08] | 0x80);
    f.set(.to, r.x, r.a);
    r.c = true;
}

/// Port of VerifyKillerMove ($8CE8-$8D42): $0E = the killer's from-square, Y = its to-square. C = 1
/// if the killer is pseudo-legal here ($0F = its to-square). With the class C switch
/// `fix_killer_double_push` (DEV-001) a CLC is executed before the second step's ADC at $8D14.
pub fn verifyKillerMove(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    lda(r, try bslot(f, r.y));
    if (!r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    ram(f)[0x0F] = r.y;
    r.y = ram(f)[0x0E];
    lda(r, try bslot(f, r.y));
    r.y = r.a;
    lda(r, r.a & ram(f)[0x27]);
    if (r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    lda(r, try absRd(f, 0x00D0, r.y));
    if (!r.z) {
        // $8D35: a piece: does it attack the to-square?
        cv(@src());
        lda(r, ram(f)[0x0F]);
        ram(f)[0x08] = r.a;
        ram(f)[0x09] = r.y;
        return pieceAttacksSqLoad(f);
    }
    lda(r, (ram(f)[0x0E] ^ ram(f)[0x0F]) & 0x07);
    if (!r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    r.y = ram(f)[0x27];
    lda(r, ram(f)[0x0E]);
    r.c = false;
    r.adc(rom.read(0x8632 + @as(u16, r.y)));
    r.cmp(r.a, ram(f)[0x0F]);
    if (!r.z) {
        cv(@src());
        ram(f)[0x08] = r.a;
        if (f.s.opts.fix_killer_double_push) {
            cv(@src());
            r.c = false;
        }
        r.adc(rom.read(0x8632 + @as(u16, r.y)));
        r.cmp(r.a, ram(f)[0x0F]);
        if (!r.z) {
            cv(@src());
            r.c = false;
            return;
        }
        lda(r, r.a & 0x70);
        r.cmp(r.a, rom.read(0x8619 + @as(u16, r.y)));
        if (!r.z) {
            cv(@src());
            r.c = false;
            return;
        }
        r.y = ram(f)[0x08];
        lda(r, try bslot(f, r.y));
        if (!r.z) {
            cv(@src());
            r.c = false;
            return;
        }
    }
    // $8D29: not onto rank 8 or rank 1 (a promotion is not a killer)
    cv(@src());
    lda(r, ram(f)[0x0F] & 0x70);
    if (r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    r.cmp(r.a, 0x70);
    if (r.z) {
        cv(@src());
        r.c = false;
        return;
    }
    r.c = true;
}

// ---- make and unmake ----

/// Port of MakeMove ($8D4B-$8E0D): makes ZP_MOVE_FROM/TO[X] at ply X (X = ZP_PLY). Writes
/// ZP_MOVE_SLOT[X] and ZP_CAPT_SLOT[X], BOARD_SLOT, the slot squares, for a promotion the type,
/// base material and RAM_MAX_PIECE, for castling the rook, for en passant the captured pawn, and
/// the 7th-rank list. Registers as at its RTS.
pub fn makeMove(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    lda(r, f.get(.from, r.x) & 0x77);
    r.y = r.a;
    lda(r, try maskedSlot(f, r.y));
    try throughSlot(f, r.a);
    f.set(.mslot, r.x, r.a);
    lda(r, 0);
    try setMaskedSlot(f, r.y, r.a);
    lda(r, f.get(.to, r.x) & 0x77);
    r.y = f.get(.mslot, r.x);
    r.zn(r.y);
    try absWr(f, 0x00B0, r.y, r.a);
    r.y = r.a;
    lda(r, try maskedSlot(f, r.y));
    f.set(.capt, r.x, r.a);
    if (!r.z) {
        cv(@src());
        r.x = r.a;
        lda(r, 0xFF);
        f.zpw(0xB0, r.x, r.a);
        ldx(r, ram(f)[0x22]);
    }
    // $8D72
    lda(r, f.get(.mslot, r.x));
    try setMaskedSlot(f, r.y, r.a);
    lda(r, f.get(.from, r.x));
    if (r.n) {
        cv(@src());
        lda(r, r.a & 0x08);
        if (!r.z) {
            // promotion
            cv(@src());
            ldy(r, 0);
            lda(r, f.get(.to, r.x));
            if (r.n) {
                cv(@src());
                r.y +%= 2;
                r.zn(r.y);
            }
            lda(r, r.a & 0x08);
            if (!r.z) {
                cv(@src());
                r.y +%= 1;
                r.zn(r.y);
            }
            lda(r, f.get(.mslot, r.x));
            r.x = r.a;
            lda(r, rom.read(0x8D43 + @as(u16, r.y)));
            f.zpw(0xD0, r.x, r.a);
            lda(r, f.ab(0x0AA3, r.x));
            r.c = false;
            r.adc(rom.read(0x8D47 + @as(u16, r.y)));
            f.abw(0x0AA3, r.x, r.a);
            lda(r, r.x);
            r.y = ram(f)[0x27];
            r.cmp(r.a, f.rd(0x0243 + @as(u16, r.y)));
            if (r.c) {
                cv(@src());
                f.wr(0x0243 + @as(u16, r.y), r.a);
            }
        } else {
            lda(r, f.get(.to, r.x));
            if (r.n) {
                // castling: the rook
                cv(@src());
                r.y = ram(f)[0x27];
                lda(r, r.a & 0x08);
                if (!r.z) {
                    cv(@src());
                    r.y +%= 2;
                    r.zn(r.y);
                }
                ldx(r, rom.read(0x8633 + @as(u16, r.y)));
                lda(r, try bslot(f, r.x));
                try throughSlot(f, r.a);
                ram(f)[0x08] = r.a;
                lda(r, 0);
                try absWr(f, 0x0108, r.x, r.a);
                ldx(r, rom.read(0x8634 + @as(u16, r.y)));
                lda(r, ram(f)[0x08]);
                try absWr(f, 0x0108, r.x, r.a);
                r.y = r.a;
                f.zpw(0xB0, r.y, r.x);
            } else {
                // en passant: the captured pawn
                cv(@src());
                lda(r, f.get(.to, r.x));
                r.y = ram(f)[0x27];
                r.c = true;
                r.sbc(rom.read(0x8632 + @as(u16, r.y)));
                r.y = r.a;
                lda(r, try bslot(f, r.y));
                try throughSlot(f, r.a);
                f.set(.capt, r.x, r.a);
                r.x = r.a;
                lda(r, 0);
                try absWr(f, 0x0108, r.y, r.a);
                lda(r, 0xFF);
                f.zpw(0xB0, r.x, r.a);
            }
        }
        // $8DE9
        ldx(r, ram(f)[0x22]);
    }
    // $8DEB: a pawn reaching the rank before promotion joins the 7th-rank list
    ldy(r, f.get(.mslot, r.x));
    lda(r, try absRd(f, 0x00D0, r.y));
    if (!r.z) {
        cv(@src());
        return;
    }
    r.y = ram(f)[0x27];
    lda(r, f.get(.to, r.x) & 0x70);
    r.cmp(r.a, rom.read(0x85D9 + @as(u16, r.y)));
    if (!r.z) {
        cv(@src());
        return;
    }
    cv(@src());
    lda(r, r.y);
    r.x = r.a;
    lda(r, r.a | f.rd(0x0246 + @as(u16, r.x)));
    const n = f.rd(0x0246 + @as(u16, r.x)) +% 1;
    f.wr(0x0246 + @as(u16, r.x), n);
    r.zn(n);
    r.y = r.a;
    ldx(r, ram(f)[0x22]);
    lda(r, f.get(.mslot, r.x));
    f.wr(0x0247 + @as(u16, r.y), r.a);
}

/// Port of UnmakeMove ($8E0E-$8EC0): takes back ZP_MOVE_FROM/TO[X] at ply X (X = ZP_PLY), the
/// exact inverse of MakeMove. Registers as at its RTS.
pub inline fn unmakeMove(f: anytype) Err!void {
    const mode: std.lang.CallModifier = if (@import("ref_config").inline_unmake) .always_inline else .auto;
    return @call(mode, undoMove, .{f});
}

/// UnmakeMove ($8E0E-$8EC0), shared by the illegal move and normal return paths.
fn undoMove(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    lda(r, f.get(.to, r.x) & 0x77);
    r.y = r.a;
    lda(r, f.get(.capt, r.x));
    try setMaskedSlot(f, r.y, r.a);
    if (!r.z) {
        cv(@src());
        r.x = r.a;
        f.zpw(0xB0, r.x, r.y);
        ldx(r, ram(f)[0x22]);
    }
    // $8E1F
    lda(r, f.get(.from, r.x) & 0x77);
    r.y = r.a;
    lda(r, f.get(.mslot, r.x));
    try throughSlot(f, r.a);
    try setMaskedSlot(f, r.y, r.a);
    lda(r, r.y);
    ldy(r, f.get(.mslot, r.x));
    try absWr(f, 0x00B0, r.y, r.a);
    lda(r, f.get(.from, r.x));
    if (r.n) {
        cv(@src());
        lda(r, r.a & 0x08);
        if (!r.z) {
            // promotion
            cv(@src());
            ldy(r, 0);
            lda(r, f.get(.to, r.x));
            if (r.n) {
                cv(@src());
                r.y +%= 2;
                r.zn(r.y);
            }
            lda(r, r.a & 0x08);
            if (!r.z) {
                cv(@src());
                r.y +%= 1;
                r.zn(r.y);
            }
            lda(r, f.get(.mslot, r.x));
            r.x = r.a;
            lda(r, 0);
            f.zpw(0xD0, r.x, r.a);
            lda(r, f.ab(0x0AA3, r.x));
            r.c = true;
            r.sbc(rom.read(0x8D47 + @as(u16, r.y)));
            f.abw(0x0AA3, r.x, r.a);
            lda(r, r.x);
            r.y = ram(f)[0x27];
            r.cmp(r.a, f.rd(0x0243 + @as(u16, r.y)));
            if (r.c) {
                cv(@src());
                while (true) {
                    cv(@src());
                    r.x -%= 1;
                    r.zn(r.x);
                    lda(r, f.zp(0xD0, r.x));
                    if (!r.z) break;
                }
                lda(r, r.x);
                f.wr(0x0243 + @as(u16, r.y), r.a);
            }
            // $8E66 BNE $8EA5
            if (r.z) {
                cv(@src());
                try callWithRegs(f, r, unmakeSpecial);
            }
        } else {
            cv(@src());
            try callWithRegs(f, r, unmakeSpecial);
        }
        // $8EA5
        ldx(r, ram(f)[0x22]);
    }
    // $8EA7
    ldy(r, f.get(.mslot, r.x));
    lda(r, try absRd(f, 0x00D0, r.y));
    if (!r.z) {
        cv(@src());
        return;
    }
    r.y = ram(f)[0x27];
    lda(r, f.get(.to, r.x) & 0x70);
    r.cmp(r.a, rom.read(0x85D9 + @as(u16, r.y)));
    if (!r.z) {
        cv(@src());
        return;
    }
    cv(@src());
    lda(r, r.y);
    r.x = r.a;
    const n = f.rd(0x0246 + @as(u16, r.x)) -% 1;
    f.wr(0x0246 + @as(u16, r.x), n);
    r.zn(n);
    ldx(r, ram(f)[0x22]);
}

/// UnmakeMove's castling and en passant part ($8E68-$8EA4), entered with X = ply.
fn unmakeSpecial(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    lda(r, f.get(.to, r.x));
    if (r.n) {
        // castling: the rook back
        cv(@src());
        r.y = ram(f)[0x27];
        lda(r, r.a & 0x08);
        if (!r.z) {
            cv(@src());
            r.y +%= 2;
            r.zn(r.y);
        }
        ldx(r, rom.read(0x8634 + @as(u16, r.y)));
        lda(r, try bslot(f, r.x));
        try throughSlot(f, r.a);
        ram(f)[0x08] = r.a;
        lda(r, 0);
        try absWr(f, 0x0108, r.x, r.a);
        ldx(r, rom.read(0x8633 + @as(u16, r.y)));
        ldy(r, ram(f)[0x08]);
        f.zpw(0xB0, r.y, r.x);
        lda(r, r.y);
        try absWr(f, 0x0108, r.x, r.a);
        if (!r.z) return; // $8E8C BNE $8EA5
    }
    // $8E8E: en passant: the captured pawn back
    cv(@src());
    ldy(r, f.get(.to, r.x));
    lda(r, 0);
    try absWr(f, 0x0108, r.y, r.a);
    lda(r, r.y);
    r.y = ram(f)[0x27];
    r.c = true;
    r.sbc(rom.read(0x8632 + @as(u16, r.y)));
    r.y = r.a;
    lda(r, f.get(.capt, r.x));
    try throughSlot(f, r.a);
    try absWr(f, 0x0108, r.y, r.a);
    r.x = r.a;
    f.zpw(0xB0, r.x, r.y);
}

// ---- attacks and checks ----

/// Port of PieceAttacksSq_Load ($8EC1-$8EC4), falling into PieceAttacksSq: X = $09 (the slot),
/// A = its square.
pub inline fn pieceAttacksSqLoad(f: anytype) Err!void {
    const mode: std.lang.CallModifier = if (@import("ref_config").inline_piece_load) .always_inline else .auto;
    return @call(mode, loadAttacker, .{f});
}

/// PieceAttacksSq_Load ($8EC1-$8EC4), including the fall-through at $8EC5.
fn loadAttacker(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    ldx(r, ram(f)[0x09]);
    lda(r, f.zp(0xB0, r.x));
    return pieceAttacksSq(f);
}

/// Port of PieceAttacksSq ($8EC5-$8EE3), falling into SlideRayClear: does the man of slot X on
/// square A attack square $08? C = 1 if so; X = ply at exit.
pub inline fn pieceAttacksSq(f: anytype) Err!void {
    return @call(check_call, pieceAttack, .{f});
}

/// PieceAttacksSq ($8EC5-$8EE3), including the tail call at $8EE4.
fn pieceAttack(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    r.c = true;
    r.sbc(ram(f)[0x08]);
    ldy(r, f.zp(0xD0, r.x));
    r.x = r.a;
    r.zn(r.x);
    lda(r, rom.read(0xEC78 + @as(u16, r.y)) & rom.read(0xEB00 + @as(u16, r.x)));
    if (r.z) {
        cv(@src());
        r.c = false;
        ldx(r, ram(f)[0x22]);
        return;
    }
    lda(r, rom.read(0xEB00 + @as(u16, r.x)) & 0x06);
    r.c = true;
    if (!r.z) {
        // a step piece: no ray to walk
        cv(@src());
        ldx(r, ram(f)[0x22]);
        return;
    }
    lda(r, rom.read(0xEC00 + @as(u16, r.x)));
    ram(f)[0x0B] = r.a;
    ldx(r, ram(f)[0x09]);
    ldy(r, f.zp(0xB0, r.x));
    return callWithRegs(f, r, slideRayClear);
}

/// Port of SlideRayClear ($8EE4-$8EF5): walks from square Y by -$0B; C = 1 if it reaches $08
/// with every square between empty. X = ply at exit.
pub fn slideRayClear(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    const step = ram(f)[0x0B];
    const target = ram(f)[0x08];
    var from = r.y;
    while (true) {
        // $8EE6 SBC wraps in one byte. CMP and the final LDX replace
        // C, Z and N. Only V survives from the last subtraction.
        const square = if (@import("ref_config").local_ray) sq: {
            const next = from -% step;
            r.v = (from ^ step) & (from ^ next) & 0x80 != 0;
            break :sq next;
        } else sq: {
            lda(r, from);
            r.c = true;
            r.sbc(ram(f)[0x0B]);
            r.cmp(r.a, ram(f)[0x08]);
            break :sq r.a;
        };
        if (square == target) {
            cv(@src());
            r.y = from;
            r.a = square;
            r.c = true;
            break;
        }
        from = square;
        const block = try bslot(f, from);
        if (block != 0) {
            cv(@src());
            r.y = from;
            r.a = block;
            r.c = false;
            break;
        }
        cv(@src());
    }
    ldx(r, ram(f)[0x22]);
}

/// $8EF6-$8EFB: $08 = the square of ZP_SIDE's king, then IsSquareAttacked.
fn kingAttacked(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    const r = &f.r;
    r.y = ram(f)[0x27];
    lda(r, try absRd(f, 0x00B0, r.y));
    ram(f)[0x08] = r.a;
    return isSquareAttacked(f);
}

/// Port of IsSquareAttacked ($8EFD-$8F2F): is square $08 attacked by the side not in ZP_SIDE? C =
/// 1 if so. The enemy's men from RAM_MAX_PIECE down to its king, then its two pawn squares. X = ply.
pub fn isSquareAttacked(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    lda(r, ram(f)[0x27] ^ 0x30);
    r.y = r.a;
    lda(r, f.rd(0x0243 + @as(u16, r.y)));
    ram(f)[0x09] = r.a;
    scan: {
        // $8F05-$8F19. Only matching slots can touch the ray step in
        // $0B. Test them in order, leaving $09 at the successful attacker
        // or one below the king before the separate pawn probes.
        const enemy = r.y;
        const target = ram(f)[0x08];
        if (vector_attackers and @import("ref_config").vector_checks and
            (enemy == 0x10 or enemy == 0x20) and r.a & 0xF0 == enemy and target < 0x80)
        {
            if (Attackers.init(ram(f), enemy, r.a)) |attackers| {
                var hits = attackers.candidates(target);
                while (hits != 0) {
                    r.x = Attackers.takeHighest(&hits, enemy);
                    ram(f)[0x09] = r.x;
                    r.a = f.zp(0xB0, r.x);
                    try callWithRegs(f, r, pieceAttacksSq);
                    if (r.c) return;
                }
                ram(f)[0x09] = enemy - 1;
                break :scan;
            }
        }
        while (true) {
            cv(@src());
            ldx(r, ram(f)[0x09]);
            lda(r, f.zp(0xB0, r.x));
            if (!r.n) {
                cv(@src());
                try callWithRegs(f, r, pieceAttacksSq);
                if (r.c) {
                    cv(@src());
                    ldx(r, ram(f)[0x22]);
                    return;
                }
            }
            // $8F12
            lda(r, ram(f)[0x09]);
            ram(f)[0x09] -%= 1;
            lda(r, r.a & 0x0F);
            if (r.z) break;
        }
    }
    cv(@src());
    r.y = ram(f)[0x27];
    lda(r, ram(f)[0x08]);
    r.c = false;
    r.adc(rom.read(0x8631 + @as(u16, r.y)));
    r.y = r.a;
    try callWithRegs(f, r, core.isEnemyPawn);
    if (!r.c) {
        cv(@src());
        r.y -%= 2;
        r.zn(r.y);
        try callWithRegs(f, r, core.isEnemyPawn);
    }
    ldx(r, ram(f)[0x22]);
}

/// Port of IsOwnKingInCheck ($8F30-$8F41): after MakeMove at ply X, does the move leave the mover's
/// king attacked? C = 1 if so. A king move, or a move out of check, is tested in full
/// (IsSquareAttacked on the king); any other move only for a slider uncovered through its
/// from-square (CheckDiscoveredPin). X = ply at exit.
pub fn isOwnKingInCheck(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    lda(r, f.get(.mslot, r.x) & 0x0F);
    if (r.z) {
        cv(@src());
        return callWithRegs(f, r, kingAttacked);
    }
    lda(r, f.get(.flags, r.x) & 0x01);
    if (!r.z) {
        cv(@src());
        return callWithRegs(f, r, kingAttacked);
    }
    lda(r, f.get(.from, r.x));
    return callWithRegs(f, r, checkDiscoveredPin);
}

/// Port of IsSideInCheck ($8F42-$8F7A): at node entry of ply X (after the flip), is ZP_SIDE's king
/// attacked by the man that moved at ply X - 1, or by a slider it uncovered? At ply 1, or after a
/// special move, the full test. C = 1 if in check. X = ply at exit.
pub fn isSideInCheck(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    r.cmp(r.x, 0x01);
    if (r.z) {
        cv(@src());
        return callWithRegs(f, r, kingAttacked);
    }
    lda(r, f.get(.from, @as(i16, r.x) - 1));
    if (r.n) {
        cv(@src());
        return callWithRegs(f, r, kingAttacked);
    }
    r.y = ram(f)[0x27];
    lda(r, try absRd(f, 0x00B0, r.y));
    ram(f)[0x08] = r.a;
    ldy(r, f.get(.mslot, @as(i16, r.x) - 1));
    ldx(r, f.zp(0xD0, r.y));
    if (!r.z) {
        // a piece
        cv(@src());
        ram(f)[0x09] = r.y;
        try callWithRegs(f, r, pieceAttacksSqLoad);
        if (r.c) {
            cv(@src());
            return;
        }
    } else {
        // a pawn: its two capture squares
        cv(@src());
        r.x = ram(f)[0x27];
        r.c = false;
        r.adc(rom.read(0x8631 + @as(u16, r.x)));
        ldx(r, ram(f)[0x22]);
        r.cmp(r.a, try absRd(f, 0x00B0, r.y));
        if (r.z) {
            cv(@src());
            return;
        }
        r.c = false;
        r.adc(0xFE);
        r.cmp(r.a, try absRd(f, 0x00B0, r.y));
        if (r.z) {
            cv(@src());
            return;
        }
    }
    // $8F75
    cv(@src());
    lda(r, f.get(.from, @as(i16, r.x) - 1));
    return callWithRegs(f, r, checkDiscoveredPin);
}

/// Port of CheckDiscoveredPin ($8F7B-$8FBD): A = a from-square. Does a slider of the other side
/// stand behind it on a line to ZP_SIDE's king, with the squares between the king and A empty? C =
/// 1 if so. X = ply at exit.
pub inline fn checkDiscoveredPin(f: anytype) Err!void {
    return @call(check_call, discoveredPin, .{f});
}

/// CheckDiscoveredPin ($8F7B-$8FBD), entered after testing the moving piece.
fn discoveredPin(f: anytype) Err!void {
    @setEvalBranchQuota(100000); // the many inline accessor calls are analysed in this function
    cv(@src());
    var registers = f.r;
    const r = if (local_regs) &registers else &f.r;
    defer {
        if (local_regs) f.r = registers;
    }
    lda(r, r.a & 0x77);
    ram(f)[0x08] = r.a;
    ldx(r, ram(f)[0x27]);
    r.c = true;
    lda(r, f.zp(0xB0, r.x));
    r.sbc(ram(f)[0x08]);
    r.y = r.a;
    lda(r, rom.read(0xEB00 + @as(u16, r.y)) & 0x38);
    r.c = false;
    if (r.z) {
        cv(@src());
        ldx(r, ram(f)[0x22]);
        return;
    }
    ram(f)[0x0C] = r.a;
    lda(r, rom.read(0xEC00 + @as(u16, r.y)));
    ram(f)[0x0B] = r.a;
    ldy(r, f.zp(0xB0, r.x));
    if (@import("ref_config").pin_ray and r.y & 0x88 == 0) {
        // $8F98. Both endpoints are on board and the ROM mask selected
        // a straight or diagonal ray. No intervening square can reach
        // the stack. Preserve Y one step before $08 on success so that
        // $8F9D tests the vacated square, even if it is still occupied.
        const step = r.a;
        const vacancy = ram(f)[0x08];
        var square = r.y;
        while (true) {
            const next = square -% step; // $8EE6 subtracts a signed step
            if (next == vacancy) {
                r.y = square;
                r.c = true;
                break;
            }
            const block = f.ab(0x0108, next);
            if (block != 0) {
                r.y = next;
                r.a = block;
                r.v = false; // both squares fit a signed byte
                break;
            }
            square = next;
        }
    } else {
        // A stale PV can remove the king. Keep every off-board read.
        try callWithRegs(f, r, slideRayClear);
    }
    if (!r.c) {
        cv(@src());
        ldx(r, ram(f)[0x22]);
        return;
    }
    while (true) {
        cv(@src());
        // $8F9D
        lda(r, r.y);
        r.c = true;
        r.sbc(ram(f)[0x0B]);
        r.y = r.a;
        lda(r, r.a & 0x88);
        r.c = false;
        if (!r.z) {
            cv(@src());
            ldx(r, ram(f)[0x22]);
            return;
        }
        lda(r, if (@import("ref_config").pin_ray) f.ab(0x0108, r.y) else try bslot(f, r.y));
        if (!r.z) break;
    }
    cv(@src());
    r.y = r.a;
    lda(r, r.a & ram(f)[0x27]);
    if (!r.z) {
        cv(@src());
        ldx(r, ram(f)[0x22]);
        return;
    }
    ldx(r, f.zp(0xD0, r.y));
    lda(r, rom.read(0xEC78 + @as(u16, r.x)) & ram(f)[0x0C]);
    if (!r.z) {
        cv(@src());
        r.c = true;
    }
    ldx(r, ram(f)[0x22]);
}
