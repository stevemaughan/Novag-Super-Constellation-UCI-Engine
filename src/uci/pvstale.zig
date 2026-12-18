//! HAND-WRITTEN, observation only: the kinds of move that NextMove's PV play makes without a check
//! ($89DE-$89E8: MOVE_FROM/TO[X] := $0219+X / $0221+X), counted for the owner's decision on the
//! scope of DEV-011's fix (docs/DEVIATIONS.md DEV-011; decision 27). Nothing here writes R's
//! state. The board is R's own: BOARD_SLOT ($0108 + square, 0 = empty), the slot's type ($D0 +
//! slot: 0 pawn, 1 king, 2 knight, 3 rook, 4 bishop, 5 queen), its colour (slot & $30: $10 White,
//! $20 Black) and the side to move ZP_SIDE ($27).

const std = @import("std");
const rom = @import("../rom.zig");

pub const Cat = enum(u4) {
    /// the move is pseudo-legal on R's board (the generator could produce it)
    ordinary,
    /// a: from-square empty (DEV011 acts before the observation, so it is counted from its counter)
    from_empty,
    /// b: the mover's own king on the to-square
    own_king,
    /// c: another of the mover's own men on the to-square
    own_man,
    /// d: an enemy man on the from-square, by what is on the to-square
    enemy_to_empty,
    enemy_to_side,
    enemy_to_enemy,
    enemy_to_king,
    /// f: the move captures the enemy king (an own man on the from-square)
    enemy_king,
    /// e: an own man, the to-square empty or an enemy man (not a king), but no such move: wrong
    /// geometry or a blocked path
    impossible,
    /// e: the special-move flags do not fit: a promotion that is not a pawn reaching the last rank,
    /// castling that is not the king's two-square step with its rook in place, en passant without a
    /// pawn behind the to-square, a pawn reaching the last rank without the promotion flag, or flag
    /// bits on the to byte of a move without the special flag
    bad_special,
};

pub const n_cats = @typeInfo(Cat).@"enum".field_names.len;

fn slotAt(ram: *const [0x1000]u8, sq: u8) u8 {
    return ram[0x0108 + @as(u16, sq & 0x77)];
}

fn typeOf(ram: *const [0x1000]u8, slot: u8) u8 {
    return ram[0xD0 + @as(u16, slot)];
}

/// The PV play at ply x (x >= 2), read before $89DE executes.
pub fn classify(ram: *const [0x1000]u8, x: u8) Cat {
    const side = ram[0x27] & 0x30;
    const from = ram[0x0219 + @as(u16, x)];
    const to = ram[0x0221 + @as(u16, x)];
    const f = from & 0x77;
    const t = to & 0x77;
    const fs = slotAt(ram, f);
    if (fs == 0) return .from_empty;
    const ts = slotAt(ram, t);
    if (fs & 0x30 != side) {
        if (ts == 0) return .enemy_to_empty;
        if (typeOf(ram, ts) == 1) return .enemy_to_king;
        return if (ts & 0x30 == side) .enemy_to_side else .enemy_to_enemy;
    }
    if (ts != 0 and ts & 0x30 == side) return if (typeOf(ram, ts) == 1) .own_king else .own_man;
    if (ts != 0 and typeOf(ram, ts) == 1) return .enemy_king;
    const kind = typeOf(ram, fs);
    const d: i16 = @as(i16, t) - @as(i16, f);
    const up: i16 = if (side == 0x10) -16 else 16;
    const last_row: u8 = if (side == 0x10) 0x00 else 0x70;
    const start_row: u8 = if (side == 0x10) 0x60 else 0x10;
    const special = from & 0x80 != 0;
    if (special) {
        if (from & 0x08 != 0) {
            // promotion: a pawn reaching the last rank by a push or a capture
            if (kind != 0 or t & 0x70 != last_row) return .bad_special;
            return if (pawnMove(d, up, ts, f, start_row, ram)) .ordinary else .bad_special;
        }
        if (to & 0x80 != 0) {
            // castling: the king's two-square step along its rank, the rook on the ROM's square
            if (kind != 1 or t & 0x70 != f & 0x70 or (d != 2 and d != -2) or ts != 0) return .bad_special;
            const y: u16 = @as(u16, side) + (if (to & 0x08 != 0) @as(u16, 2) else 0);
            const rs = slotAt(ram, rom.read(0x8633 + y));
            if (rs == 0 or rs & 0x30 != side or typeOf(ram, rs) != 3) return .bad_special;
            return .ordinary;
        }
        // en passant: a pawn's diagonal step to an empty square, an enemy pawn behind it
        if (kind != 0 or ts != 0 or (d != up - 1 and d != up + 1)) return .bad_special;
        const cs = slotAt(ram, t -% rom.read(0x8632 + @as(u16, side)));
        if (cs == 0 or cs & 0x30 == side or typeOf(ram, cs) != 0) return .bad_special;
        return .ordinary;
    }
    if (to & 0x88 != 0) return .bad_special;
    switch (kind) {
        0 => {
            if (t & 0x70 == last_row) return .bad_special; // a promotion without the flag
            return if (pawnMove(d, up, ts, f, start_row, ram)) .ordinary else .impossible;
        },
        1 => return if (d == 1 or d == -1 or d == 15 or d == -15 or d == 16 or d == -16 or d == 17 or d == -17) .ordinary else .impossible,
        2 => return if (d == 14 or d == -14 or d == 18 or d == -18 or d == 31 or d == -31 or d == 33 or d == -33) .ordinary else .impossible,
        3, 4, 5 => {
            const dirs_r = [_]i16{ 1, -1, 16, -16 };
            const dirs_b = [_]i16{ 15, -15, 17, -17 };
            const use_r = kind != 4;
            const use_b = kind != 3;
            for (0..2) |k| {
                if ((k == 0 and !use_r) or (k == 1 and !use_b)) continue;
                const dirs = if (k == 0) dirs_r else dirs_b;
                for (dirs) |dir| {
                    var s: i16 = @as(i16, f) + dir;
                    while (s >= 0 and s < 0x78 and @as(u16, @intCast(s)) & 0x88 == 0) : (s += dir) {
                        if (s == t) return .ordinary;
                        if (slotAt(ram, @intCast(s)) != 0) break;
                    }
                }
            }
            return .impossible;
        },
        else => return .impossible,
    }
}

fn pawnMove(d: i16, up: i16, ts: u8, f: u8, start_row: u8, ram: *const [0x1000]u8) bool {
    if (d == up) return ts == 0;
    if (d == 2 * up) {
        const mid: u8 = @intCast(@as(i16, f) + up);
        return ts == 0 and f & 0x70 == start_row and slotAt(ram, mid) == 0;
    }
    if (d == up - 1 or d == up + 1) return ts != 0; // an enemy man (own men are classified before)
    return false;
}

/// The counters of one engine process, for the campaign's counters file.
pub const Counts = struct {
    plays: [n_cats]u64 = @splat(0),
    searches: [n_cats]u64 = @splat(0),
    games: [n_cats]u64 = @splat(0),
    stops: [n_cats]u64 = @splat(0),
    search_seen: u16 = 0,
    game_seen: u16 = 0,
    /// DEV011's applications at the start of the search (its counter is cumulative)
    dev011_at_start: u64 = 0,
    /// position files written for king captures (at most 8 per process)
    kingcap_files: u8 = 0,
    /// how often the three fix interventions acted (DEV011, EPMARK, SCANKING: bits 8 to 10), in
    /// every run of the machine; `iv_prev` is the last reading of R's cumulative counters, which
    /// start again from 0 when the machine is rebuilt
    iv_total: [3]u64 = @splat(0),
    iv_prev: [3]u64 = @splat(0),

    /// After the machine's state is replaced (a new machine, a checkpoint restored).
    pub fn rebaseIv(c: *Counts, applied: []const u64) void {
        for (0..3) |k| c.iv_prev[k] = applied[8 + k];
    }

    pub fn syncIv(c: *Counts, applied: []const u64) void {
        for (0..3) |k| {
            const now = applied[8 + k];
            if (now < c.iv_prev[k]) c.iv_prev[k] = 0;
            c.iv_total[k] += now - c.iv_prev[k];
            c.iv_prev[k] = now;
        }
    }

    pub fn play(c: *Counts, cat: Cat) void {
        c.plays[@backingInt(cat)] += 1;
        c.search_seen |= @as(u16, 1) << @backingInt(cat);
    }

    /// At a search's end: `stopped` when the machine stopped inside it.
    pub fn endSearch(c: *Counts, dev011_now: u64, stopped: bool) void {
        const a = dev011_now -| c.dev011_at_start;
        if (a != 0) {
            c.plays[@backingInt(Cat.from_empty)] += a;
            c.search_seen |= @as(u16, 1) << @backingInt(Cat.from_empty);
        }
        for (0..n_cats) |k| {
            if (c.search_seen & (@as(u16, 1) << @intCast(k)) != 0) {
                c.searches[k] += 1;
                if (stopped) c.stops[k] += 1;
            }
        }
        c.game_seen |= c.search_seen;
        c.search_seen = 0;
        c.dev011_at_start = dev011_now;
    }

    pub fn endGame(c: *Counts) void {
        for (0..n_cats) |k| {
            if (c.game_seen & (@as(u16, 1) << @intCast(k)) != 0) c.games[k] += 1;
        }
        c.game_seen = 0;
    }
};

test "pvstale: a pseudo-legal knight move, a pawn push onto its own king, a rook through a man" {
    var ram: [0x1000]u8 = @splat(0);
    ram[0x27] = 0x10;
    // White king g1 ($76, slot $10), knight b1 ($71, slot $11), pawn h2 ($67, slot $12), rook a1
    // ($70, slot $13); a Black pawn a2 ($60, slot $21) blocks the rook
    const men = [_][3]u8{ .{ 0x76, 0x10, 1 }, .{ 0x71, 0x11, 2 }, .{ 0x67, 0x12, 0 }, .{ 0x70, 0x13, 3 }, .{ 0x60, 0x21, 0 } };
    for (men) |m| {
        ram[0x0108 + @as(u16, m[0])] = m[1];
        ram[0xD0 + @as(u16, m[1])] = m[2];
    }
    const plays = [_]struct { from: u8, to: u8, want: Cat }{
        .{ .from = 0x71, .to = 0x52, .want = .ordinary }, // Nb1c3
        .{ .from = 0x67, .to = 0x57, .want = .ordinary }, // h2h3
        .{ .from = 0x67, .to = 0x76, .want = .own_king }, // the pawn onto its own king
        .{ .from = 0x70, .to = 0x50, .want = .impossible }, // Ra1a3 through the pawn on a2
        .{ .from = 0x70, .to = 0x60, .want = .ordinary }, // Ra1xa2
        .{ .from = 0x60, .to = 0x50, .want = .enemy_to_empty }, // Black's pawn moved on White's turn
        .{ .from = 0x55, .to = 0x45, .want = .from_empty },
        .{ .from = 0x71, .to = 0x51, .want = .impossible }, // Nb1b3
    };
    for (plays) |p| {
        ram[0x0219 + 2] = p.from;
        ram[0x0221 + 2] = p.to;
        try std.testing.expectEqual(p.want, classify(&ram, 2));
    }
}
