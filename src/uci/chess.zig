//! HAND-WRITTEN: the UCI shell's own chess rules (AGENTS.md section 9.3, the legality net): FEN,
//! legal moves, make, check, perft and UCI move text. It is independent of the engine: it shares no
//! code or table with the original's move generator, so it can judge what the engine plays (DEV-007:
//! the original generates an illegal en passant capture, which the search keeps).
//!
//! Squares are 0..63, a1 = 0, h8 = 63. Nothing here allocates.

const std = @import("std");

pub const Color = enum(u1) { white, black };
pub const Kind = enum(u3) { none, pawn, knight, bishop, rook, queen, king };

pub const Piece = packed struct(u4) {
    kind: Kind = .none,
    color: Color = .white,

    pub const empty: Piece = .{};
};

pub const Move = struct {
    from: u6,
    to: u6,
    /// Promotion piece, or .none.
    promo: Kind = .none,

    pub fn eql(a: Move, b: Move) bool {
        return a.from == b.from and a.to == b.to and a.promo == b.promo;
    }
};

pub const castle_wk: u4 = 1;
pub const castle_wq: u4 = 2;
pub const castle_bk: u4 = 4;
pub const castle_bq: u4 = 8;

pub const FenError = error{
    BadPlacement,
    BadSideToMove,
    BadCastling,
    BadEnPassant,
    BadCounter,
    TrailingText,
};

pub const Position = struct {
    board: [64]Piece = @splat(Piece.empty),
    side: Color = .white,
    castling: u4 = 0,
    /// The en passant target square, or null.
    ep: ?u6 = null,
    halfmove: u32 = 0,
    fullmove: u32 = 1,
    /// The FEN gave a move number (a short FEN does not).
    fullmove_given: bool = false,

    pub fn startpos() Position {
        return fromFen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1") catch unreachable;
    }

    /// A FEN with its placement and, optionally, the side to move, castling, en passant square and
    /// the two counters (a short FEN gets White to move, no castling, no en passant, 0 1).
    pub fn fromFen(fen: []const u8) FenError!Position {
        var p: Position = .{};
        var it = std.mem.tokenizeAny(u8, fen, " \t");
        const placement = it.next() orelse return error.BadPlacement;
        var rank: i32 = 7;
        var file: i32 = 0;
        for (placement) |ch| {
            if (ch == '/') {
                if (file != 8 or rank == 0) return error.BadPlacement;
                rank -= 1;
                file = 0;
                continue;
            }
            if (ch >= '1' and ch <= '8') {
                file += ch - '0';
                if (file > 8) return error.BadPlacement;
                continue;
            }
            const pc = pieceOfChar(ch) orelse return error.BadPlacement;
            if (file >= 8) return error.BadPlacement;
            p.board[@intCast(rank * 8 + file)] = pc;
            file += 1;
        }
        if (rank != 0 or file != 8) return error.BadPlacement;
        if (it.next()) |s| {
            if (std.mem.eql(u8, s, "w")) p.side = .white else if (std.mem.eql(u8, s, "b")) p.side = .black else return error.BadSideToMove;
        }
        if (it.next()) |c| {
            if (!std.mem.eql(u8, c, "-")) {
                for (c) |ch| p.castling |= switch (ch) {
                    'K' => castle_wk,
                    'Q' => castle_wq,
                    'k' => castle_bk,
                    'q' => castle_bq,
                    else => return error.BadCastling,
                };
            }
        }
        if (it.next()) |e| {
            if (!std.mem.eql(u8, e, "-")) {
                const sq = parseSquare(e) orelse return error.BadEnPassant;
                const r = sq >> 3;
                if (r != 2 and r != 5) return error.BadEnPassant;
                // the square behind a pawn that has just moved two: the other side's pawn in front
                // of it, the square itself and the pawn's start empty
                const white = p.side == .white;
                if (r != @as(u6, if (white) 5 else 2)) return error.BadEnPassant;
                const pawn = p.board[if (white) sq - 8 else sq + 8];
                if (pawn.kind != .pawn or pawn.color == p.side) return error.BadEnPassant;
                if (p.board[sq].kind != .none or p.board[if (white) sq + 8 else sq - 8].kind != .none) return error.BadEnPassant;
                p.ep = sq;
            }
        }
        if (it.next()) |h| p.halfmove = std.fmt.parseInt(u32, h, 10) catch return error.BadCounter;
        if (it.next()) |f| {
            p.fullmove = std.fmt.parseInt(u32, f, 10) catch return error.BadCounter;
            p.fullmove_given = true;
        }
        if (it.next() != null) return error.TrailingText;
        return p;
    }

    /// The position as a full FEN in `buf` (at most 71 + 2 + 5 + 3 + 11 + 11 characters).
    pub fn writeFen(p: *const Position, buf: *[128]u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        var rank: usize = 8;
        while (rank > 0) {
            rank -= 1;
            var empty: u8 = 0;
            for (p.board[rank * 8 ..][0..8]) |pc| {
                if (pc.kind == .none) {
                    empty += 1;
                    continue;
                }
                if (empty != 0) w.writeByte('0' + empty) catch unreachable;
                empty = 0;
                const ch = " pnbrqk"[@backingInt(pc.kind)];
                w.writeByte(if (pc.color == .white) std.ascii.toUpper(ch) else ch) catch unreachable;
            }
            if (empty != 0) w.writeByte('0' + empty) catch unreachable;
            if (rank != 0) w.writeByte('/') catch unreachable;
        }
        w.writeAll(if (p.side == .white) " w " else " b ") catch unreachable;
        for ("KQkq", [_]u4{ castle_wk, castle_wq, castle_bk, castle_bq }) |ch, bit| {
            if (p.castling & bit != 0) w.writeByte(ch) catch unreachable;
        }
        if (p.castling == 0) w.writeByte('-') catch unreachable;
        if (p.ep) |sq| {
            w.print(" {c}{c}", .{ @as(u8, 'a') + (sq & 7), @as(u8, '1') + (sq >> 3) }) catch unreachable;
        } else w.writeAll(" -") catch unreachable;
        w.print(" {d} {d}", .{ p.halfmove, p.fullmove }) catch unreachable;
        return w.buffered();
    }

    pub fn at(p: *const Position, sq: u6) Piece {
        return p.board[sq];
    }

    pub fn kingSquare(p: *const Position, c: Color) ?u6 {
        for (p.board, 0..) |pc, i| {
            if (pc.kind == .king and pc.color == c) return @intCast(i);
        }
        return null;
    }

    pub fn count(p: *const Position, c: Color, k: ?Kind) u32 {
        var n: u32 = 0;
        for (p.board) |pc| {
            if (pc.kind != .none and pc.color == c and (k == null or pc.kind == k.?)) n += 1;
        }
        return n;
    }

    /// Is `sq` attacked by a man of colour `by`?
    pub fn attacked(p: *const Position, sq: u6, by: Color) bool {
        const f: i32 = sq & 7;
        const r: i32 = sq >> 3;
        // pawns
        const pr: i32 = if (by == .white) r - 1 else r + 1;
        if (pr >= 0 and pr < 8) {
            for ([_]i32{ -1, 1 }) |df| {
                const pf = f + df;
                if (pf >= 0 and pf < 8 and p.isAt(pf, pr, .pawn, by)) return true;
            }
        }
        for (knight_steps) |d| {
            if (p.isAt(f + d[0], r + d[1], .knight, by)) return true;
        }
        for (king_steps) |d| {
            if (p.isAt(f + d[0], r + d[1], .king, by)) return true;
        }
        for (king_steps, 0..) |d, i| {
            const diagonal = d[0] != 0 and d[1] != 0;
            _ = i;
            var x = f + d[0];
            var y = r + d[1];
            while (x >= 0 and x < 8 and y >= 0 and y < 8) : ({
                x += d[0];
                y += d[1];
            }) {
                const pc = p.board[@intCast(y * 8 + x)];
                if (pc.kind == .none) continue;
                if (pc.color == by and (pc.kind == .queen or (diagonal and pc.kind == .bishop) or (!diagonal and pc.kind == .rook))) return true;
                break;
            }
        }
        return false;
    }

    fn isAt(p: *const Position, f: i32, r: i32, k: Kind, c: Color) bool {
        if (f < 0 or f > 7 or r < 0 or r > 7) return false;
        const pc = p.board[@intCast(r * 8 + f)];
        return pc.kind == k and pc.color == c;
    }

    pub fn inCheck(p: *const Position, c: Color) bool {
        const k = p.kingSquare(c) orelse return false;
        return p.attacked(k, other(c));
    }

    /// The position after `m` (assumed pseudo-legal for the side to move).
    pub fn after(p: *const Position, m: Move) Position {
        var q = p.*;
        const pc = q.board[m.from];
        const captured = q.board[m.to];
        q.board[m.to] = pc;
        q.board[m.from] = Piece.empty;
        q.ep = null;
        if (pc.kind == .pawn) {
            if (p.ep != null and m.to == p.ep.? and captured.kind == .none) {
                const cap: u6 = if (pc.color == .white) m.to - 8 else m.to + 8;
                q.board[cap] = Piece.empty;
            }
            const diff = @as(i32, m.to) - @as(i32, m.from);
            if (diff == 16 or diff == -16) q.ep = @intCast((@as(i32, m.from) + @as(i32, m.to)) >> 1);
            if (m.promo != .none) q.board[m.to] = .{ .kind = m.promo, .color = pc.color };
        }
        if (pc.kind == .king) {
            const diff = @as(i32, m.to) - @as(i32, m.from);
            if (diff == 2) {
                q.board[m.from + 1] = q.board[m.from + 3];
                q.board[m.from + 3] = Piece.empty;
            } else if (diff == -2) {
                q.board[m.from - 1] = q.board[m.from - 4];
                q.board[m.from - 4] = Piece.empty;
            }
            q.castling &= if (pc.color == .white) ~(castle_wk | castle_wq) else ~(castle_bk | castle_bq);
        }
        for ([_]struct { sq: u6, bit: u4 }{ .{ .sq = 0, .bit = castle_wq }, .{ .sq = 7, .bit = castle_wk }, .{ .sq = 56, .bit = castle_bq }, .{ .sq = 63, .bit = castle_bk } }) |c| {
            if (m.from == c.sq or m.to == c.sq) q.castling &= ~c.bit;
        }
        if (pc.kind == .pawn or captured.kind != .none) q.halfmove = 0 else q.halfmove +|= 1;
        if (p.side == .black) q.fullmove +|= 1;
        q.side = other(p.side);
        return q;
    }

    /// The legal moves, in a fixed order (by from-square, then to-square, then promotion piece).
    pub fn legalMoves(p: *const Position, out: *MoveList) void {
        out.len = 0;
        var pseudo: MoveList = .{};
        p.pseudoMoves(&pseudo);
        for (pseudo.slice()) |m| {
            const q = p.after(m);
            if (!q.inCheck(p.side)) out.push(m);
        }
    }

    pub fn isLegal(p: *const Position, m: Move) bool {
        var l: MoveList = .{};
        p.legalMoves(&l);
        for (l.slice()) |x| if (x.eql(m)) return true;
        return false;
    }

    pub fn pseudoMoves(p: *const Position, out: *MoveList) void {
        const us = p.side;
        for (p.board, 0..) |pc, i| {
            if (pc.kind == .none or pc.color != us) continue;
            const sq: u6 = @intCast(i);
            const f: i32 = sq & 7;
            const r: i32 = sq >> 3;
            switch (pc.kind) {
                .pawn => {
                    const dir: i32 = if (us == .white) 1 else -1;
                    const start: i32 = if (us == .white) 1 else 6;
                    const last: i32 = if (us == .white) 7 else 0;
                    const r1 = r + dir;
                    if (r1 >= 0 and r1 < 8) {
                        if (p.board[@intCast(r1 * 8 + f)].kind == .none) {
                            addPawn(out, sq, @intCast(r1 * 8 + f), r1 == last);
                            const r2 = r + 2 * dir;
                            if (r == start and p.board[@intCast(r2 * 8 + f)].kind == .none) out.push(.{ .from = sq, .to = @intCast(r2 * 8 + f) });
                        }
                        for ([_]i32{ -1, 1 }) |df| {
                            const tf = f + df;
                            if (tf < 0 or tf > 7) continue;
                            const to: u6 = @intCast(r1 * 8 + tf);
                            const t = p.board[to];
                            if ((t.kind != .none and t.color != us) or (p.ep != null and p.ep.? == to)) addPawn(out, sq, to, r1 == last);
                        }
                    }
                },
                .knight => for (knight_steps) |d| p.addStep(out, sq, f + d[0], r + d[1]),
                .king => {
                    for (king_steps) |d| p.addStep(out, sq, f + d[0], r + d[1]);
                    p.castles(out, sq);
                },
                else => {
                    for (king_steps) |d| {
                        const diagonal = d[0] != 0 and d[1] != 0;
                        if (pc.kind == .bishop and !diagonal) continue;
                        if (pc.kind == .rook and diagonal) continue;
                        var x = f + d[0];
                        var y = r + d[1];
                        while (x >= 0 and x < 8 and y >= 0 and y < 8) : ({
                            x += d[0];
                            y += d[1];
                        }) {
                            const to: u6 = @intCast(y * 8 + x);
                            const t = p.board[to];
                            if (t.kind != .none and t.color == us) break;
                            out.push(.{ .from = sq, .to = to });
                            if (t.kind != .none) break;
                        }
                    }
                },
            }
        }
    }

    fn addStep(p: *const Position, out: *MoveList, from: u6, x: i32, y: i32) void {
        if (x < 0 or x > 7 or y < 0 or y > 7) return;
        const to: u6 = @intCast(y * 8 + x);
        const t = p.board[to];
        if (t.kind != .none and t.color == p.side) return;
        out.push(.{ .from = from, .to = to });
    }

    fn castles(p: *const Position, out: *MoveList, ksq: u6) void {
        const us = p.side;
        const home: u6 = if (us == .white) 4 else 60;
        if (ksq != home) return;
        const them = other(us);
        if (p.attacked(home, them)) return;
        const kbit = if (us == .white) castle_wk else castle_bk;
        const qbit = if (us == .white) castle_wq else castle_bq;
        const rook: Piece = .{ .kind = .rook, .color = us };
        if (p.castling & kbit != 0 and p.board[home + 3] == rook and p.board[home + 1].kind == .none and p.board[home + 2].kind == .none and
            !p.attacked(home + 1, them) and !p.attacked(home + 2, them))
            out.push(.{ .from = home, .to = home + 2 });
        if (p.castling & qbit != 0 and p.board[home - 4] == rook and p.board[home - 1].kind == .none and p.board[home - 2].kind == .none and
            p.board[home - 3].kind == .none and !p.attacked(home - 1, them) and !p.attacked(home - 2, them))
            out.push(.{ .from = home, .to = home - 2 });
    }

    /// The move `text` (UCI long algebraic, e.g. e2e4, e7e8q) if it is legal here.
    pub fn parseMove(p: *const Position, text: []const u8) ?Move {
        if (text.len != 4 and text.len != 5) return null;
        const from = parseSquare(text[0..2]) orelse return null;
        const to = parseSquare(text[2..4]) orelse return null;
        var promo: Kind = .none;
        if (text.len == 5) promo = switch (text[4]) {
            'q' => .queen,
            'r' => .rook,
            'b' => .bishop,
            'n' => .knight,
            else => return null,
        };
        const m: Move = .{ .from = from, .to = to, .promo = promo };
        return if (p.isLegal(m)) m else null;
    }
};

pub fn other(c: Color) Color {
    return if (c == .white) .black else .white;
}

const knight_steps = [_][2]i32{ .{ 1, 2 }, .{ 2, 1 }, .{ 2, -1 }, .{ 1, -2 }, .{ -1, -2 }, .{ -2, -1 }, .{ -2, 1 }, .{ -1, 2 } };
const king_steps = [_][2]i32{ .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 }, .{ -1, 1 }, .{ -1, 0 }, .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 } };

fn addPawn(out: *MoveList, from: u6, to: u6, promotes: bool) void {
    if (promotes) {
        for ([_]Kind{ .queen, .rook, .bishop, .knight }) |k| out.push(.{ .from = from, .to = to, .promo = k });
    } else out.push(.{ .from = from, .to = to });
}

pub const MoveList = struct {
    moves: [256]Move = undefined,
    len: usize = 0,

    pub fn push(l: *MoveList, m: Move) void {
        if (l.len < l.moves.len) {
            l.moves[l.len] = m;
            l.len += 1;
        }
    }
    pub fn slice(l: *const MoveList) []const Move {
        return l.moves[0..l.len];
    }
};

pub fn parseSquare(s: []const u8) ?u6 {
    if (s.len < 2 or s[0] < 'a' or s[0] > 'h' or s[1] < '1' or s[1] > '8') return null;
    return @intCast((s[1] - '1') * 8 + (s[0] - 'a'));
}

fn pieceOfChar(ch: u8) ?Piece {
    const c: Color = if (std.ascii.isUpper(ch)) .white else .black;
    const k: Kind = switch (std.ascii.toLower(ch)) {
        'p' => .pawn,
        'n' => .knight,
        'b' => .bishop,
        'r' => .rook,
        'q' => .queen,
        'k' => .king,
        else => return null,
    };
    return .{ .kind = k, .color = c };
}

/// UCI text of `m` into `buf`.
pub fn moveText(m: Move, buf: *[5]u8) []const u8 {
    buf[0] = 'a' + @as(u8, m.from & 7);
    buf[1] = '1' + @as(u8, m.from >> 3);
    buf[2] = 'a' + @as(u8, m.to & 7);
    buf[3] = '1' + @as(u8, m.to >> 3);
    if (m.promo == .none) return buf[0..4];
    buf[4] = switch (m.promo) {
        .queen => 'q',
        .rook => 'r',
        .bishop => 'b',
        else => 'n',
    };
    return buf[0..5];
}

pub fn perft(p: *const Position, depth: u32) u64 {
    if (depth == 0) return 1;
    var l: MoveList = .{};
    p.legalMoves(&l);
    if (depth == 1) return l.len;
    var n: u64 = 0;
    for (l.slice()) |m| n += perft(&p.after(m), depth - 1);
    return n;
}

test "perft against the known true values (chessprogramming.org)" {
    const cases = [_]struct { fen: []const u8, d: u32, n: u64 }{
        .{ .fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", .d = 4, .n = 197281 },
        .{ .fen = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", .d = 3, .n = 97862 }, // Kiwipete
        .{ .fen = "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", .d = 5, .n = 674624 }, // position 3
        .{ .fen = "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", .d = 4, .n = 422333 }, // position 4
        .{ .fen = "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", .d = 3, .n = 62379 }, // position 5
        .{ .fen = "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", .d = 3, .n = 89890 }, // position 6
    };
    for (cases) |c| {
        const p = try Position.fromFen(c.fen);
        try std.testing.expectEqual(c.n, perft(&p, c.d));
    }
}

test "FEN errors are errors, short FENs are accepted" {
    try std.testing.expectError(error.BadPlacement, Position.fromFen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP"));
    try std.testing.expectError(error.BadPlacement, Position.fromFen("rnbqkbnr/ppppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w"));
    try std.testing.expectError(error.BadSideToMove, Position.fromFen("8/8/8/8/8/8/8/K6k x"));
    try std.testing.expectError(error.TrailingText, Position.fromFen("8/8/8/8/8/8/8/K6k w - - 0 1 extra"));
    const p = try Position.fromFen("8/8/8/8/8/8/8/K6k");
    try std.testing.expectEqual(Color.white, p.side);
    try std.testing.expectEqual(@as(u4, 0), p.castling);
}

test "an en passant square must fit the position; huge counters saturate; FENs survive a round trip" {
    for ([_][]const u8{
        "4k3/8/8/8/8/8/3PP3/4K3 w - e3 0 1", // the mover's own side of the board, own pawn
        "4k3/8/8/4P3/8/8/8/4K3 w - e6 0 1", // White's pawn in front
        "4k3/8/8/4p3/8/8/8/4K3 b - e6 0 1", // the side that moved two is to move
        "4k3/8/4n3/4p3/8/8/8/4K3 w - e6 0 1", // the square is occupied
        "4k3/4p3/8/4p3/8/8/8/4K3 w - e6 0 1", // the pawn's start is occupied
        "4k3/8/8/8/8/8/8/4K3 w - e6 0 1", // no pawn
    }) |fen| try std.testing.expectError(error.BadEnPassant, Position.fromFen(fen));
    _ = try Position.fromFen("4k3/8/8/4p3/8/8/8/4K3 w - e6 0 1");
    _ = try Position.fromFen("4k3/8/8/8/3P4/8/8/4K3 b - d3 0 1");

    const p = try Position.fromFen("4k3/8/8/8/8/8/8/4K3 b - - 4294967295 4294967295");
    const q = p.after(p.parseMove("e8e7").?);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), q.halfmove);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), q.fullmove);

    for ([_][]const u8{
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R b Kq - 12 34",
        "4k3/8/8/4p3/8/8/8/4K3 w - e6 0 2",
        "qqqqqqqq/1k1p1p1p/8/8/8/8/P1P1P1K1/QQQQQQQQ b - - 4294967295 4294967295",
    }) |fen| {
        var buf: [128]u8 = undefined;
        const r = try Position.fromFen(fen);
        try std.testing.expectEqualStrings(fen, r.writeFen(&buf));
    }
}
