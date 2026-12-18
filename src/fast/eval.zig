//! HAND-WRITTEN. The fast engine F's search-time evaluation (docs/PHASE3_PLAN.md section 4.1),
//! literal shape: EvalMoveDelta, EvalMovedPiece, EvalPiece and its six piece evaluators, with the
//! helpers they reach, ported from the disassembly (disasm/supercon.asm; docs/arch/50-evaluation.md).
//!
//! Every routine works on the image through src/fast/core.zig's accessors and leaves the registers
//! (`f.r`) and every image byte it writes, zero-page scratch included, as the original leaves them at
//! its RTS. Flags are kept exactly where a caller can branch on them, so the code follows the
//! instructions closely; step 8 may shorten it, one switch at a time, against R.
//!
//! Addressing follows the opcodes: `zp,X` (`f.zp`) wraps inside page 0, `abs,X` / `abs,Y`
//! (`f.ab`) do not. The per-ply arrays, and the bytes that alias them (ZP_SLOT_SQ $B0-$BC is also
//! ZP_MOVE_SLOT, the base material $0AA3-$0AB2 is also RAM_GEN_DIRCNT), are reached by address
//! through `f.rd`/`f.wr`, so F's separate arrays give the same bytes as the image.
//!
//! Interventions in this code (tools/oracle/interventions.py): DEV010 at $9829. DEV005 ($A241)
//! applies only when EvalMovedPiece is called from $A6F6 in root set-up (return address $A6F8);
//! in the tree it is called from $88BA (return $88BD) and never applies, so it is not tested here.
//! The class C switch `fix_king_passed_pawn_branch` (DEV-003) at $99D5.

const std = @import("std");
const ref = @import("../ref/ref.zig");
const rom = @import("../rom.zig");
const core = @import("core.zig");

const Err = core.Err;
const cv = core.cv;
const local_delta = @import("ref_config").local_delta;
const local_knight = @import("ref_config").local_knight;

// ---- register and memory operations, as the 6502 sets the flags ----

inline fn lda(f: anytype, v: u8) void {
    f.r.a = v;
    f.r.zn(v);
}
inline fn ldx(f: anytype, v: u8) void {
    f.r.x = v;
    f.r.zn(v);
}
inline fn ldy(f: anytype, v: u8) void {
    f.r.y = v;
    f.r.zn(v);
}
inline fn tax(f: anytype) void {
    ldx(f, f.r.a);
}
inline fn tay(f: anytype) void {
    ldy(f, f.r.a);
}
inline fn txa(f: anytype) void {
    lda(f, f.r.x);
}
inline fn tya(f: anytype) void {
    lda(f, f.r.y);
}
inline fn inx(f: anytype) void {
    ldx(f, f.r.x +% 1);
}
inline fn dex(f: anytype) void {
    ldx(f, f.r.x -% 1);
}
inline fn iny(f: anytype) void {
    ldy(f, f.r.y +% 1);
}
inline fn dey(f: anytype) void {
    ldy(f, f.r.y -% 1);
}
inline fn andA(f: anytype, m: u8) void {
    lda(f, f.r.a & m);
}
inline fn oraA(f: anytype, m: u8) void {
    lda(f, f.r.a | m);
}
inline fn eorA(f: anytype, m: u8) void {
    lda(f, f.r.a ^ m);
}
inline fn cmpA(f: anytype, m: u8) void {
    f.r.cmp(f.r.a, m);
}
inline fn aslA(f: anytype) void {
    f.r.a = f.r.asl(f.r.a);
}
inline fn lsrA(f: anytype) void {
    f.r.a = f.r.lsr(f.r.a);
}
inline fn rorA(f: anytype) void {
    f.r.a = f.r.ror(f.r.a);
}
/// INC of an image byte (wraps, as the 6502).
inline fn inc(f: anytype, addr: u16) void {
    const v = f.rd(addr) +% 1;
    f.wr(addr, v);
    f.r.zn(v);
}
inline fn dec(f: anytype, addr: u16) void {
    const v = f.rd(addr) -% 1;
    f.wr(addr, v);
    f.r.zn(v);
}
/// A zero-page scalar (scratch $08-$1F, $20-$3E): not in any per-ply array.
inline fn z(f: anytype, addr: u8) u8 {
    return f.s.ram[addr];
}
inline fn zw(f: anytype, addr: u8, v: u8) void {
    f.s.ram[addr] = v;
}
inline fn romb(addr: u16) u8 {
    return rom.read(addr);
}

// ---- small arithmetic helpers ----

/// Port of sub_9BDA ($9BDA-$9BE3): $08:$09 += A (CLC; ADC $09; BCC; INC $08; STA $09).
pub fn sub9BDA(f: anytype) void {
    cv(@src());
    f.r.c = false;
    f.r.adc(z(f, 0x09));
    if (f.r.c) {
        cv(@src());
        inc(f, 0x08);
    }
    zw(f, 0x09, f.r.a);
}

/// Port of sub_9BE4 ($9BE4-$9BF1): $08:$09 -= A, A saved in $19.
pub fn sub9BE4(f: anytype) void {
    cv(@src());
    f.r.c = true;
    zw(f, 0x19, f.r.a);
    lda(f, z(f, 0x09));
    f.r.sbc(z(f, 0x19));
    if (!f.r.c) {
        cv(@src());
        dec(f, 0x08);
    }
    zw(f, 0x09, f.r.a);
}

/// Port of sub_9C1E ($9C1E-$9C20), falling into sub_9C21: A -= $08 (SEC; SBC).
pub fn sub9C1E(f: anytype) void {
    cv(@src());
    f.r.c = true;
    f.r.sbc(z(f, 0x08));
    sub9C21(f);
}

/// Port of sub_9C21 ($9C21-$9C2B): Y = |A| (A as a signed byte), A = the distance table $8010,Y.
pub fn sub9C21(f: anytype) void {
    cv(@src());
    tay(f);
    if (f.r.n) {
        cv(@src());
        eorA(f, 0xFF);
        tay(f);
        iny(f);
    }
    lda(f, romb(0x8010 + @as(u16, f.r.y)));
}

/// Port of LookupKingEndgame ($99DD-$99EE): A = TBL_KING_EG_PST[(sq & 7) | ((sq ROR 1) & $38)].
pub fn lookupKingEndgame(f: anytype) void {
    cv(@src());
    zw(f, 0x0A, f.r.a);
    andA(f, 0x07);
    zw(f, 0x08, f.r.a);
    lda(f, z(f, 0x0A));
    rorA(f);
    andA(f, 0x38);
    oraA(f, z(f, 0x08));
    tay(f);
    lda(f, romb(0x98C8 + @as(u16, f.r.y)));
}

/// Port of CheckDeltaAttack ($A2A2-$A2AF): Y = A - $09; if $0A & TBL_0X88_ATTACK[Y], INC $0E.
pub fn checkDeltaAttack(f: anytype) void {
    cv(@src());
    f.r.c = true;
    f.r.sbc(z(f, 0x09));
    tay(f);
    lda(f, z(f, 0x0A));
    andA(f, romb(0xEB00 + @as(u16, f.r.y)));
    if (!f.r.z) {
        cv(@src());
        inc(f, 0x0E);
    }
}

/// Port of sub_A2A0 ($A2A0-$A2A1): LDA $08, then CheckDeltaAttack.
pub fn subA2A0(f: anytype) void {
    cv(@src());
    lda(f, z(f, 0x08));
    checkDeltaAttack(f);
}

/// Port of CountTargetAttacks ($A276-$A29F): $0E = how many of the four root targets of ZP_SIDE
/// ($024F + side + k) the piece moved at ply X attacks by the empty-board delta test; X = ZP_PLY.
pub fn countTargetAttacks(f: anytype) void {
    cv(@src());
    zw(f, 0x0E, 0);
    lda(f, 0);
    ldy(f, f.get(.mslot, f.r.x));
    lda(f, f.ab(0x00B0, f.r.y));
    zw(f, 0x09, f.r.a);
    lda(f, f.ab(0x00D0, f.r.y));
    tay(f);
    lda(f, romb(0xEC78 + @as(u16, f.r.y)));
    zw(f, 0x0A, f.r.a);
    lda(f, z(f, 0x27));
    zw(f, 0x0C, f.r.a);
    ldx(f, 4);
    while (true) {
        cv(@src());
        ldy(f, z(f, 0x0C));
        lda(f, f.ab(0x024F, f.r.y));
        checkDeltaAttack(f);
        inc(f, 0x0C);
        dex(f);
        if (f.r.z) break;
    }
    ldx(f, z(f, 0x22));
}

/// Repeated StepAndCheckEnemyPawn ($A20D-$A22F), as called at $96A4,
/// $A1EE and $A1FB. Only the final ADC's overflow and the last on-board
/// slot survive. The walk passes through every man except an enemy pawn.
inline fn walkEnemyPawn(f: anytype, start: u8) Err!void {
    if (!@import("ref_config").pawn_walk) {
        zw(f, 0x0C, start);
        while (true) {
            try core.stepAndCheckEnemyPawn(f);
            if (f.r.c or !f.r.z) return;
        }
    }
    const side = z(f, 0x27);
    const step = romb(0x8632 + @as(u16, side));
    var previous = start;
    var square: u8 = undefined;
    while (true) {
        square = previous +% step;
        if (square & 0x88 != 0) break;
        // $0108 + square <= $017F after the $88 test, below the stack.
        const slot = f.ab(0x0108, square);
        f.r.x = slot;
        if (slot != 0 and slot & side == 0 and f.zp(0xD0, slot) == 0) break;
        previous = square;
    }
    zw(f, 0x0C, square);
    f.r.y = square;
    f.r.v = (previous ^ square) & (step ^ square) & 0x80 != 0;
    f.r.c = square & 0x88 == 0;
    lda(f, square & 0x88);
}

/// Port of sub_A1D1 ($A1D1-$A1DA) with sub_A1EA ($A1EA-$A20C): saves X Y A in $0D $0E $0F, then
/// walks from A + 1 and from A - 1 by the pawn step of ZP_SIDE ($0C), over empty squares and men
/// that are not enemy pawns, until a square off the board or an enemy pawn: C = 0 if either walk
/// met an enemy pawn, else 1; A X Y restored from $0F $0D $0E.
pub fn subA1D1(f: anytype) Err!void {
    cv(@src());
    zw(f, 0x0D, f.r.x);
    zw(f, 0x0E, f.r.y);
    zw(f, 0x0F, f.r.a);
    // sub_A1EA. The second file is only visited if the first was clear.
    const start = f.r.a;
    cv(@src());
    try walkEnemyPawn(f, start +% 1);
    if (!f.r.c) {
        cv(@src());
        try walkEnemyPawn(f, start -% 1);
    }
    if (f.r.c) {
        cv(@src());
        f.r.c = false; // $A205 CLC
    } else {
        cv(@src());
        f.r.c = true; // $A202 SEC
    }
    lda(f, z(f, 0x0F));
    ldx(f, z(f, 0x0D));
    ldy(f, z(f, 0x0E));
}

// ---- the Pre-Scan Heuristic's square tests, as the tree uses them ($C6ED-$C812, $C8EB, $DCB5) ----

/// The chain $C6ED-$C756: each entry is `LDX base,Y / BNE sub_C759`, falling into the next entry
/// when the byte read is 0; the last ($C756) falls into sub_C759 itself.
const chain_base = [_]u16{
    0x85EC, 0x8615, 0x8611, 0x860D, 0x861E, 0x8614, 0x85ED, 0x85F0, 0x861A, 0x860B, 0x8612,
    0x8617, 0x8618, 0x85EA, 0x8613, 0x860C, 0x861C, 0x85EF, 0x861D, 0x861B, 0x85EE, 0x85EB,
};
const c6ed = 0; // sub_C6ED ($85EC)
const c6f2 = 1; // sub_C6F2 ($8615)
const c70b = 6; // sub_C70B ($85ED)
const c742 = 17; // sub_C742 ($85EF)

/// Ports of the entries sub_C6ED, sub_C6F2, sub_C70B and sub_C742 of the chain into sub_C759, as
/// the tree calls them: always with Y = ZP_SIDE ($10 or $20), for which their bytes are nonzero
/// ($85FC/$860C = $64/$13, $8625/$8635 = $54/$24, $85FD/$860D = $65/$14, $85FF/$860F = $67/$16), so
/// the BNE is always taken and the fall-through into the next entry cannot happen.
fn squareChain(f: anytype, comptime first: usize) Err!void {
    cv(@src());
    ldx(f, romb(chain_base[first] + @as(u16, f.r.y)));
    if (f.r.z) unreachable; // Y is not ZP_SIDE: no caller in the tree does this
    return subC759(f);
}

/// Port of sub_C759 ($C759-$C75E): sub_C7F8, then CMP #1.
fn subC759(f: anytype) Err!void {
    cv(@src());
    try subC7F8(f);
    cmpA(f, 0x01);
}

/// Port of sub_C7F8 ($C7F8-$C7FF, into $C808): A = the mask of the piece on square X when it is a
/// man of ZP_SIDE, else 0 (A = the BOARD_SLOT byte, 0, when the square is empty).
fn subC7F8(f: anytype) Err!void {
    cv(@src());
    lda(f, try f.boardSlot(f.r.x));
    if (f.r.z) {
        cv(@src());
        return;
    }
    tax(f);
    return subC808(f);
}

/// Port of sub_C800 ($C800-$C807, into $C808): as sub_C7F8 for a man of the side not in ZP_SIDE.
fn subC800(f: anytype) Err!void {
    cv(@src());
    lda(f, try f.boardSlot(f.r.x));
    if (f.r.z) {
        cv(@src());
        return;
    }
    tax(f);
    eorA(f, 0x30);
    return subC808(f);
}

/// $C808-$C812: AND ZP_SIDE; BEQ; A = TBL_PIECE_MASK[ZP_SLOT_TYPE[X]].
fn subC808(f: anytype) Err!void {
    cv(@src());
    andA(f, z(f, 0x27));
    if (f.r.z) {
        cv(@src());
        return;
    }
    lda(f, f.zp(0xD0, f.r.x));
    tax(f);
    lda(f, romb(0xEC78 + @as(u16, f.r.x)));
}

/// Port of sub_C8EB ($C8EB-$C8F2): A = ZP_SLOT_SQ[$8084 + Y] & 4.
fn subC8EB(f: anytype) void {
    cv(@src());
    ldx(f, romb(0x8084 + @as(u16, f.r.y)));
    lda(f, f.zp(0xB0, f.r.x));
    andA(f, 0x04);
}

/// Port of sub_DCB5 ($DCB5-$DCBF, into sub_DCC0): the square test on A - 1, and when it gives 0, on
/// A + 1 ($13 + 2); squares off the board give A & $88 (nonzero).
fn subDCB5(f: anytype) Err!void {
    cv(@src());
    tax(f);
    dex(f);
    try subDCC0(f);
    if (f.r.z) {
        cv(@src());
        return;
    }
    ldx(f, z(f, 0x13));
    inx(f);
    inx(f);
    return subDCC0(f);
}

/// Port of sub_DCC0 ($DCC0-$DCCA): $13 = X; when X is on the board, sub_C759.
fn subDCC0(f: anytype) Err!void {
    cv(@src());
    zw(f, 0x13, f.r.x);
    txa(f);
    andA(f, 0x88);
    if (!f.r.z) {
        cv(@src());
        return;
    }
    return subC759(f);
}

// ---- EvalMoveDelta and EvalMovedPiece ----

inline fn word(hi: u8, lo: u8) u16 {
    return (@as(u16, hi) << 8) | lo;
}

/// Port of EvalMoveDelta ($88BA-$8946), called by Search at $87C7 after the make at ply X
/// (X = ZP_PLY): the moved piece's new value (EvalMovedPiece), the change from its saved value, the
/// parent's incremental score and the captured man's value, the castling bonus ($88EE-$8929);
/// stores the score in RAM_INC_SC[ply + 1] ($09CA/$09DF,X) and its negation in RAM_BEST_SC[ply + 1]
/// ($09F6/$0A0C,X). Exit: A is the complemented low byte. Z and N reflect the last INC.
pub fn evalMoveDelta(f: anytype) Err!void {
    cv(@src());
    const moved = try updateMovedPiece(f, local_delta);
    const x = if (local_delta) moved.ply else f.r.x;
    // $88BD-$88ED. Each pair of SBCs wraps at 16 bits. C and V come
    // from the last subtraction, or the addition when a man was taken.
    const current = if (local_delta) moved.current else word(z(f, 0x08), z(f, 0x09));
    const saved = if (local_delta) moved.saved else word(f.get(.save_h, x), f.get(.save_l, x));
    const parent = word(f.get(.inc_h, x), f.get(.inc_l, x));
    const change = current -% saved;
    var delta = change -% parent;
    f.r.c = change >= parent;
    f.r.v = (change ^ parent) & (change ^ delta) & 0x8000 != 0;
    const captured = f.get(.capt, x);
    f.r.y = captured;
    if (captured != 0) {
        cv(@src());
        const value = word(f.ab(0x0AE3, captured), f.ab(0x0B03, captured));
        const sum = delta +% value;
        f.r.c = sum < delta;
        f.r.v = (value ^ sum) & (delta ^ sum) & 0x8000 != 0;
        delta = sum;
    }
    zw(f, 0x08, @truncate(delta >> 8));
    zw(f, 0x09, @truncate(delta));
    // $88EE: castling (from bit 7 set, bit 3 clear; to bit 7 set)
    const from = f.get(.from, x);
    if (from & 0x88 == 0x80 and f.get(.to, x) & 0x80 != 0) {
        cv(@src());
        lda(f, f.get(.to, x));
        lsrA(f);
        ldy(f, z(f, 0x27));
        eorA(f, f.ab(0x0B44, f.r.y));
        ldy(f, 0x50);
        andA(f, 0x04);
        if (!f.r.z) {
            cv(@src());
            txa(f);
            lsrA(f);
            ldy(f, 0x3E);
            if (f.r.c) {
                cv(@src());
                ldy(f, 0x62);
            }
        }
        tya(f);
        f.r.bit(z(f, 0x3C));
        if (f.r.n) {
            cv(@src());
            lsrA(f);
            lsrA(f);
        }
        sub9BDA(f);
        lda(f, f.get(.to, x));
        andA(f, 0x77);
        f.r.adc(f.get(.from, x)); // C from sub_9BDA, as on the 6502
        lsrA(f);
        andA(f, 0x07);
        oraA(f, z(f, 0x27));
        tay(f);
        lda(f, f.ab(0x0B45, f.r.y));
        sub9BDA(f);
        delta = word(z(f, 0x08), z(f, 0x09));
    }
    cv(@src());
    // $892A-$8946. The stand-pat score is the wrapping negation.
    // On a low-byte carry INC operates on the high byte as well.
    const score = if (local_delta) delta else word(z(f, 0x08), z(f, 0x09));
    const hi: u8 = @truncate(score >> 8);
    const lo: u8 = @truncate(score);
    const opposite = 0 -% score;
    f.set(.inc_h, @as(i16, x) + 1, hi);
    f.set(.best_h, @as(i16, x) + 1, @truncate(opposite >> 8));
    f.set(.inc_l, @as(i16, x) + 1, lo);
    f.set(.best_l, @as(i16, x) + 1, @truncate(opposite));
    f.r.a = ~lo;
    f.r.zn(if (lo == 0) @truncate(opposite >> 8) else @truncate(opposite));
}

/// Port of EvalMovedPiece ($A238-$A275, with $A230-$A237): the evaluation of the piece moved at
/// ply ZP_PLY (0 in Mate Solver mode, ZP_MATE_PLIES != 0), less $10 when the move undoes the move
/// two plies back ($A241-$A251), plus its base material: the new dynamic value of its slot, also in
/// $08:$09, the old one saved in RAM_SAVE_PVAL[ply]. Exit: X = ZP_PLY, Y = the slot.
pub fn evalMovedPiece(f: anytype) Err!void {
    _ = try updateMovedPiece(f, false);
}

const PieceUpdate = struct { ply: u8, current: u16, saved: u16 };

/// Port of EvalMovedPiece ($A238-$A275). The caller at $88BD immediately
/// replaces the scratch score and flags. Pass both words directly there,
/// keeping the RAM save for unmake and the slot update for capture reads.
inline fn updateMovedPiece(f: anytype, comptime forward: bool) Err!PieceUpdate {
    cv(@src());
    lda(f, z(f, 0x1A));
    if (!f.r.z) {
        cv(@src());
        lda(f, 0);
        zw(f, 0x08, 0);
        zw(f, 0x09, 0);
    } else {
        cv(@src());
        try evalPiece(f);
    }
    // $A23F; $A241 is DEV005's point, which never applies in the tree (see the file comment)
    ldx(f, z(f, 0x22));
    const x = f.r.x;
    lda(f, f.get(.from, x));
    cmpA(f, f.get(.to, @as(i16, x) - 2));
    if (f.r.z) {
        cv(@src());
        lda(f, f.get(.to, x));
        cmpA(f, f.get(.from, @as(i16, x) - 2));
        if (f.r.z) {
            cv(@src());
            lda(f, 0x10);
            sub9BE4(f);
        }
    }
    // $A252-$A275. Save the previous value before replacing it. The base
    // plus the positional adjustment wraps like the two ADC instructions.
    const slot = f.get(.mslot, x);
    f.r.y = slot;
    const saved = word(f.ab(0x0AE3, slot), f.ab(0x0B03, slot));
    f.set(.save_h, x, @truncate(saved >> 8));
    f.set(.save_l, x, @truncate(saved));
    const base = word(f.ab(0x0AA3, slot), f.ab(0x0AC3, slot));
    const positional = word(z(f, 0x08), z(f, 0x09));
    const value = base +% positional;
    f.abw(0x0B03, slot, @truncate(value));
    f.abw(0x0AE3, slot, @truncate(value >> 8));
    if (!forward) {
        zw(f, 0x09, @truncate(value));
        zw(f, 0x08, @truncate(value >> 8));
        f.r.c = value < base;
        f.r.v = (base ^ value) & (positional ^ value) & 0x8000 != 0;
        lda(f, @truncate(value >> 8));
    }
    return .{ .ply = x, .current = value, .saved = saved };
}

// ---- EvalPiece ----

/// Port of EvalPiece ($949B-$94AC): the evaluator of the type of the slot moved at ply X, through
/// the table $948F (the jump address is left in $08:$09, as JMP ($0008) reads it). A target outside
/// the six evaluators is the original's jump into data: error.BadDispatch, as R.
pub fn evalPiece(f: anytype) Err!void {
    cv(@src());
    ldy(f, f.get(.mslot, f.r.x));
    lda(f, f.ab(0x00D0, f.r.y));
    aslA(f);
    tay(f);
    // $94A2-$94AC. The scratch bytes remain visible even on a bad
    // dispatch. The second LDA determines A, Z and N at evaluator entry.
    const offset = @as(u16, f.r.y);
    const lo = romb(0x948F + offset);
    const hi = romb(0x9490 + offset);
    zw(f, 0x08, lo);
    zw(f, 0x09, hi);
    lda(f, hi);
    const t = if (@import("ref_config").local_dispatch)
        word(hi, lo)
    else
        word(z(f, 0x09), z(f, 0x08));
    switch (t) {
        0x959B => return evalPawn(f),
        0x9920 => return evalKing(f),
        0x99EF => return evalKnight(f),
        0x9AD9 => return evalRook(f),
        0x9B12 => return evalBishop(f),
        0x9B8C => return evalQueen(f),
        else => {
            cv(@src());
            f.s.exit_pc = 0x94AC;
            return error.BadDispatch;
        },
    }
}

/// Port of sub_959B ($959B-$97AF), the pawn evaluator.
pub fn evalPawn(f: anytype) Err!void {
    @setEvalBranchQuota(20000); // the analysis of the labelled switch's inline calls
    cv(@src());
    const L = enum { s95C7, s95EA, s95FB, s95FE, s9616, s962A, s9648, s9655, s966F, s96A4, s96B0, s96B5, s96D3, s96D6, s96E6, s96E8, s96EB, s9716, s9732, s9770, s9777, s9797 };
    lda(f, 0xFF);
    zw(f, 0x08, 0xFF);
    lda(f, 0xEE);
    zw(f, 0x09, 0xEE);
    ldy(f, f.get(.mslot, f.r.x));
    lda(f, f.ab(0x00B0, f.r.y));
    zw(f, 0x0A, f.r.a);
    f.r.c = false;
    f.r.adc(0x11);
    andA(f, 0xEE);
    eorA(f, 0x44);
    zw(f, 0x17, f.r.a);
    var pc: L = .s95C7;
    _ = &pc; // a run-time value: the labelled switch below is the pawn evaluator's control flow
    if (f.r.z) {
        cv(@src());
        lda(f, 0x53);
        f.r.bit(z(f, 0x3C));
        var add = true;
        if (f.r.n) {
            cv(@src());
            lda(f, f.s.ram[0x0B38]);
            cmpA(f, 0x24);
            if (!f.r.c) {
                cv(@src());
                add = false;
            } else lda(f, 0x18);
        }
        if (add) sub9BDA(f);
    }
    sw: switch (pc) {
        .s95C7 => {
            cv(@src());
            f.r.cmp(f.r.y, f.s.ram[0x0BBD]);
            if (!f.r.z) continue :sw .s95EA;
            ldy(f, z(f, 0x27));
            lda(f, f.ab(0x0B28, f.r.y));
            cmpA(f, 0x22);
            if (!f.r.n) continue :sw .s95EA;
            cv(@src());
            lda(f, z(f, 0x0A));
            f.r.c = false;
            f.r.adc(romb(0x8632 + @as(u16, f.r.y)));
            tay(f);
            lda(f, try f.boardSlot(f.r.y));
            eorA(f, 0x30);
            cmpA(f, z(f, 0x27));
            if (!f.r.z) continue :sw .s95EA;
            cv(@src());
            lda(f, 0x38);
            sub9BE4(f);
            continue :sw .s95EA;
        },
        .s95EA => {
            cv(@src());
            ldy(f, z(f, 0x27));
            lda(f, z(f, 0x0A));
            andA(f, 0xF0);
            cmpA(f, romb(0x85D9 + @as(u16, f.r.y)));
            if (f.r.z) continue :sw .s95FB;
            cmpA(f, romb(0x8601 + @as(u16, f.r.y)));
            if (!f.r.z) continue :sw .s95FE;
            cv(@src());
            f.r.c = false;
            continue :sw .s95FB;
        },
        .s95FB => {
            cv(@src());
            try sub97B0(f);
            continue :sw .s95FE;
        },
        .s95FE => {
            cv(@src());
            lda(f, z(f, 0x0A));
            f.r.c = true;
            f.r.sbc(romb(0x8631 + @as(u16, f.r.y)));
            tay(f);
            try isFriendlyPawn(f);
            if (!f.r.c) {
                cv(@src());
                iny(f);
                iny(f);
                try isFriendlyPawn(f);
                if (!f.r.c) continue :sw .s9616;
            }
            cv(@src());
            lda(f, 0x0C);
            sub9BDA(f);
            continue :sw .s9616;
        },
        .s9616 => {
            cv(@src());
            ldy(f, z(f, 0x0A));
            iny(f);
            try isFriendlyPawn(f);
            if (!f.r.c) {
                cv(@src());
                dey(f);
                dey(f);
                try isFriendlyPawn(f);
                if (!f.r.c) continue :sw .s962A;
            }
            cv(@src());
            lda(f, 0x0F);
            sub9BDA(f);
            continue :sw .s962A;
        },
        .s962A => {
            cv(@src());
            lda(f, 0x02);
            zw(f, 0x0B, 0x02);
            lda(f, z(f, 0x0A));
            ldy(f, z(f, 0x27));
            f.r.c = false;
            f.r.adc(romb(0x8631 + @as(u16, f.r.y)));
            sub9882(f);
            dey(f);
            dey(f);
            tya(f);
            sub9882(f);
            lda(f, z(f, 0x0B));
            if (!f.r.z) continue :sw .s9648;
            cv(@src());
            lda(f, 0x98);
            sub9BDA(f);
            continue :sw .s9648;
        },
        .s9648 => {
            cv(@src());
            lda(f, z(f, 0x0A));
            andA(f, 0x07);
            zw(f, 0x13, f.r.a);
            ldy(f, z(f, 0x27));
            ldx(f, f.ab(0x0244, f.r.y));
            ldy(f, 0x01);
            continue :sw .s9655;
        },
        .s9655 => {
            cv(@src());
            lda(f, f.zp(0xD0, f.r.x));
            if (!f.r.z) continue :sw .s96EB; // $9667 JMP $96EB
            lda(f, f.zp(0xB0, f.r.x));
            andA(f, 0x87);
            cmpA(f, z(f, 0x13));
            if (f.r.z) {
                cv(@src());
                dey(f);
                if (!f.r.z) continue :sw .s966F;
            }
            cv(@src());
            dex(f);
            if (!f.r.z) continue :sw .s9655;
            continue :sw .s96EB;
        },
        .s966F => {
            cv(@src());
            ldx(f, z(f, 0x22));
            lda(f, f.get(.capt, f.r.x));
            if (f.r.z) {
                cv(@src());
                lda(f, 0x30); // $966A
                continue :sw .s96E8;
            }
            ldy(f, z(f, 0x27));
            lda(f, z(f, 0x0A));
            zw(f, 0x0C, f.r.a);
            cmpA(f, romb(0x8616 + @as(u16, f.r.y)));
            if (!f.r.z) continue :sw .s96A4;
            lda(f, f.ab(0x00B0, f.r.y));
            cmpA(f, romb(0x85E7 + @as(u16, f.r.y)));
            if (!f.r.z) continue :sw .s96A4;
            cv(@src());
            ldx(f, romb(0x8084 + @as(u16, f.r.y)));
            lda(f, f.ab(0x0B43, f.r.x));
            andA(f, 0x20);
            var call9807 = true;
            if (!f.r.z) {
                cv(@src());
                try squareChain(f, c70b);
                if (f.r.z) {
                    call9807 = false;
                } else {
                    try squareChain(f, c6f2);
                    if (f.r.z) call9807 = false;
                }
            }
            if (call9807) {
                cv(@src());
                sub9807(f);
            }
            lda(f, 0x18); // $969F
            sub9BE4(f);
            continue :sw .s96A4;
        },
        .s96A4 => {
            cv(@src());
            try walkEnemyPawn(f, z(f, 0x0C));
            if (f.r.c) continue :sw .s96B0;
            cv(@src());
            lda(f, 0x1C);
            sub9BE4(f);
            continue :sw .s96B0;
        },
        .s96B0 => {
            cv(@src());
            ldy(f, z(f, 0x27));
            ldx(f, f.ab(0x0244, f.r.y));
            continue :sw .s96B5;
        },
        .s96B5 => {
            cv(@src());
            lda(f, f.zp(0xD0, f.r.x));
            if (!f.r.z) continue :sw .s96D6;
            lda(f, f.zp(0xB0, f.r.x));
            if (f.r.n) continue :sw .s96D3;
            f.r.c = true;
            f.r.sbc(z(f, 0x0A));
            if (f.r.n) {
                cv(@src());
                eorA(f, 0xFF);
                f.r.c = false;
                f.r.adc(0x01);
            }
            tay(f);
            f.r.cmp(f.r.y, 0x01);
            if (f.r.z) continue :sw .s96E6;
            lda(f, romb(0x951F + @as(u16, f.r.y)));
            if (f.r.z) continue :sw .s96D3;
            if (!f.r.n) continue :sw .s96E6;
            continue :sw .s96D3;
        },
        .s96D3 => {
            cv(@src());
            dex(f);
            if (!f.r.z) continue :sw .s96B5;
            continue :sw .s96D6;
        },
        .s96D6 => {
            cv(@src());
            lda(f, 0x50);
            ldx(f, z(f, 0x17));
            if (!f.r.z) continue :sw .s96E8;
            lda(f, 0x68);
            f.r.bit(z(f, 0x3C));
            if (f.r.n) continue :sw .s96E8;
            cv(@src());
            lda(f, 0x88);
            continue :sw .s96E8;
        },
        .s96E6 => {
            cv(@src());
            lda(f, 0x20);
            continue :sw .s96E8;
        },
        .s96E8 => {
            cv(@src());
            sub9BE4(f);
            continue :sw .s96EB;
        },
        .s96EB => {
            cv(@src());
            f.r.bit(z(f, 0x3C));
            if (!f.r.n) return;
            // $96F0: the endgame block
            cv(@src());
            ldy(f, z(f, 0x27));
            ldx(f, romb(0x8084 + @as(u16, f.r.y)));
            lda(f, f.zp(0xB0, f.r.x));
            eorA(f, romb(0x85D1 + @as(u16, f.r.y)));
            zw(f, 0x17, f.r.a);
            lda(f, z(f, 0x0A));
            eorA(f, romb(0x85D1 + @as(u16, f.r.y)));
            zw(f, 0x18, f.r.a);
            tax(f);
            lda(f, romb(0x94B7 + @as(u16, f.r.x)));
            ldx(f, z(f, 0x17));
            andA(f, romb(0x94AF + @as(u16, f.r.x)));
            if (!f.r.z) return;
            cv(@src());
            ldx(f, romb(0x8084 + @as(u16, f.r.y)));
            lda(f, f.ab(0x0244, f.r.x));
            zw(f, 0x15, f.r.a);
            continue :sw .s9716;
        },
        .s9716 => {
            cv(@src());
            ldx(f, z(f, 0x15));
            lda(f, f.zp(0xD0, f.r.x));
            if (!f.r.z) continue :sw .s9732;
            lda(f, f.zp(0xB0, f.r.x));
            if (f.r.n) continue :sw .s9732;
            eorA(f, romb(0x85D1 + @as(u16, f.r.y)));
            zw(f, 0x16, f.r.a);
            lda(f, z(f, 0x18));
            f.r.c = true;
            f.r.sbc(z(f, 0x16));
            if (f.r.n) continue :sw .s9732;
            tax(f);
            lda(f, romb(0x951F + @as(u16, f.r.x)));
            if (!f.r.z) return; // $97AF
            continue :sw .s9732;
        },
        .s9732 => {
            cv(@src());
            dec(f, 0x15);
            lda(f, z(f, 0x15));
            andA(f, 0x0F);
            if (!f.r.z) continue :sw .s9716;
            cv(@src());
            lda(f, z(f, 0x18));
            lsrA(f);
            lsrA(f);
            lsrA(f);
            lsrA(f);
            zw(f, 0x15, f.r.a);
            lda(f, z(f, 0x18));
            andA(f, 0x07);
            zw(f, 0x0C, f.r.a);
            f.r.c = true;
            f.r.sbc(z(f, 0x17));
            sub9C21(f);
            ldy(f, z(f, 0x27));
            zw(f, 0x17, f.r.a);
            f.r.c = false;
            f.r.sbc(z(f, 0x15)); // CLC; SBC: A - $15 - 1
            if (f.r.n) return;
            if (!f.r.z) continue :sw .s9770;
            cv(@src());
            lda(f, f.ab(0x00B0, f.r.y));
            eorA(f, romb(0x85D1 + @as(u16, f.r.y)));
            f.r.c = true;
            f.r.sbc(z(f, 0x0C));
            sub9C21(f);
            ldy(f, z(f, 0x27));
            cmpA(f, z(f, 0x17));
            if (f.r.n) continue :sw .s9770;
            cv(@src());
            sub9825(f);
            if (!f.r.c) return;
            continue :sw .s9770;
        },
        .s9770 => {
            cv(@src());
            ldx(f, romb(0x8084 + @as(u16, f.r.y)));
            lda(f, 0);
            zw(f, 0x16, 0);
            continue :sw .s9777;
        },
        .s9777 => {
            cv(@src());
            inx(f);
            lda(f, f.zp(0xD0, f.r.x));
            if (f.r.z or f.r.n) continue :sw .s9797;
            lda(f, f.zp(0xB0, f.r.x));
            if (f.r.n) continue :sw .s9777;
            lda(f, f.zp(0xD0, f.r.x));
            cmpA(f, 0x03);
            if (f.r.z) {
                cv(@src());
                lda(f, 0x0C);
            } else {
                cv(@src());
                lda(f, z(f, 0x16));
                f.r.c = false;
                f.r.adc(0x06);
            }
            zw(f, 0x16, f.r.a);
            cmpA(f, 0x0C);
            if (f.r.n) continue :sw .s9777;
            continue :sw .s9797;
        },
        .s9797 => {
            cv(@src());
            try sub9856(f);
            lda(f, z(f, 0x16));
            f.r.c = false;
            f.r.adc(z(f, 0x15));
            aslA(f);
            tax(f);
            lda(f, romb(0x9575 + @as(u16, f.r.x)));
            sub9BDA(f);
            lda(f, romb(0x9576 + @as(u16, f.r.x)));
            f.r.c = false;
            f.r.adc(z(f, 0x08));
            zw(f, 0x08, f.r.a);
            return;
        },
    }
}

/// Port of sub_97B0 ($97B0-$9806): the 7th-rank / start-row pawn terms, entered with C from the
/// caller (C = 1: the pawn is on the row before promotion). Y = ZP_SIDE. Ends in sub_9BDA.
fn sub97B0(f: anytype) Err!void {
    cv(@src());
    const y: u16 = f.r.y;
    if (f.r.c) {
        cv(@src());
        lda(f, z(f, 0x0A));
        try subDCB5(f);
        if (f.r.z) {
            cv(@src());
            lda(f, 0xFF);
            return sub9BDA(f);
        }
        lda(f, z(f, 0x0A));
        f.r.c = true;
        f.r.sbc(romb(0x8632 + y));
        try subDCB5(f);
        if (f.r.z) {
            cv(@src());
            lda(f, 0xE0);
            return sub9BDA(f);
        }
        cv(@src());
        lda(f, 0x30); // $97EA
    } else {
        cv(@src());
        lda(f, z(f, 0x0A));
        try subDCB5(f);
        if (f.r.z) {
            cv(@src());
            lda(f, 0xA0);
            return sub9BDA(f);
        }
        lda(f, z(f, 0x0A));
        f.r.c = false;
        f.r.adc(romb(0x8632 + y));
        try subDCB5(f);
        if (f.r.z) {
            cv(@src());
            lda(f, 0xC0);
            return sub9BDA(f);
        }
        cv(@src());
        lda(f, 0x14); // $97E6
    }
    // $97EC
    f.r.bit(z(f, 0x3C));
    if (!f.r.n) {
        cv(@src());
        lsrA(f);
    }
    // $97F1 PHA ... PLA: the value is kept in a local (the stack byte below SP is dead)
    var v = f.r.a;
    lda(f, z(f, 0x0A));
    f.r.c = false;
    f.r.adc(romb(0x8632 + y));
    tax(f);
    lda(f, try f.boardSlot(f.r.x));
    if (f.r.z) {
        cv(@src());
        // $97FE PLA; CLC; ADC #$16; PHA
        lda(f, v);
        f.r.c = false;
        f.r.adc(0x16);
        v = f.r.a;
    }
    lda(f, v); // $9803 PLA
    return sub9BDA(f);
}

/// Port of sub_9807 ($9807-$9824): Y = ZP_SIDE; A = $E0 when the opponent's king (slot $8084,Y)
/// stands on files a-e and the opponent's slot next to it is a live queen, else $30; then sub_9BE4.
fn sub9807(f: anytype) void {
    cv(@src());
    ldx(f, romb(0x8084 + @as(u16, f.r.y)));
    lda(f, f.zp(0xB0, f.r.x));
    andA(f, 0x07);
    cmpA(f, 0x05);
    var big = false;
    if (f.r.n) {
        cv(@src());
        lda(f, f.zp(0xD1, f.r.x));
        cmpA(f, 0x05);
        if (f.r.z) {
            cv(@src());
            lda(f, f.zp(0xB1, f.r.x));
            if (!f.r.n) big = true;
        }
    }
    if (big) {
        cv(@src());
        lda(f, 0xE0);
    } else {
        cv(@src());
        lda(f, 0x30);
    }
    sub9BE4(f);
}

/// tools/oracle/interventions.py `_dev010_original_carry` on F's image: the carry sub_9825's
/// unmodified walk would return from X (src/ref/state.zig `dev010Changed`, through F's accessors).
fn dev010Changed(f: anytype, x0: u8, y: u8) bool {
    var x = x0;
    var k: u16 = 0;
    while (k < 256) : (k += 1) {
        const t = f.zp(0xD0, x);
        if (t != 0 and t & 0x80 == 0) {
            const sq = f.zp(0xB0, x);
            if (sq & 0x80 == 0) {
                const q = (z(f, 0x0A) & 7) | romb(@as(u16, 0x85D1) + y);
                const att = romb(@as(u16, 0xEB00) + (q -% sq));
                if (att == 0) return false;
                return romb(@as(u16, 0xEC78) + t) & att != 0;
            }
        }
        x +%= 1;
    }
    return false;
}

/// Port of sub_9825 ($9825-$9855): from the opponent's king slot ($8084,Y) on, the first live man
/// that is not a pawn: C = 1 iff it attacks, by the empty-board delta test, the promotion square of
/// the pawn's file ($0A & 7 | $85D1,Y). The walk runs on past the opponent's slots (DEV-010): with
/// the baseline's DEV010, a White pawn's walk (Y = $10) that reaches X = $30 returns C = 0 ($9854).
fn sub9825(f: anytype) void {
    cv(@src());
    f.observe(.probe_9825, f.r);
    ldx(f, romb(0x8084 + @as(u16, f.r.y)));
    while (true) {
        // $9828
        inx(f);
        // $9829
        if (f.s.opts.dev010 and f.r.y == 0x10 and f.r.x == 0x30) {
            cv(@src());
            f.ivCount(3, dev010Changed(f, f.r.x, f.r.y));
            f.r.c = false;
            return;
        }
        lda(f, f.zp(0xD0, f.r.x));
        if (f.r.z or f.r.n) continue;
        zw(f, 0x0C, f.r.a);
        lda(f, f.zp(0xB0, f.r.x));
        if (f.r.n) continue;
        break;
    }
    cv(@src());
    zw(f, 0x0E, f.r.a);
    lda(f, z(f, 0x0A));
    andA(f, 0x07);
    oraA(f, romb(0x85D1 + @as(u16, f.r.y)));
    f.r.c = true;
    f.r.sbc(z(f, 0x0E));
    tax(f);
    lda(f, romb(0xEB00 + @as(u16, f.r.x)));
    if (!f.r.z) {
        cv(@src());
        zw(f, 0x0E, f.r.a);
        ldx(f, z(f, 0x0C));
        lda(f, romb(0xEC78 + @as(u16, f.r.x)));
        andA(f, z(f, 0x0E));
        if (!f.r.z) {
            cv(@src());
            f.r.c = true;
            return;
        }
    }
    cv(@src());
    f.r.c = false;
}

/// sub_9825 for the unit tests.
pub fn sub9825Test(f: anytype) void {
    sub9825(f);
}

/// Port of sub_9856 ($9856-$9881): the pawn's square $0A steps one forward (kept in $0A) and, when
/// no enemy man stands there, one more (unless that leaves the board's bottom: BMI); a man of the
/// opponent's side found adds 3 to $15, at most 6.
fn sub9856(f: anytype) Err!void {
    cv(@src());
    ldy(f, z(f, 0x27));
    const step = romb(0x8632 + @as(u16, f.r.y));
    lda(f, z(f, 0x0A));
    f.r.c = false;
    f.r.adc(step);
    zw(f, 0x0A, f.r.a);
    tax(f);
    try subC800(f);
    if (f.r.z) {
        cv(@src());
        lda(f, z(f, 0x0A));
        f.r.c = false;
        f.r.adc(step);
        if (f.r.n) return;
        tax(f);
        try subC800(f);
        if (f.r.z) return;
    }
    cv(@src());
    lda(f, z(f, 0x15));
    f.r.c = false;
    f.r.adc(0x03);
    cmpA(f, 0x06);
    if (!f.r.n) {
        cv(@src());
        lda(f, 0x06);
    }
    zw(f, 0x15, f.r.a);
}

/// Port of sub_9882 ($9882-$98A8): A = a square (kept in Y). On the board: an own pawn there adds
/// 9; an enemy man that is not a pawn decrements $0B, and an enemy bishop also adds $11.
fn sub9882(f: anytype) void {
    cv(@src());
    tay(f);
    andA(f, 0x88);
    if (!f.r.z) return;
    lda(f, f.s.ram[0x0108 + @as(u16, f.r.y)]); // on the board
    if (f.r.z) return;
    tax(f);
    andA(f, z(f, 0x27));
    if (!f.r.z) {
        cv(@src());
        lda(f, f.zp(0xD0, f.r.x));
        if (!f.r.z) return;
        lda(f, 0x09);
        return sub9BDA(f);
    }
    cv(@src());
    lda(f, f.zp(0xD0, f.r.x));
    if (f.r.z) return;
    dec(f, 0x0B);
    cmpA(f, 0x04);
    if (!f.r.z) return;
    cv(@src());
    lda(f, 0x11);
    sub9BDA(f);
}

/// Port of IsFriendlyPawn ($98B0-$98C7): C = 1 iff square Y holds a pawn of ZP_SIDE; A = 0 (or
/// Y & $88 off the board), X = the slot read when the square is on the board.
fn isFriendlyPawn(f: anytype) Err!void {
    cv(@src());
    f.r.c = false;
    tya(f);
    andA(f, 0x88);
    if (!f.r.z) return;
    ldx(f, f.s.ram[0x0108 + @as(u16, f.r.y)]); // on the board
    if (f.r.z) return;
    lda(f, f.zp(0xD0, f.r.x));
    if (f.r.z) {
        cv(@src());
        txa(f);
        andA(f, z(f, 0x27));
        if (f.r.z) return;
        f.r.c = true;
    }
    cv(@src());
    lda(f, 0);
}

/// Port of sub_9920 ($9920-$99DC), the king evaluator. DEV-002 at $9996 ($0B28,Y with Y = ZP_PLY)
/// and DEV-003 at $99D5 (the class C switch `fix_king_passed_pawn_branch`: BEQ in place of BMI).
pub fn evalKing(f: anytype) Err!void {
    cv(@src());
    ldx(f, z(f, 0x27));
    lda(f, f.ab(0x0B44, f.r.x));
    if (f.r.n) {
        cv(@src());
        lda(f, f.zp(0xB0, f.r.x));
        lookupKingEndgame(f);
        ldx(f, z(f, 0x27));
        ldy(f, 0x00);
    } else {
        cv(@src());
        zw(f, 0x08, f.r.a);
        lda(f, f.zp(0xB0, f.r.x));
        sub9C1E(f);
        ldy(f, 0xFF);
        aslA(f);
        aslA(f);
        aslA(f);
        aslA(f);
        eorA(f, 0xFF);
    }
    // $9941
    zw(f, 0x09, f.r.a);
    zw(f, 0x08, f.r.y);
    lda(f, z(f, 0x3C));
    if (!f.r.n) {
        cv(@src());
        lda(f, f.zp(0xB0, f.r.x));
        andA(f, 0x70);
        eorA(f, romb(0x85E1 + @as(u16, f.r.x)));
        cmpA(f, 0x20);
        if (!f.r.c) return;
        cv(@src());
        lsrA(f);
        lsrA(f);
        lsrA(f);
        ldy(f, romb(0x8084 + @as(u16, f.r.x)));
        tax(f);
        lda(f, f.ab(0x00D1, f.r.y));
        cmpA(f, 0x05);
        if (f.r.z) {
            cv(@src());
            lda(f, f.ab(0x00B1, f.r.y));
            if (!f.r.n) {
                cv(@src());
                txa(f);
                f.r.c = false;
                f.r.adc(0x0C);
                tax(f);
            }
        }
        lda(f, romb(0x9904 + @as(u16, f.r.x)));
        f.r.c = false;
        f.r.adc(z(f, 0x09));
        zw(f, 0x09, f.r.a);
        lda(f, romb(0x9905 + @as(u16, f.r.x)));
        f.r.adc(z(f, 0x08));
        zw(f, 0x08, f.r.a);
        return;
    }
    // $997C: the endgame
    cv(@src());
    ldy(f, z(f, 0x22));
    lda(f, f.ab(0x0093, f.r.y));
    edge: {
        if (!f.r.z) break :edge;
        lda(f, f.zp(0xB0, f.r.x));
        andA(f, 0x07);
        if (!f.r.z) {
            cmpA(f, 0x07);
            if (!f.r.z) {
                cv(@src());
                lda(f, f.zp(0xB0, f.r.x));
                andA(f, 0x70);
                cmpA(f, romb(0x85E1 + @as(u16, f.r.x)));
                if (!f.r.z) break :edge;
            }
        }
        // $9996
        cv(@src());
        f.observe(.probe_9996, f.r);
        lda(f, f.ab(0x0B28, f.r.y));
        cmpA(f, 0x27);
        if (f.r.c) {
            cv(@src());
            lda(f, 0x21);
        } else {
            cv(@src());
            cmpA(f, 0x23);
            const c = f.r.c;
            lda(f, 0x60);
            if (!c) lda(f, 0x21);
        }
        sub9BE4(f);
    }
    // $99A8
    cv(@src());
    lda(f, f.ab(0x0B28, f.r.x));
    cmpA(f, 0x1E);
    if (!f.r.z) return;
    lda(f, f.s.ram[0x0BBD]);
    if (f.r.z) return;
    andA(f, z(f, 0x27));
    if (!f.r.z) return;
    cv(@src());
    ldy(f, f.zp(0xB0, f.r.x));
    lda(f, 0x60);
    while (true) {
        // $99BC
        cv(@src());
        zw(f, 0x13, f.r.a);
        tya(f);
        f.r.c = false;
        f.r.adc(romb(0x8632 + @as(u16, f.r.x)));
        if (f.r.n) return;
        tay(f);
        lda(f, f.s.ram[0x0BBD]);
        cmpA(f, try f.boardSlot(f.r.y));
        if (f.r.z) break; // $99D7
        lda(f, z(f, 0x13));
        f.r.c = true;
        f.r.sbc(0x20);
        if (!f.r.z) continue;
        // $99D5 BMI $99DC (DEV-003: never taken, A = 0; the fix takes it, as BEQ)
        if (if (f.s.opts.fix_king_passed_pawn_branch) f.r.z else f.r.n) {
            cv(@src());
            return;
        }
        cv(@src());
        break;
    }
    // $99D7
    lda(f, z(f, 0x13));
    sub9BDA(f);
}

/// Port of CountTargetAttacks ($A276-$A2AF) and the distance loop of
/// sub_99EF ($99EF-$9A15). Cache only root-dependent terms. The live pawn,
/// fork and king tests still run at the original points in the search.
fn targets(f: anytype, comptime kind: u8) void {
    const ram = &f.s.ram;
    const side = ram[0x27];
    const slot = f.get(.mslot, f.r.x);
    const square = f.ab(0xB0, slot);
    if (!@import("ref_config").target_cache or square >= 128 or
        (side != 0x10 and side != 0x20) or f.ab(0xD0, slot) != kind)
    {
        countTargetAttacks(f);
        if (kind == 2) knightDistances(f);
        return;
    }
    cv(@src());
    const index = switch (kind) {
        2 => 0,
        4 => 1,
        5 => 2,
        else => unreachable,
    };
    const entry = &f.targets[index][@intFromBool(side == 0x20)][square];
    const four = ram[0x024F + @as(usize, side) ..][0..4].*;
    const key: u32 = @bitCast(four);
    const mask = comptime rom.read(0xEC78 + @as(u16, kind));
    if (!entry.valid or entry.key != key) {
        cv(@src());
        var hits: u8 = 0;
        var sum: u8 = 0;
        for (four) |target| {
            const delta = target -% square; // 6502 SBC, including sentinel targets
            hits += @intFromBool(romb(0xEB00 + @as(u16, delta)) & mask != 0);
            if (kind == 2) {
                const dist = romb(0x8010 + @as(u16, @abs(@as(i8, @bitCast(delta)))));
                hits += @intFromBool(dist == 0);
                sum +%= dist;
            }
        }
        entry.* = .{ .key = key, .valid = true, .hits = hits, .distance = sum };
    }
    ram[0x09] = square;
    ram[0x0A] = mask;
    ram[0x0C] = side + 4;
    ram[0x0E] = entry.hits;
    if (kind == 2) {
        ram[0x08] = square;
        ram[0x0F] = entry.distance;
        f.r.x = 0;
    } else {
        f.r.x = ram[0x22];
        f.r.y = four[3] -% square;
        f.r.c = four[3] >= square;
    }
}

/// Port of sub_99EF ($99F2-$9A15), uncached distance loop.
fn knightDistances(f: anytype) void {
    lda(f, 0);
    zw(f, 0x0F, 0);
    lda(f, z(f, 0x09));
    zw(f, 0x08, f.r.a);
    lda(f, z(f, 0x27));
    zw(f, 0x0C, f.r.a);
    ldx(f, 4);
    while (true) {
        cv(@src());
        ldy(f, z(f, 0x0C));
        lda(f, f.ab(0x024F, f.r.y));
        sub9C1E(f);
        if (f.r.z) {
            cv(@src());
            inc(f, 0x0E);
            // A is unchanged by the INC
        }
        f.r.c = false;
        f.r.adc(z(f, 0x0F));
        zw(f, 0x0F, f.r.a);
        inc(f, 0x0C);
        dex(f);
        if (f.r.z) break;
    }
}

/// Port of sub_99EF ($99EF-$9AD8), the knight evaluator.
pub fn evalKnight(f: anytype) Err!void {
    @setEvalBranchQuota(20000);
    cv(@src());
    targets(f, 2);
    // $9A16-$9A34. Weight attacks by eight before subtracting the
    // distance byte. The sign bit determines the high byte correction.
    f.r.a = z(f, 0x0E) << 3;
    f.r.c = true;
    f.r.sbc(z(f, 0x0F));
    if (f.r.n) {
        cv(@src());
        dex(f);
    }
    zw(f, 0x08, f.r.x);
    f.r.y = z(f, 0x09);
    zw(f, 0x09, f.r.a);
    const file = f.r.y & 7;
    if (file == 0 or file == 7) {
        cv(@src());
        lda(f, 0x1E);
        sub9BE4(f);
    }
    // $9A35
    lda(f, f.s.ram[0x0B38]);
    cmpA(f, 0x25);
    if (f.r.n) {
        cv(@src());
        return;
    }
    cv(@src());
    tya(f);
    try @call(core.pawn_call, subA1D1, .{f});
    lda(f, 0x0A);
    if (f.r.c) {
        cv(@src());
        sub9BDA(f);
        lda(f, 0x28);
    }
    zw(f, 0x13, f.r.a);
    lda(f, z(f, 0x0F));
    zw(f, 0x0C, f.r.a);
    try core.stepAndCheckEnemyPawn(f);
    if (f.r.c) {
        cv(@src());
        lda(f, z(f, 0x13));
        sub9BDA(f);
    }
    // $9A5A
    try sub9BF2(f);
    lda(f, z(f, 0x0F));
    const L = enum { s9A7E, s9A87, s9A89, s9A8C };
    var pc: L = .s9A87;
    cmpA(f, romb(0x860B + @as(u16, f.r.y)));
    if (!f.r.z) {
        cmpA(f, romb(0x860E + @as(u16, f.r.y)));
        if (!f.r.z) {
            pc = .s9A7E;
        } else {
            cv(@src());
            lda(f, f.ab(0x00D1, f.r.y));
            cmpA(f, 0x05);
            if (f.r.z) {
                lda(f, f.ab(0x00B1, f.r.y));
                if (!f.r.n) {
                    cv(@src());
                    subC8EB(f);
                    if (!f.r.z) {
                        cv(@src());
                        lda(f, 0x50);
                        pc = .s9A89;
                    }
                }
            }
        }
    }
    sw: switch (pc) {
        .s9A7E => {
            cv(@src());
            f.r.c = false;
            f.r.adc(0x11);
            andA(f, 0xEE);
            cmpA(f, 0x44);
            if (!f.r.z) continue :sw .s9A8C;
            continue :sw .s9A87;
        },
        .s9A87 => {
            cv(@src());
            lda(f, 0x08);
            continue :sw .s9A89;
        },
        .s9A89 => {
            cv(@src());
            sub9BDA(f);
            continue :sw .s9A8C;
        },
        .s9A8C => {},
    }
    // $9A8C-$9AC9. Preserve the stopping slot and remaining count on
    // an early exit. LDX at $9AC9 replaces X, Z and N but leaves A, Y,
    // C and V visible to the $9ACB observer.
    cv(@src());
    var cursor: u8 = undefined;
    var remaining: u8 = undefined;
    var bonus: u8 = undefined;
    const slot = if (local_knight) &cursor else &f.s.ram[0x0C];
    const left = if (local_knight) &remaining else &f.s.ram[0x0D];
    const count = if (local_knight) &bonus else &f.s.ram[0x0F];
    const square = z(f, 0x0E);
    slot.* = f.r.y ^ 0x31;
    left.* = 5;
    count.* = 0;
    while (left.* != 0) {
        cv(@src());
        const from = f.zp(0xB0, slot.*);
        f.r.a = from;
        if (from < 0x80) {
            zw(f, 0x0B, from);
            f.r.y = f.zp(0xD0, slot.*);
            const mask = romb(0xEC78 + @as(u16, f.r.y)) & 0x38;
            f.r.a = mask;
            if (mask == 0) break;
            cv(@src());
            zw(f, 0x0A, mask);
            const delta = from -% square;
            f.r.v = (from ^ square) & (from ^ delta) & 0x80 != 0;
            f.r.c = from >= square;
            f.r.a = romb(0xEB00 + @as(u16, delta)) & 4;
            if (f.r.a != 0) {
                cv(@src());
                f.r.a = mask;
                f.r.c = mask >= 0x10;
                if (mask != 0x10) {
                    cv(@src());
                    count.* += 1;
                }
                count.* += 1;
            }
        }
        slot.* +%= 1;
        left.* -= 1;
    }
    if (local_knight) {
        zw(f, 0x0C, cursor);
        zw(f, 0x0D, remaining);
        zw(f, 0x0F, bonus);
    }
    // $9AC9
    ldx(f, z(f, 0x0F));
    f.observe(.probe_9ACB, f.r);
    lda(f, romb(0x9AD2 + @as(u16, f.r.x))); // counts 7 to 10 read the code bytes after the table
    sub9BDA(f);
}

/// Port of sub_9AD9 ($9AD9-$9B11), the rook evaluator.
pub fn evalRook(f: anytype) Err!void {
    cv(@src());
    lda(f, 0);
    zw(f, 0x08, 0);
    lda(f, f.get(.mslot, f.r.x));
    tax(f);
    lda(f, f.zp(0xB0, f.r.x));
    andA(f, 0x07);
    oraA(f, z(f, 0x27));
    tay(f);
    lda(f, f.ab(0x0B45, f.r.y));
    zw(f, 0x09, f.r.a);
    lda(f, f.zp(0xB0, f.r.x));
    andA(f, 0x70);
    ldy(f, z(f, 0x27));
    ldx(f, 0x95);
    cmpA(f, romb(0x85D9 + @as(u16, f.r.y)));
    if (!f.r.z) {
        cmpA(f, romb(0x85D1 + @as(u16, f.r.y)));
        if (!f.r.z) return;
        cv(@src());
        ldx(f, 0x63);
    }
    // $9B00
    cv(@src());
    f.r.bit(z(f, 0x3C));
    if (f.r.v) return;
    cv(@src());
    txa(f);
    ldx(f, f.s.ram[0x0B38]);
    f.r.cmp(f.r.x, 0x27);
    if (f.r.n) {
        cv(@src());
        lsrA(f);
        lsrA(f);
    }
    sub9BDA(f);
}

/// Port of sub_9B12 ($9B12-$9B7C), the bishop evaluator; ends in sub_9BF2.
pub fn evalBishop(f: anytype) Err!void {
    cv(@src());
    targets(f, 4);
    ldx(f, 0);
    zw(f, 0x13, 0);
    zw(f, 0x0F, 0);
    inx(f);
    zw(f, 0x14, f.r.x);
    lda(f, z(f, 0x27));
    eorA(f, 0x30);
    zw(f, 0x0C, f.r.a);
    lda(f, 0x04);
    zw(f, 0x0D, 0x04);
    lda(f, 0x10);
    zw(f, 0x0A, 0x10);
    while (true) {
        // $9B2C
        cv(@src());
        ldx(f, z(f, 0x0C));
        lda(f, f.zp(0xB0, f.r.x));
        if (!f.r.n) {
            zw(f, 0x08, f.r.a);
            ldy(f, f.zp(0xD0, f.r.x));
            lda(f, romb(0xEC78 + @as(u16, f.r.y)));
            andA(f, 0x2A);
            if (f.r.z) break; // $9B66
            cv(@src());
            subA2A0(f);
            if (!f.r.z) {
                cv(@src());
                dec(f, 0x14);
                if (f.r.n) {
                    cv(@src());
                    lda(f, 0x24);
                    zw(f, 0x13, 0x24);
                }
                // $9B4A
                lda(f, romb(0xEC00 + @as(u16, f.r.y)));
                if (f.r.n) {
                    cv(@src());
                    eorA(f, 0xFF);
                    f.r.c = false;
                    f.r.adc(0x01);
                }
                cmpA(f, z(f, 0x0F));
                zw(f, 0x0F, f.r.a);
                if (f.r.z) {
                    cv(@src());
                    lda(f, 0x5C);
                    zw(f, 0x13, 0x5C);
                    break;
                }
            }
        }
        // $9B60
        inc(f, 0x0C);
        dec(f, 0x0D);
        if (f.r.z) break;
    }
    // $9B66
    lda(f, z(f, 0x09));
    zw(f, 0x0F, f.r.a);
    lda(f, z(f, 0x0E));
    aslA(f);
    aslA(f);
    aslA(f);
    zw(f, 0x09, f.r.a);
    lda(f, 0);
    zw(f, 0x08, 0);
    lda(f, z(f, 0x13));
    sub9BDA(f);
    return sub9BF2(f);
}

/// Port of sub_9B8C ($9B8C-$9BD9), the queen evaluator ($9BC3 reads $9B7C + X; index 16 reads the
/// opcode byte at $9B8C).
pub fn evalQueen(f: anytype) Err!void {
    cv(@src());
    targets(f, 5);
    zw(f, 0x0E, f.r.asl(z(f, 0x0E)));
    lda(f, z(f, 0x27));
    eorA(f, 0x30);
    tax(f);
    lda(f, f.zp(0xB0, f.r.x));
    zw(f, 0x08, f.r.a);
    subA2A0(f);
    zw(f, 0x0E, f.r.asl(z(f, 0x0E)));
    lda(f, z(f, 0x09));
    sub9C1E(f);
    cmpA(f, 0x03);
    var hi: u8 = 0;
    if (f.r.n) {
        cv(@src());
        tax(f);
        ldy(f, z(f, 0x27));
        lda(f, f.ab(0x0B2A, f.r.y));
        if (!f.r.n) {
            cv(@src());
            inx(f);
            inx(f);
        }
        f.r.bit(z(f, 0x3C));
        if (f.r.n) {
            cv(@src());
            inx(f);
            inx(f);
            inx(f);
            inx(f);
        }
        lda(f, z(f, 0x22));
        lsrA(f);
        if (!f.r.c) {
            cv(@src());
            txa(f);
            f.r.adc(0x08); // C = 0 from the LSR
            tax(f);
        }
        // $9BC3
        f.observe(.probe_9BC3, f.r);
        lda(f, romb(0x9B7C + @as(u16, f.r.x)));
        f.r.c = false;
        f.r.adc(z(f, 0x0E));
        zw(f, 0x0E, f.r.a);
        if (f.r.c) {
            cv(@src());
            ldx(f, 0x01);
            hi = 1;
        }
    }
    if (hi == 0) {
        cv(@src());
        ldx(f, 0x00);
    }
    // $9BD3
    lda(f, z(f, 0x0E));
    zw(f, 0x09, f.r.a);
    zw(f, 0x08, f.r.x);
}

/// Port of sub_9BF2 ($9BF2-$9C1D): the knight's and bishop's back-rank term for square $0F; its
/// halving tests BIT $20 (ZP_MAX_PLY), where sibling code tests $3C (Architecture Review §10 item 6).
fn sub9BF2(f: anytype) Err!void {
    cv(@src());
    ldy(f, z(f, 0x27));
    lda(f, z(f, 0x0F));
    cmpA(f, romb(0x8615 + @as(u16, f.r.y)));
    if (f.r.z) {
        cv(@src());
        try squareChain(f, c70b);
        if (!f.r.z) return;
        try squareChain(f, c742);
        if (f.r.z) {
            cv(@src());
            lda(f, 0xA9);
        } else {
            cv(@src());
            lda(f, 0x18);
        }
    } else {
        cv(@src());
        cmpA(f, romb(0x8614 + @as(u16, f.r.y)));
        if (!f.r.z) return;
        try squareChain(f, c6ed);
        if (!f.r.z) return;
        cv(@src());
        lda(f, 0xA9);
    }
    // $9C15
    f.r.bit(z(f, 0x20));
    if (!f.r.n) {
        cv(@src());
        sub9BE4(f);
        return;
    }
    cv(@src());
    lsrA(f);
    sub9BE4(f);
}
