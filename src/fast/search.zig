//! HAND-WRITTEN. The fast engine F's search driver, ported from the ROM: Search ($8657-$8873),
//! StoreKiller ($8874), NegateScore ($8899), CompareScore ($88AD), SavePVLine ($8FC5-$90CC),
//! RecordRootMove ($90CD-$913C), AllocPVNode ($913D-$9176), and the repetition hash UpdateRepHash
//! ($A8D9-$A913), sub_A914 ($A914-$A96B) and HashPiece ($A896-$A8D8) (docs/arch/30-search-root.md).
//!
//! Search uses a loop over plies with native unsigned scores. The less
//! frequent PV and history routines still reproduce the ROM's register state.
//!
//! The stack: every JSR Search makes writes its return address where the original's JSR does
//! (`call`: the two bytes below the stack pointer at the tree's entry), so a square test that
//! reads them (core.zig `inTreeStack`) reads what R reads.

const std = @import("std");
const core = @import("core.zig");
const mg = @import("movegen.zig");
const ev = @import("eval.zig");
const rom = @import("../rom.zig");

const Err = core.Err;

/// core.cv for this file (row 0 of core.cov_files).
inline fn cv(comptime src: std.builtin.SourceLocation) void {
    comptime std.debug.assert(std.mem.endsWith(u8, core.cov_files[0], "search.zig"));
    if (core.coverage) core.cov_hits[0][src.line] = true;
}

/// The return address a JSR at `jsr` pushes (`jsr + 2`, high byte first), written where the
/// original's JSR from Search writes it.
inline fn call(stack: anytype, comptime jsr: u16) void {
    const ret = jsr + 2;
    if (@import("ref_config").local_stack) {
        // The two bytes are adjacent and no observer runs between stores.
        std.mem.writeInt(u16, stack, ret, .little);
    } else {
        stack.s.ram[stack.tree_top] = @truncate(ret >> 8);
        stack.s.ram[stack.tree_top - 1] = @truncate(ret);
    }
}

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

/// `CPX m` / `CPY m` / `CMP m`.
inline fn cmp(f: anytype, reg: u8, m: u8) void {
    f.r.cmp(reg, m);
}

/// Port of Search ($8657-$8873). The explicit ply is also the index used
/// by the move generator. A cutoff retreats directly to the parent's move.
pub fn search(f: anytype) Err!void {
    @setEvalBranchQuota(100000);
    const ram = &f.s.ram;
    // Search is iterative. Every JSR here uses the same pair of stack
    // bytes, including searches entered from PreScanRoot with a lower SP.
    const stack = if (@import("ref_config").local_stack) ram[f.tree_top - 1 ..][0..2] else f;
    const mate = ram[0x1A];
    // DEV-025, decision 21. Only iterations 19..31 use the extended frame.
    if (mate == 0) ram[0x20] = if (@TypeOf(f.*).extended) ram[0x21] + 1 else @min(f.r.a, 19);
    f.set(.rem, 0, ram[0x21] +% 1);
    ram[0x25] = ram[0x24];
    var ply: u8 = 0;

    const Stage = enum { enter, generate, retreat, restore, unmake };
    node: switch (Stage.enter) {
        .enter => {
            cv(@src());
            ply += 1;
            f.r.x = ply;
            ram[0x22] = ply;
            f.set(.flags, ply, 0);
            f.set(.pvlen, ply, 0);
            call(stack, 0x8679);
            core.flipSide(f);
            // Negative remaining depth denotes quiescence. The ROM decrements
            // an unsigned byte and adds the ply back in check.
            const remaining = f.get(.rem, ply - 1) -% 1;
            f.set(.rem, ply, remaining);
            call(stack, 0x8684);
            try mg.isSideInCheck(f);
            if (f.r.c) {
                cv(@src());
                f.set(.rem, ply, remaining +% 1);
                f.set(.flags, ply, 5);
            } else if (mate != 0 and (mate -% ply) & 0x80 != 0) {
                cv(@src());
                f.set(.best_h, ply, 0x80);
                ram[0x23] = 0;
                f.r.c = mate >= ply;
                continue :node .retreat;
            } else if (remaining < 0x80) {
                cv(@src());
                f.set(.flags, ply, 4);
            }

            // $86A8: inherit the grandparent's bound. In quiescence the
            // static score can already improve it or cut off the node.
            const bound = score(f, @as(i16, ply) - 2);
            const full = f.get(.flags, ply) & 4 != 0;
            if (full or bound >= score(f, ply)) putScore(f, ply, bound);
            if (!full) {
                cv(@src());
                const limit = negateScore(f, ply);
                f.r.y = ply - 1;
                if (score(f, ply - 1) >= limit) {
                    cv(@src());
                    f.r.c = true;
                    ram[0x23] = 0;
                    continue :node .retreat;
                }
            }
            // $86E4: only the restricted captures at the ply ceiling unless
            // both this ply and the same side's preceding ply are full.
            const restricted = (ply -% ram[0x20]) & 0x80 == 0 and
                f.get(.flags, @as(i16, ply) - 2) & f.get(.flags, ply) & 4 == 0;
            f.set(.phase, ply, if (restricted) 15 else 0);
            continue :node .generate;
        },
        .generate => {
            cv(@src());
            call(stack, 0x86F8);
            try mg.nextMove(f);
            const phase = f.get(.phase, ply);
            const flags = f.get(.flags, ply);
            if (phase >= 0x80) {
                cv(@src());
                f.r.y = phase;
                // $87D8: no legal move in a full-width node.
                if ((flags & 6) == 4) {
                    cv(@src());
                    f.r.c = flags & 1 != 0;
                    f.set(.best_l, ply, 0);
                    f.set(.best_h, ply, if (f.r.c) ply else 0x80);
                }
                continue :node .retreat;
            }
            if (duplicate(f, ply, flags, phase)) continue :node .generate;
            call(stack, 0x874A);
            try mg.makeMove(f);
            call(stack, 0x874D);
            try mg.isOwnKingInCheck(f);
            if (f.r.c or (f.s.opts.root_filter and ply == 1 and ram[0x21] == 0 and
                f.s.rootExcluded(f.get(.from, 1), f.get(.to, 1))))
            {
                cv(@src());
                f.r.c = true;
                call(stack, 0x8752);
                try mg.unmakeMove(f);
                continue :node .generate;
            }
            // $875A: the observer and stop test see the move before bit 1.
            lda(f, f.get(.flags, ply));
            try f.onMake(f.r);
            f.set(.flags, ply, f.r.a | 2);
            if (f.get(.rem, ply) < 0x80 and try repeated(f, stack, ply)) {
                cv(@src());
                f.set(.pvlen, ply + 1, 0);
                putScore(f, ply + 1, 0x8000);
                continue :node .unmake;
            }
            call(stack, 0x87C7);
            try ev.evalMoveDelta(f);
            f.r.c = ply >= ram[0x20];
            if (!f.r.c) continue :node .enter;
            cv(@src());
            f.set(.pvlen, ply + 1, 0);
            continue :node .restore;
        },
        .retreat => {
            cv(@src());
            call(stack, 0x87EE);
            core.flipSide(f);
            ply -= 1;
            ram[0x22] = ply;
            ldx(f, ply);
            if (ply == 0) return;
            continue :node .restore;
        },
        .restore => {
            cv(@src());
            const slot = f.get(.mslot, ply);
            f.abw(0x0AE3, slot, f.get(.save_h, ply));
            f.abw(0x0B03, slot, f.get(.save_l, ply));
            continue :node .unmake;
        },
        .unmake => {
            cv(@src());
            call(stack, 0x8805);
            try mg.unmakeMove(f);
            const value = negateScore(f, ply + 1);
            f.r.y = ply;
            if (ply == 1) {
                cv(@src());
                call(stack, 0x8813);
                try recordRootMove(f);
            }
            if (score(f, ply) >= value) continue :node .generate;
            putScore(f, ply, value);
            const limit = negateScore(f, ply - 1);
            f.r.y = ply;
            if (value < limit) {
                cv(@src());
                call(stack, 0x8831);
                try savePVLine(f);
                continue :node .generate;
            }
            // $8837: beta cutoff. The fail-high observer sees A as left by
            // the capture/special-move test or StoreKiller.
            // The last JSR at a fail high is CompareScore unless StoreKiller
            // runs. Its return address is visible at $01BD/$01BE.
            call(stack, 0x882C);
            lda(f, f.get(.capt, ply));
            if (f.r.z) {
                lda(f, f.get(.from, ply));
                if (!f.r.n) {
                    cv(@src());
                    call(stack, 0x883F);
                    storeKiller(f);
                }
            }
            cmp(f, ply, 1);
            if (ply != 1) continue :node .retreat;

            // $8846: widen beta and retry this root move.
            cv(@src());
            f.observe(.fail_high, f.r);
            ram[0x0800] = f.get(.from, 1);
            ram[0x0801] = f.get(.to, 1);
            f.set(.pvlen, 1, 1);
            ram[0x0802] = 0;
            ram[0x0803] = 0;
            ram[0x25] +%= 1;
            f.set(.best_h, 0, 1);
            putScore(f, 1, value -% 1);
            continue :node .generate;
        },
    }
}

/// Port of Search ($8702-$8749). A PV or killer phase must be allowed to
/// emit its own move, with the original priority for the first killer.
inline fn duplicate(f: anytype, ply: u8, flags: u8, phase: u8) bool {
    const from = f.get(.from, ply);
    const to = f.get(.to, ply);
    if (flags & 8 != 0) {
        cv(@src());
        if (phase < 2) return false;
        if (from == f.ab(0x0219, ply) and to == f.ab(0x0221, ply)) return true;
    }
    if (flags & 0x10 != 0) {
        cv(@src());
        if (phase == 9) return false;
        if (from == f.get(.k1f, ply) and to == f.get(.k1t, ply)) return true;
    }
    return flags & 0x20 != 0 and phase != 10 and
        from == f.get(.k2f, ply) and to == f.get(.k2t, ply);
}

/// Port of Search ($8763-$87C6). The first three plies consult game
/// history. Deeper plies check the last four moves for an oscillation.
inline fn repeated(f: anytype, stack: anytype, ply: u8) Err!bool {
    const ram = &f.s.ram;
    if (ply >= 4) {
        cv(@src());
        return f.get(.to, ply) == f.get(.from, ply - 2) and
            f.get(.from, ply) == f.get(.to, ply - 2) and
            f.get(.from, ply - 1) == f.get(.to, ply - 3) and
            f.get(.to, ply - 1) == f.get(.from, ply - 3) and
            f.get(.capt, ply - 3) == 0 and f.get(.capt, ply - 2) == 0;
    }
    if (ply != 1 and (ram[0x3C] & 0x80 == 0 or ram[0x0B37] == 0)) return false;
    const flags = f.get(.flags, ply);
    if (f.get(.flags, ply - 1) & 0x40 != 0 or f.get(.capt, ply) != 0 or
        try f.absRd(0x00D0, f.get(.mslot, ply)) == 0 or f.get(.from, ply) >= 0x80)
    {
        cv(@src());
        f.set(.flags, ply, flags | 0x40);
        return false;
    }
    cv(@src());
    f.set(.flags, ply, flags & 0xBF);
    call(stack, 0x8797);
    try updateRepHash(f);
    return f.r.z;
}

/// Port of CompareScore ($88AD-$88B9). The ROM orders these values unsigned.
inline fn score(f: anytype, ply: i16) u16 {
    return (@as(u16, f.get(.best_h, ply)) << 8) | f.get(.best_l, ply);
}

/// Port of Search ($881B-$8824), also used for inherited bounds.
inline fn putScore(f: anytype, ply: i16, value: u16) void {
    f.set(.best_h, ply, @truncate(value >> 8));
    f.set(.best_l, ply, @truncate(value));
}

/// Port of NegateScore ($8899-$88AC). The 16-bit two's complement wraps
/// at zero. RecordRootMove and later probes also see the scratch bytes.
inline fn negateScore(f: anytype, ply: u8) u16 {
    const value = 0 -% score(f, ply);
    f.s.ram[8] = @truncate(value >> 8);
    f.s.ram[9] = @truncate(value);
    return value;
}

/// Port of StoreKiller ($8874-$8898): X = ply. Unless the move equals killer 1, killer 1 moves to
/// killer 2 and the move becomes killer 1.
fn storeKiller(f: anytype) void {
    cv(@src());
    const x = f.r.x;
    lda(f, f.get(.from, x));
    cmp(f, f.r.a, f.get(.k1f, x));
    if (f.r.z) {
        cv(@src());
        lda(f, f.get(.to, x));
        cmp(f, f.r.a, f.get(.k1t, x));
        if (f.r.z) {
            cv(@src());
            return;
        }
    }
    lda(f, f.get(.k1f, x));
    f.set(.k2f, x, f.r.a);
    lda(f, f.get(.k1t, x));
    f.set(.k2t, x, f.r.a);
    lda(f, f.get(.from, x));
    f.set(.k1f, x, f.r.a);
    lda(f, f.get(.to, x));
    f.set(.k1t, x, f.r.a);
}

const P = enum { b8FC5, b8FE3, b8FE6, b8FFA, b8FFB, b9028, b9030, b9055, b906E, b907E, b9084, b908B, b9097, b90B3, b90CA };

/// Port of SavePVLine ($8FC5-$90CC): X = ply. Copies the improved PV up the triangular table
/// ($0800, plies 1 to 7) and, at ply 1, rotates the root move to the front of the root order,
/// keeps the score bytes ($0230, $0B2A + side) and makes the early-stop tests ($9055-$908A).
/// Returns with X = ZP_PLY.
fn savePVLine(f: anytype) Err!void {
    @setEvalBranchQuota(100000);
    const ram = &f.s.ram;
    var pc: P = .b8FC5;
    while (true) switch (pc) {
        .b8FC5 => {
            cv(@src());
            // $8FC5 CPX #8 / BCS $902D (JMP $90CA); CPX #1 / BNE $8FFB; LDA $21 / BNE $8FFA
            cmp(f, f.r.x, 0x08);
            if (f.r.c) {
                cv(@src());
                pc = .b90CA;
                continue;
            }
            cmp(f, f.r.x, 0x01);
            if (!f.r.z) {
                cv(@src());
                pc = .b8FFB;
                continue;
            }
            lda(f, ram[0x21]);
            if (!f.r.z) {
                cv(@src());
                pc = .b8FFA;
                continue;
            }
            // the pre-scan's peak: $8FD1 LDA $09F6 / CMP $0230 / BCC $8FE3 / BNE $8FE6;
            // LDA $0A0C / CMP $022F / BCS $8FE6
            lda(f, f.rd(0x09F6));
            cmp(f, f.r.a, ram[0x0230]);
            if (!f.r.c) {
                cv(@src());
                pc = .b8FE3;
                continue;
            }
            if (!f.r.z) {
                cv(@src());
                pc = .b8FE6;
                continue;
            }
            lda(f, f.rd(0x0A0C));
            cmp(f, f.r.a, ram[0x022F]);
            if (f.r.c) {
                cv(@src());
                pc = .b8FE6;
                continue;
            }
            pc = .b8FE3;
        },
        .b8FE3 => {
            cv(@src());
            pc = .b9097;
        },
        .b8FE6 => {
            cv(@src());
            // $8FE6 ($0230, $022F) = ($09F6, $0A0C) + 1
            lda(f, f.rd(0x09F6));
            ram[0x0230] = f.r.a;
            lda(f, f.rd(0x0A0C));
            ram[0x022F] = f.r.a;
            ram[0x022F] +%= 1;
            f.r.zn(ram[0x022F]);
            if (f.r.z) {
                cv(@src());
                ram[0x0230] +%= 1;
                f.r.zn(ram[0x0230]);
            }
            pc = .b8FFA;
        },
        .b8FFA => {
            cv(@src());
            pc = .b8FFB; // $8FFA SEI (no-op)
        },
        .b8FFB => {
            cv(@src());
            const x = f.r.x;
            // $8FFB LDY $8FBD,X; the move at the head of this ply's line
            ldy(f, rom.read(0x8FBD + @as(u16, x)));
            lda(f, f.get(.from, x));
            f.abw(0x0800, f.r.y, f.r.a);
            lda(f, f.get(.to, x));
            f.abw(0x0801, f.r.y, f.r.a);
            // $9008 LDA $0201,X / STA $0200,X / INC $0200,X / ASL A / BEQ $9028
            lda(f, f.get(.pvlen, @as(i16, x) + 1));
            f.set(.pvlen, x, f.r.a);
            f.set(.pvlen, x, f.get(.pvlen, x) +% 1);
            f.r.a = f.r.asl(f.r.a);
            if (f.r.z) {
                cv(@src());
                pc = .b9028;
                continue;
            }
            // $9014 STA $08; TYA / LDY $8FBE,X / TAX; copy 2 * length bytes
            ram[0x08] = f.r.a;
            lda(f, f.r.y);
            ldy(f, rom.read(0x8FBE + @as(u16, x)));
            ldx(f, f.r.a);
            while (true) {
                cv(@src());
                // $901B LDA $0800,Y / STA $0802,X / INX / INY / DEC $08 / BNE $901B
                lda(f, f.ab(0x0800, f.r.y));
                f.abw(0x0802, f.r.x, f.r.a);
                f.r.x +%= 1;
                f.r.y +%= 1;
                ram[0x08] -%= 1;
                f.r.zn(ram[0x08]);
                if (f.r.z) break;
            }
            // $9027 TXA
            lda(f, f.r.x);
            pc = .b9028;
        },
        .b9028 => {
            cv(@src());
            // $9028 LDY $22 / DEY / BEQ $9030; JMP $90CA
            f.r.y = ram[0x22] -% 1;
            f.r.zn(f.r.y);
            if (f.r.z) {
                cv(@src());
                pc = .b9030;
                continue;
            }
            pc = .b90CA;
        },
        .b9030 => {
            cv(@src());
            // $9030 CLI / TAX / TYA / STA $0802,X / STA $0803,X (the line's end)
            ldx(f, f.r.a);
            lda(f, f.r.y);
            f.abw(0x0802, f.r.x, f.r.a);
            f.abw(0x0803, f.r.x, f.r.a);
            // $9039 JSR GetRootMoveIdx; TXA / BEQ $9055
            core.getRootMoveIdx(f);
            lda(f, f.r.x);
            if (f.r.z) {
                cv(@src());
                pc = .b9055;
                continue;
            }
            // $903F LDA $21 / BEQ $9049; LDA $3A / AND #$DF / STA $3A (not an easy move)
            lda(f, ram[0x21]);
            if (!f.r.z) {
                cv(@src());
                lda(f, ram[0x3A] & 0xDF);
                ram[0x3A] = f.r.a;
            }
            // $9049 rotate the root move to the front of RAM_ROOT_ORDER
            while (true) {
                cv(@src());
                lda(f, f.ab(0x0B6E, f.r.x));
                f.abw(0x0B6F, f.r.x, f.r.a);
                f.r.x -%= 1;
                f.r.zn(f.r.x);
                if (f.r.z) break;
            }
            f.wr(0x0B6F, f.r.y);
            pc = .b9055;
        },
        .b9055 => {
            cv(@src());
            // $9055 BIT $3C / BPL $906E; LDA $09F6 / CMP #$85 / BCC $906E; LDA $21 / CMP #4 /
            // BMI $906E / BNE $9084; LDA $BD / CMP #2 / BMI $9084
            f.r.bit(ram[0x3C]);
            if (!f.r.n) {
                cv(@src());
                pc = .b906E;
                continue;
            }
            lda(f, f.rd(0x09F6));
            cmp(f, f.r.a, 0x85);
            if (!f.r.c) {
                cv(@src());
                pc = .b906E;
                continue;
            }
            lda(f, ram[0x21]);
            cmp(f, f.r.a, 0x04);
            if (f.r.n) {
                cv(@src());
                pc = .b906E;
                continue;
            }
            if (!f.r.z) {
                cv(@src());
                pc = .b9084;
                continue;
            }
            lda(f, ram[0xBD]);
            cmp(f, f.r.a, 0x02);
            if (f.r.n) {
                cv(@src());
                pc = .b9084;
                continue;
            }
            pc = .b906E;
        },
        .b906E => {
            cv(@src());
            // $906E LDA $21 / BEQ $908B; CMP #2 / BMI $9097 / BNE $907E; LDA $BD / CMP #2 / BPL $9097
            lda(f, ram[0x21]);
            if (f.r.z) {
                cv(@src());
                pc = .b908B;
                continue;
            }
            cmp(f, f.r.a, 0x02);
            if (f.r.n) {
                cv(@src());
                pc = .b9097;
                continue;
            }
            if (!f.r.z) {
                cv(@src());
                pc = .b907E;
                continue;
            }
            lda(f, ram[0xBD]);
            cmp(f, f.r.a, 0x02);
            if (!f.r.n) {
                cv(@src());
                pc = .b9097;
                continue;
            }
            pc = .b907E;
        },
        .b907E => {
            cv(@src());
            // $907E LDA $3A / AND #$20 / BEQ $9097 (no easy move)
            lda(f, ram[0x3A] & 0x20);
            if (f.r.z) {
                cv(@src());
                pc = .b9097;
                continue;
            }
            pc = .b9084;
        },
        .b9084 => {
            cv(@src());
            // $9084 LDA $1A / BNE $908B; JSR sub_8291 (stop, unless level 7 or iteration 1)
            lda(f, ram[0x1A]);
            if (f.r.z) {
                cv(@src());
                try core.sub8291(f);
            }
            pc = .b908B;
        },
        .b908B => {
            cv(@src());
            // $908B LDA $0B6F,X / TAX / INC $0354,X / BNE $9097; INC $0306,X
            ldx(f, f.ab(0x0B6F, f.r.x));
            const lo = f.ab(0x0354, f.r.x) +% 1;
            f.abw(0x0354, f.r.x, lo);
            f.r.zn(lo);
            if (f.r.z) {
                cv(@src());
                const hi = f.ab(0x0306, f.r.x) +% 1;
                f.abw(0x0306, f.r.x, hi);
                f.r.zn(hi);
            }
            pc = .b9097;
        },
        .b9097 => {
            cv(@src());
            // $9097 LDA $21 / BEQ $90B3
            lda(f, ram[0x21]);
            if (f.r.z) {
                cv(@src());
                pc = .b90B3;
                continue;
            }
            // $909B the root score's high byte for both sides: $0230, $0B2A + side and its negation
            lda(f, f.rd(0x09F6));
            ram[0x0230] = f.r.a;
            ldy(f, ram[0x27]);
            f.abw(0x0B2A, f.r.y, f.r.a);
            ldx(f, rom.read(0x8084 + @as(u16, f.r.y)));
            f.r.a ^= 0xFF;
            f.r.c = false;
            f.r.adc(0x01);
            f.abw(0x0B2A, f.r.x, f.r.a);
            if (!f.r.z) {
                cv(@src());
                pc = .b90CA;
                continue;
            }
            pc = .b90B3;
        },
        .b90B3 => {
            cv(@src());
            // $90B3 LDA $20 / CMP #6 / BCC $90CA; root alpha := ($0230, $022F) - $12
            lda(f, ram[0x20]);
            cmp(f, f.r.a, 0x06);
            if (!f.r.c) {
                cv(@src());
                pc = .b90CA;
                continue;
            }
            lda(f, ram[0x022F]);
            f.r.c = true;
            f.r.sbc(0x12);
            f.wr(0x0A0C, f.r.a);
            lda(f, ram[0x0230]);
            f.r.sbc(0x00);
            f.wr(0x09F6, f.r.a);
            pc = .b90CA;
        },
        .b90CA => {
            cv(@src());
            ldx(f, ram[0x22]);
            return;
        },
    };
}

/// Port of RecordRootMove ($90CD-$913C): at ply 1 after each root move (X = 1, Y = 1). In the
/// pre-scan it appends the root move and its score ($08, $09) to the root list (up to $4E moves);
/// on every iteration it rebuilds the move's continuation chain from the plies' leftovers ($9102
/// walk) and the triangular PV ($911B). Returns with X = 1, Y as at entry.
pub fn recordRootMove(f: anytype) Err!void {
    @setEvalBranchQuota(100000);
    const ram = &f.s.ram;
    // $90CD LDA $21 / BNE $90F4
    lda(f, ram[0x21]);
    if (f.r.z) {
        cv(@src());
        // $90D1 LDX $24 / CPX #$4E / BEQ $90F2
        ldx(f, ram[0x24]);
        cmp(f, f.r.x, 0x4E);
        if (!f.r.z) {
            cv(@src());
            const x = f.r.x;
            ram[0x24] +%= 1;
            lda(f, f.get(.from, 1));
            f.abw(0x0838, x, f.r.a);
            lda(f, f.get(.to, 1));
            f.abw(0x08B0, x, f.r.a);
            lda(f, ram[0x08]);
            f.abw(0x0306, x, f.r.a);
            lda(f, ram[0x09]);
            f.abw(0x0354, x, f.r.a);
            lda(f, 0);
            f.abw(0x0928, x, 0);
        }
        // $90F2 LDX #1
        ldx(f, 0x01);
    }
    // $90F4 STY $0A / STX $0B; JSR GetRootMoveIdx; STY $11; LDA $0928,Y / STA $0E
    ram[0x0A] = f.r.y;
    ram[0x0B] = f.r.x;
    core.getRootMoveIdx(f);
    ram[0x11] = f.r.y;
    lda(f, f.ab(0x0928, f.r.y));
    ram[0x0E] = f.r.a;
    // the walk ($9102): plies $0B + 1 on, while a legal move was made there and its generator
    // was not exhausted
    while (true) {
        cv(@src());
        ldx(f, ram[0x0B]);
        const x = f.r.x;
        lda(f, f.get(.phase, x +% 1));
        if (f.r.n) {
            cv(@src());
            pvTail(f);
            break;
        }
        // $9108 LDA $40,X / AND #2 / BEQ $9138
        lda(f, f.get(.flags, x +% 1) & 0x02);
        if (f.r.z) {
            cv(@src());
            break;
        }
        // $910E the move last tried at that ply
        lda(f, f.get(.from, x +% 1));
        ram[0x0F] = f.r.a;
        lda(f, f.get(.to, x +% 1));
        ram[0x10] = f.r.a;
        allocPVNode(f);
        // $9119 BNE $9102: AllocPVNode ends with INC $0B, so Z is clear unless $0B wrapped to 0,
        // when the original falls into $911B with the X AllocPVNode left
        if (f.r.z) {
            cv(@src());
            pvTail(f);
            break;
        }
    }
    // $9138 LDX #1 / LDY $0A
    ldx(f, 0x01);
    ldy(f, ram[0x0A]);
}

/// $911B-$9136 (RecordRootMove): the triangular PV's moves of ply X + 1 (`$0201,X` of them, from
/// `$0800 + $8FBE,X`), each through AllocPVNode.
fn pvTail(f: anytype) void {
    cv(@src());
    const ram = &f.s.ram;
    const x = f.r.x;
    // $911B LDA $0201,X / BEQ $9138; STA $0D; LDY $8FBE,X
    lda(f, f.get(.pvlen, @as(i16, x) + 1));
    if (f.r.z) {
        cv(@src());
        return;
    }
    ram[0x0D] = f.r.a;
    ldy(f, rom.read(0x8FBE + @as(u16, x)));
    while (true) {
        cv(@src());
        lda(f, f.ab(0x0800, f.r.y));
        ram[0x0F] = f.r.a;
        f.r.y +%= 1;
        lda(f, f.ab(0x0800, f.r.y));
        ram[0x10] = f.r.a;
        f.r.y +%= 1;
        f.r.zn(f.r.y);
        allocPVNode(f);
        ram[0x0D] -%= 1;
        f.r.zn(ram[0x0D]);
        if (f.r.z) return;
    }
}

/// Port of AllocPVNode ($913D-$9176): while $0B < 7 and the pool has room, stores the move ($0F,
/// $10) in the next node of the chain ($0E: the next node, 0 for a new one from ZP_PV_FREE) after
/// node $11; always ends with INC $0B.
fn allocPVNode(f: anytype) void {
    cv(@src());
    const ram = &f.s.ram;
    // $913D LDA $0B / CMP #7 / BCS $9174
    lda(f, ram[0x0B]);
    cmp(f, f.r.a, 0x07);
    if (!f.r.c) {
        cv(@src());
        // $9143 LDX $0E / BNE $9156; LDX $26 / CPX #$78 / BEQ $9174; STX $0E / INC $26 /
        // LDA #0 / STA $0928,X
        ldx(f, ram[0x0E]);
        var room = true;
        if (f.r.z) {
            cv(@src());
            ldx(f, ram[0x26]);
            cmp(f, f.r.x, 0x78);
            if (f.r.z) {
                cv(@src());
                room = false;
            } else {
                cv(@src());
                ram[0x0E] = f.r.x;
                ram[0x26] +%= 1;
                lda(f, 0);
                f.abw(0x0928, f.r.x, 0);
            }
        }
        if (room) {
            cv(@src());
            // $9156 store the move; link it after node $11; $0E := its old successor; cut the chain
            lda(f, ram[0x0F]);
            f.abw(0x0838, f.r.x, f.r.a);
            lda(f, ram[0x10]);
            f.abw(0x08B0, f.r.x, f.r.a);
            ldx(f, ram[0x11]);
            lda(f, ram[0x0E]);
            f.abw(0x0928, f.r.x, f.r.a);
            ram[0x11] = f.r.a;
            ldx(f, f.r.a);
            lda(f, f.ab(0x0928, f.r.x));
            ram[0x0E] = f.r.a;
            lda(f, 0);
            f.abw(0x0928, f.r.x, 0);
        }
    }
    // $9174 INC $0B
    ram[0x0B] +%= 1;
    f.r.zn(ram[0x0B]);
}

/// Port of UpdateRepHash ($A8D9-$A913) and sub_A914 ($A914-$A96B), entered with X = ply (1 to
/// 3): the ply's 32-bit hash ($0BBF/$0BC3/$0BC7/$0BCB + ply) from the parent's, with the moved
/// piece out of its from-square and onto its to-square and the captured piece out (with the
/// mover's colour: `EOR ZP_SIDE`), then the game history scanned for the same hash. Z = 1 when
/// it was found (a repetition), at Search's $879A. Returns with X = ply.
pub fn updateRepHash(f: anytype) Err!void {
    const ram = &f.s.ram;
    cv(@src());
    const x0 = f.r.x;
    // $A8D9 copy the parent's hash
    inline for (.{ 0x0BBE, 0x0BC2, 0x0BC6, 0x0BCA }) |b| {
        lda(f, f.ab(b, x0));
        f.abw(b + 1, x0, f.r.a);
    }
    // $A8F1 LDY $A8,X / LDA $54,X / TAX / LDA $00D0,Y / ORA $27 / STA $13; JSR sub_A914
    ldy(f, f.get(.mslot, x0));
    lda(f, f.get(.from, x0));
    ldx(f, f.r.a);
    lda(f, (try f.absRd(0x00D0, f.r.y)) | ram[0x27]);
    ram[0x13] = f.r.a;
    try subA914(f);
    // $A900 LDA $69,X / TAX / LDA $13; JSR sub_A914
    lda(f, f.get(.to, f.r.x));
    ldx(f, f.r.a);
    lda(f, ram[0x13]);
    try subA914(f);
    // $A908 LDY $93,X / BEQ $A939
    ldy(f, f.get(.capt, f.r.x));
    if (f.r.z) {
        cv(@src());
        return historyScan(f);
    }
    // $A90C LDA $69,X / TAX / LDA $00D0,Y / EOR $27; falls into sub_A914
    lda(f, f.get(.to, f.r.x));
    ldx(f, f.r.a);
    lda(f, (try f.absRd(0x00D0, f.r.y)) ^ ram[0x27]);
    return subA914(f);
}

/// Port of sub_A914 ($A914-$A938): HashPiece (A = piece byte, X = square), XORed into the ply's
/// hash, then the history scan ($A939).
fn subA914(f: anytype) Err!void {
    cv(@src());
    const ram = &f.s.ram;
    hashPiece(f);
    ldx(f, ram[0x22]);
    const x = f.r.x;
    inline for (.{ 0x0BBF, 0x0BC3, 0x0BC7, 0x0BCB }, 0..) |b, k| {
        lda(f, f.ab(b, x) ^ ram[0x08 + k]);
        f.abw(b, x, f.r.a);
    }
    return historyScan(f);
}

/// $A939-$A96B: the game history's hashes ($06FF/$073B/$0777/$07B3 + Y) from $0BCF down, every
/// second one (one less for an even ply); Z = 1 when one equals the ply's hash.
fn historyScan(f: anytype) Err!void {
    cv(@src());
    const x = f.r.x;
    // $A939 LDY $0BCF / BMI $A96B
    ldy(f, f.rd(0x0BCF));
    if (f.r.n) {
        cv(@src());
        return;
    }
    // $A93E TXA / LSR A / BCS $A945; DEY / BMI $A96B
    lda(f, x);
    f.r.a = f.r.lsr(f.r.a);
    if (!f.r.c) {
        cv(@src());
        f.r.y -%= 1;
        f.r.zn(f.r.y);
        if (f.r.n) {
            cv(@src());
            return;
        }
    }
    while (true) {
        cv(@src());
        const y = f.r.y;
        // $A945 compare the four bytes; BEQ $A96B on the last
        lda(f, f.ab(0x0BBF, x));
        cmp(f, f.r.a, f.ab(0x06FF, y));
        if (f.r.z) {
            cv(@src());
            lda(f, f.ab(0x0BC3, x));
            cmp(f, f.r.a, f.ab(0x073B, y));
            if (f.r.z) {
                cv(@src());
                lda(f, f.ab(0x0BC7, x));
                cmp(f, f.r.a, f.ab(0x0777, y));
                if (f.r.z) {
                    cv(@src());
                    lda(f, f.ab(0x0BCB, x));
                    cmp(f, f.r.a, f.ab(0x07B3, y));
                    if (f.r.z) {
                        cv(@src());
                        return;
                    }
                }
            }
        }
        // $A965 DEY / BMI $A96B / DEY / BPL $A945
        f.r.y -%= 1;
        f.r.zn(f.r.y);
        if (f.r.n) {
            cv(@src());
            return;
        }
        f.r.y -%= 1;
        f.r.zn(f.r.y);
        if (f.r.n) {
            cv(@src());
            return;
        }
    }
}

/// Port of HashPiece ($A896-$A8D8): A = piece byte (colour | type), X = square. Leaves the 32-bit
/// key in $08-$0B: b0 = the square (doubled for Black), b1 = b0 rotated left once for each of the
/// square's bits 4 and 0, and b2 (White) or b3 (Black) = the square shifted left type - 1 times
/// with the carry set to the new bit 7 after each shift ($A8CC-$A8D7). X = 0 or 1 at the end
/// (White or Black), Y = 0.
fn hashPiece(f: anytype) void {
    cv(@src());
    const ram = &f.s.ram;
    const sq = f.r.x;
    // $A896 LDY #0 / STY $0A / STY $0B / STX $08; CMP #$20 / BMI $A8A5; ASL $08 / INY
    ldy(f, 0);
    ram[0x0A] = 0;
    ram[0x0B] = 0;
    ram[0x08] = sq;
    cmp(f, f.r.a, 0x20);
    if (!f.r.n) {
        cv(@src());
        ram[0x08] = f.r.asl(ram[0x08]);
        f.r.y += 1;
        f.r.zn(f.r.y);
    }
    // $A8A5 AND #7 / PHA (kept in a local: the stack byte below SP is dead)
    lda(f, f.r.a & 0x07);
    const ptype = f.r.a;
    // $A8A8 LDA $08 / STA $09
    lda(f, ram[0x08]);
    ram[0x09] = f.r.a;
    // $A8AC TXA / AND #$10 / BEQ $A8B9; CLC / BIT $09 / BPL; SEC; ROL $09
    lda(f, sq & 0x10);
    if (!f.r.z) {
        cv(@src());
        f.r.c = false;
        f.r.bit(ram[0x09]);
        if (f.r.n) {
            cv(@src());
            f.r.c = true;
        }
        ram[0x09] = f.r.rol(ram[0x09]);
    }
    // $A8B9 TXA / LSR A / BCC $A8C4; BIT $09 / BMI; CLC; ROL $09
    lda(f, sq);
    f.r.a = f.r.lsr(f.r.a);
    if (f.r.c) {
        cv(@src());
        f.r.bit(ram[0x09]);
        if (!f.r.n) {
            cv(@src());
            f.r.c = false;
        }
        ram[0x09] = f.r.rol(ram[0x09]);
    }
    // $A8C4 TXA / STA $000A,Y; TYA / TAX; PLA / TAY; CLC
    lda(f, sq);
    ram[0x0A + @as(u16, f.r.y)] = f.r.a;
    ldx(f, f.r.y);
    ldy(f, ptype);
    f.r.c = false;
    // $A8CD DEY / BEQ $A8D8; ROL $0A,X / CLC / BPL $A8CD; SEC / BCS $A8CD
    while (true) {
        cv(@src());
        f.r.y -%= 1;
        f.r.zn(f.r.y);
        if (f.r.z) return;
        const zpa: u16 = 0x0A + @as(u16, f.r.x);
        ram[zpa] = f.r.rol(ram[zpa]);
        f.r.c = f.r.n;
    }
}
