//! HAND-WRITTEN: the UCI shell on the reference engine R (docs/PHASE3_PLAN.md section 5, step 5;
//! AGENTS.md sections 8.2-8.4, 9.3 and 10; docs/UCI.md).
//!
//! The engine is one Super Constellation left running for the whole game (AGENTS.md section 10.3):
//! R's game driver (src/ref/driver.zig) is the machine, and every position reaches it through the
//! original's own handling: New Game, the level menu (level 8, Training off: decision 12), Set Up for
//! a FEN (with decision 22's adaptations), and moves entered as the user enters them. A `position`
//! that continues the game the machine is in (the engine's own last move, then one move for the
//! other side) enters only the new move, so what the engine's own searches left is carried over; any
//! other `position` restores the state checkpoint at the longest common start of the two move lists
//! (taken whenever the machine waits in its main loop) and enters the rest with Multi Move, the
//! original's way of taking moves for both sides, the last one as an ordinary user move. The search
//! for a move then starts where the original starts it (a user move's side flip, or the Go key), and
//! runs when `go` comes, with the limits of decision 20 and 21 (`go depth N`: the boundary after
//! N - 1 iterations; `go nodes N` and `stop`: abandoned at a legal make). After `bestmove` the machine
//! plays the move, as the original does, and waits in its main loop for the next move.
//!
//! The legality net (AGENTS.md section 9.3) uses the shell's own rules (src/uci/chess.zig): a guarded
//! `bestmove`, PVs cut at their first illegal move. Reporting is by observation only.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const drv = @import("../ref/driver.zig");
const chess = @import("chess.zig");
const tcm = @import("timecontrol.zig");
const pipe_io = @import("pipe_io.zig");
const pvstale = @import("pvstale.zig");
const fast = @import("../fast/core.zig");

const Driver = drv.Driver;
const Options = drv.Options;

pub const engine_name = "Novag Super Constellation";
pub const engine_author = "David Kittinger";

/// The most plies a `position` may give. The original's history holds 255 entries ($0400-$06FD)
/// and sub_F20C shifts it down when it is full ($F20C-$F22C), so the machine itself has no limit.
pub const max_plies = 1024;
/// `info currmove` lines start once a search has made this many legal makes.
pub const currmove_from: u64 = 1 << 20;

// ------------------------------------------------------------------------------------- output

/// Line output shared by the UCI thread and the engine thread: to `pipe` (stdout as a Windows
/// pipe, which may be overlapped: src/uci/pipe_io.zig) or to the writer `w`.
pub const Out = struct {
    io: Io,
    w: *Io.Writer,
    pipe: ?*pipe_io.Stdout = null,
    mutex: Io.Mutex = .init,
    buf: [line_max + 256]u8 = undefined,

    pub fn print(o: *Out, comptime fmt: []const u8, args: anytype) void {
        o.mutex.lockUncancelable(o.io);
        defer o.mutex.unlock(o.io);
        if (o.pipe) |p| {
            const text = std.fmt.bufPrint(&o.buf, fmt, args) catch o.buf[0..];
            p.line(text) catch {};
            return;
        }
        o.w.print(fmt ++ "\n", args) catch {};
        o.w.flush() catch {};
    }
};

// ------------------------------------------------------------------------------------- commands

pub const line_max = 8192;

/// The commands for the engine thread, in order (the UCI thread answers `isready` itself).
pub const Queue = struct {
    io: Io,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    lines: [32][line_max]u8 = undefined,
    lens: [32]u16 = undefined,
    head: usize = 0,
    count: usize = 0,
    /// No more commands will come (end of input, or a test's script): `pop` returns null when empty.
    closed: bool = false,

    pub fn push(q: *Queue, line: []const u8) void {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        // one slot stays free for `pushFront`
        while (q.count >= q.lines.len - 1) q.cond.wait(q.io, &q.mutex) catch {};
        const i = (q.head + q.count) % q.lines.len;
        const n = @min(line.len, line_max);
        @memcpy(q.lines[i][0..n], line[0..n]);
        q.lens[i] = @intCast(n);
        q.count += 1;
        q.cond.broadcast(q.io);
    }

    /// Puts a command back at the front (the engine thread gives a pending search up for it).
    pub fn pushFront(q: *Queue, line: []const u8) void {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        std.debug.assert(q.count < q.lines.len); // `push` leaves a slot free
        q.head = (q.head + q.lines.len - 1) % q.lines.len;
        const n = @min(line.len, line_max);
        @memcpy(q.lines[q.head][0..n], line[0..n]);
        q.lens[q.head] = @intCast(n);
        q.count += 1;
        q.cond.broadcast(q.io);
    }

    /// The `stop` and `ponderhit` already queued behind the `go` just taken, before another `go`
    /// (whatever else stands between them, such as a `setoption`): a search clears its flags when it starts, and these are the ones the UCI thread
    /// set for it before that (it queues a line before it sets the flag). `quit` is not one of
    /// them: the UCI thread's `Engine.quitting` never clears.
    pub const Flags = struct { stop: bool = false, ponderhit: bool = false };

    pub fn pendingFlags(q: *Queue) Flags {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        var r: Flags = .{};
        var k: usize = 0;
        while (k < q.count) : (k += 1) {
            const i = (q.head + k) % q.lines.len;
            const verb = verbOf(q.lines[i][0..q.lens[i]]);
            if (std.mem.eql(u8, verb, "stop")) {
                r.stop = true;
            } else if (std.mem.eql(u8, verb, "ponderhit")) {
                r.ponderhit = true;
            } else if (std.mem.eql(u8, verb, "go")) break;
        }
        return r;
    }

    /// Takes the `isready` lines queued before any command that must wait for the search (they are
    /// blanked), and returns how many there were. Whoever takes one answers it.
    pub fn takeReady(q: *Queue) usize {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        var n: usize = 0;
        var k: usize = 0;
        while (k < q.count) : (k += 1) {
            const i = (q.head + k) % q.lines.len;
            const verb = verbOf(q.lines[i][0..q.lens[i]]);
            if (std.mem.eql(u8, verb, "isready")) {
                q.lens[i] = 0;
                n += 1;
            } else if (!(std.mem.eql(u8, verb, "stop") or std.mem.eql(u8, verb, "ponderhit") or std.mem.eql(u8, verb, "debug") or
                std.mem.eql(u8, verb, "setoption") or std.mem.eql(u8, verb, "uci") or verb.len == 0)) break;
        }
        return n;
    }

    pub fn close(q: *Queue) void {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        q.closed = true;
        q.cond.broadcast(q.io);
    }

    /// The next command, copied into `buf`; null when the queue is closed and empty.
    pub fn pop(q: *Queue, buf: *[line_max]u8) ?[]const u8 {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        while (q.count == 0) {
            if (q.closed) return null;
            q.cond.wait(q.io, &q.mutex) catch {};
        }
        const n = q.lens[q.head];
        @memcpy(buf[0..n], q.lines[q.head][0..n]);
        q.head = (q.head + 1) % q.lines.len;
        q.count -= 1;
        q.cond.broadcast(q.io);
        return buf[0..n];
    }
};

/// The move counter `$1C` that a game from the start position leaves at FEN move number `n`
/// (n >= 1) with White or Black to move (decisions 25 and 30): sub_F144 increments `$1C` on every
/// White move and on a Black move only while it is 0 ($F178-$F183, `INC $1C` wrapping at $FF).
/// White to move at n: n - 1 moves each; Black to move: n White moves and n - 1 Black moves. Up
/// to move 256 that is n - 1 (White) or n (Black); White's 256th move wraps it to 0, so Black's
/// reply makes it 1, and from there it repeats every 255 move pairs.
pub fn moveCounter(n: u32, black_to_move: bool) u8 {
    const whites: u64 = if (black_to_move) n else n - 1;
    const blacks: u64 = n - 1;
    // after the first wrap the counter after each pair repeats with period 255 (pairs 256 + 255j)
    var pairs = blacks;
    if (pairs > 256 + 255) pairs = 256 + (pairs - 256) % 255;
    var c: u8 = 0;
    var k: u64 = 0;
    while (k < pairs) : (k += 1) {
        c +%= 1; // White's move
        if (c == 0) c = 1; // Black's move while $1C is 0
    }
    if (whites > blacks) c +%= 1; // White's move with Black to move
    return c;
}

/// A 64-bit value shared by the UCI thread and the engine thread. 64-bit targets load and store
/// it atomically. The 32-bit targets (Windows x86, Linux ARMv7) have no 64-bit atomic
/// operations in Zig, so there a spin lock guards the two halves; the lock is held for one copy.
pub const Shared64 = SharedU64(@bitSizeOf(usize) >= 64);

pub fn SharedU64(comptime atomic: bool) type {
    return struct {
        v: if (atomic) std.atomic.Value(u64) else u64 = if (atomic) .init(0) else 0,
        locked: std.atomic.Value(bool) = .init(false),

        const Self = @This();

        pub fn load(s: *Self) u64 {
            if (atomic) return s.v.load(.monotonic);
            s.lock();
            defer s.locked.store(false, .release);
            return s.v;
        }

        pub fn store(s: *Self, value: u64) void {
            if (atomic) return s.v.store(value, .monotonic);
            s.lock();
            defer s.locked.store(false, .release);
            s.v = value;
        }

        fn lock(s: *Self) void {
            while (s.locked.swap(true, .acquire)) std.atomic.spinLoopHint();
        }
    };
}

/// A monotonic time in nanoseconds (never 0).
fn nowNs(io: Io) u64 {
    const ns = Io.Timestamp.now(io, .awake).nanoseconds;
    return if (ns <= 0) 1 else @intCast(@min(ns, std.math.maxInt(u64)));
}

fn verbOf(line: []const u8) []const u8 {
    var it = std.mem.tokenizeAny(u8, line, " \t");
    return it.next() orelse "";
}

/// A command line without a leading byte-order mark and surrounding blanks.
pub fn clean(raw: []const u8) []const u8 {
    const unmarked = if (std.mem.startsWith(u8, raw, "\xEF\xBB\xBF")) raw[3..] else raw;
    return std.mem.trim(u8, unmarked, " \t\r\n");
}

// ------------------------------------------------------------------------------------- limits

pub const Limits = struct {
    depth: ?u32 = null,
    nodes: ?u64 = null,
    infinite: bool = false,
    ponder: bool = false,
    wtime: ?u32 = null,
    btime: ?u32 = null,
    winc: u32 = 0,
    binc: u32 = 0,
    movestogo: u16 = 0,
    movetime: ?u32 = null,
    mate: ?u8 = null,
};

fn num(comptime T: type, words: *std.mem.TokenIterator(u8, .any)) ?T {
    const w = words.next() orelse return null;
    if (std.mem.startsWith(u8, w, "-")) return 0; // a negative time counts as 0
    return std.fmt.parseInt(T, w, 10) catch std.math.maxInt(T);
}

fn parseGo(words: *std.mem.TokenIterator(u8, .any)) Limits {
    var l: Limits = .{};
    while (words.next()) |w| {
        if (std.mem.eql(u8, w, "depth")) {
            l.depth = num(u32, words) orelse 1;
        } else if (std.mem.eql(u8, w, "nodes")) {
            l.nodes = num(u64, words) orelse 1;
        } else if (std.mem.eql(u8, w, "infinite")) {
            l.infinite = true;
        } else if (std.mem.eql(u8, w, "ponder")) {
            l.ponder = true;
        } else if (std.mem.eql(u8, w, "wtime")) {
            l.wtime = num(u32, words) orelse 0;
        } else if (std.mem.eql(u8, w, "btime")) {
            l.btime = num(u32, words) orelse 0;
        } else if (std.mem.eql(u8, w, "winc")) {
            l.winc = num(u32, words) orelse 0;
        } else if (std.mem.eql(u8, w, "binc")) {
            l.binc = num(u32, words) orelse 0;
        } else if (std.mem.eql(u8, w, "movestogo")) {
            l.movestogo = num(u16, words) orelse 0;
        } else if (std.mem.eql(u8, w, "movetime") or std.mem.eql(u8, w, "time")) {
            l.movetime = num(u32, words) orelse 0;
        } else if (std.mem.eql(u8, w, "mate")) {
            l.mate = num(u8, words) orelse 1;
        }
    }
    return l;
}

/// The time manager's limits for a `go` (docs/UCI_TIME.md section 10): a clock when either side's
/// time is given, else movetime, mate, depth, nodes, infinite (bare `go` is infinite up to the cap).
fn tcLimits(l: Limits, overhead: u32) tcm.Limits {
    var t: tcm.Limits = .{ .move_overhead = overhead };
    if (l.wtime != null or l.btime != null) {
        t.kind = .clock;
        t.wtime = l.wtime orelse 0;
        t.btime = l.btime orelse 0;
        t.winc = l.winc;
        t.binc = l.binc;
        t.movestogo = l.movestogo;
    } else if (l.movetime) |m| {
        t.kind = .movetime;
        t.movetime = m;
    } else if (l.mate) |m| {
        t.kind = .mate;
        t.mate = m;
    } else if (l.depth) |dd| {
        t.kind = .depth;
        t.depth = @intCast(@min(dd, 0xFFFF));
    } else if (l.nodes) |n| {
        t.kind = .nodes;
        t.nodes = n;
    } else t.kind = .infinite;
    return t;
}

/// The mate distance of a root score's high byte: $10000 - (p << 8) is a mate at ply p for the
/// side to move (UCI_TIME section 7.4), so a mate in ceil(p / 2) moves; null below $E0.
fn mateMoves(hi: u8) ?u32 {
    if (hi < 0xE0) return null;
    return @max(1, (0x100 - @as(u32, hi) + 1) / 2);
}

fn tcMove(m: chess.Move) tcm.Move {
    return @as(u32, m.from) | (@as(u32, m.to) << 6) | (@as(u32, @backingInt(m.promo)) << 12);
}

// ------------------------------------------------------------------------------------- squares

/// The original's 0x88 square (row 0 = rank 8) of a shell square (a1 = 0).
pub fn sq88(s: u6) u8 {
    return (@as(u8, 7 - (s >> 3)) << 4) | (s & 7);
}

/// The shell square of a 0x88 square (bits $88 ignored).
pub fn sqOf88(s: u8) u6 {
    const t = s & 0x77;
    return @intCast((7 - (t >> 4)) * 8 + (t & 7));
}

/// The move of the original's bytes ($0800/$0801 style): a promotion has from & $88 = $88 and the
/// piece in to & $88 ($00 queen, $08 rook, $80 bishop, $88 knight).
pub fn moveOfBytes(from: u8, to: u8) chess.Move {
    var m: chess.Move = .{ .from = sqOf88(from), .to = sqOf88(to) };
    if (from & 0x88 == 0x88) m.promo = switch (to & 0x88) {
        0x00 => .queen,
        0x08 => .rook,
        0x80 => .bishop,
        else => .knight,
    };
    return m;
}

fn promoKey(k: chess.Kind) u8 {
    return switch (k) {
        .queen => drv.key.queen,
        .rook => drv.key.rook,
        .bishop => drv.key.bishop,
        .knight => drv.key.knight,
        else => 0,
    };
}

fn manOf(pc: chess.Piece) u8 {
    const t: u8 = switch (pc.kind) {
        .pawn => 0,
        .king => 1,
        .knight => 2,
        .rook => 3,
        .bishop => 4,
        .queen => 5,
        .none => unreachable,
    };
    return t | (if (pc.color == .white) @as(u8, 0x10) else 0x20);
}

// ------------------------------------------------------------------------------------- engine

pub const Start = struct {
    startpos: bool = true,
    fen: [128]u8 = undefined,
    fen_len: usize = 0,

    fn eql(a: *const Start, b: *const Start) bool {
        if (a.startpos != b.startpos) return false;
        return a.startpos or std.mem.eql(u8, a.fen[0..a.fen_len], b.fen[0..b.fen_len]);
    }
};

/// Which engine searches (docs/PHASE3_PLAN.md section 5; decision 22: one executable holds both).
/// UCI play defaults to F. Use `--engine reference` to select R at launch (src/main.zig).
/// F replaces only R's search tree; everything else, and every observation the shell makes, is the
/// same (src/fast/core.zig).
pub const EngineKind = enum { reference, fast };
pub var engine_kind: EngineKind = .fast;

const Snapshot = struct {
    valid: bool = false,
    d: Driver = undefined,
};

/// The shell's branches, counted for decision 18 (`debug on` prints them, with the driver's, at
/// `quit`; tools/scripts/uci_protocol_test.py reports the ones never taken).
pub const Branch = enum(u8) {
    new_base,
    new_base_fen,
    new_base_fen_black,
    fen_castling_lost,
    fen_en_passant,
    fen_halfmove,
    restore_checkpoint,
    continue_game,
    multi_move_entry,
    user_move_entry,
    park_go,
    park_cancel,
    park_rejected_go,
    park_no_move_go,
    go_key,
    go_rejected,
    go_no_legal_move,
    go_no_search,
    hold_infinite,
    net_replaced,
    net_root_fallback,
    ponder_printed,
    machine_diverged,
    checkpoint_taken,
    rejected,
    machine_stopped,
    root_filter_set,
    root_filter_moves,
    fen_move_number,
    hold_ponder,
    ponderhit_in_search,
    early_stop,
    early_ponderhit,
    refused_set_up,
    stop_after_prescan,
    stop_at_boundary,
    fault_bestmove,
    fault_move_replaced,
    time_stop_in_iteration,
    time_stop_at_boundary,
    expected_move,
};
pub const branch_count = @typeInfo(Branch).@"enum".field_names.len;

pub const Settings = struct {
    level: u8 = 0, // 0 = UCI, otherwise the original displayed level 1..8
    original_speed: bool = false,
    extended_depth: bool = true,
    own_book: bool = false,
    /// Move Overhead (docs/UCI_TIME.md section 11, D8) and Ponder: they change no search, so a
    /// change does not rebuild the machine (they are compared out of `built` below).
    move_overhead: u32 = tcm.default_move_overhead,
    ponder: bool = false,
    random: bool = false,
    seed: u64 = 0,
    fix_bugs: bool = true, // DEV-001 and DEV-003 together (decision 35)
};

pub const Engine = struct {
    io: Io,
    out: *Out,
    q: *Queue,
    d: *Driver,
    snaps: []Snapshot,
    /// The fast engine's own state, when it was selected (`engine_kind`).
    fast_engine: ?*fast.F = null,
    /// F's count of searches handed to R when the current search began.
    handovers_seen: u64 = 0,
    /// The game the machine holds (moves since `start`), and its position by the shell's rules.
    start: Start = .{},
    hist: [max_plies]chess.Move = undefined,
    hist_len: usize = 0,
    /// The `position` asked for last, its moves, and its position.
    target: Start = .{},
    tmoves: [max_plies]chess.Move = undefined,
    tlen: usize = 0,
    /// (the start position until a `position` comes)
    tpos: chess.Position = chess.Position.startpos(),
    /// The position after `hist`.
    hpos: chess.Position = .{},
    /// The machine waits in its main loop with `hist` entered (else it must be rebuilt).
    ready: bool = false,
    /// The last `position` was rejected: `go` answers `bestmove 0000`.
    rejected: bool = false,
    settings: Settings = .{},
    /// The settings the machine was built with (a change rebuilds it at the next `position`).
    built: Settings = .{},
    rng: std.Random.Xoshiro256 = .init(0),
    /// A stop asked for (UCI `stop` or `quit`, the clock, a node limit reached).
    stop: std.atomic.Value(bool) = .init(false),
    /// The stop acted on: R's stop request (State.stop_request), set at a legal make of an
    /// iteration, never in the pre-scan (docs/UCI_TIME.md section 5.4: a stop asked for there is
    /// carried out at the boundary before iteration 1).
    abandon: std.atomic.Value(bool) = .init(false),
    /// The first faults (a stopped machine, a guard hit), for the counters file.
    notes: [6]struct { text: [240]u8 = undefined, len: u8 = 0 } = @splat(.{}),
    notes_len: u8 = 0,
    /// The kinds of stale PV move played (src/uci/pvstale.zig; counting only).
    pv: pvstale.Counts = .{},
    /// Tests only: the machine is built without the DEV011 and EPMARK interventions.
    test_without_fixes: bool = false,
    /// searchEnd is answering for a search the machine stopped in (`failed`).
    faulted: bool = false,
    /// The UCI thread has read `quit`: every search from now on stops (never cleared).
    quitting: std.atomic.Value(bool) = .init(false),
    /// The input has ended without a `quit` (`serve`), and the search that runs has no limit of its
    /// own (`searchStart`): together they stop it. Each side sets its own and then reads the other's.
    input_ended: std.atomic.Value(bool) = .init(false),
    endless: std.atomic.Value(bool) = .init(false),
    /// `go nodes`: the legal makes of this search after which it stops.
    node_limit: u64 = std.math.maxInt(u64),
    pending: ?Limits = null,
    searching: ?Limits = null,
    /// The time manager of the running search (docs/UCI_TIME.md sections 2-4).
    tc: tcm.TimeControl = .{},
    level_limit_ms: u64 = 0,
    panel_start: u64 = 0,
    reserve_ms: ?u64 = null,
    /// The `go ponder` search has not had its `ponderhit` (or `stop`) yet.
    pondering: bool = false,
    /// Set by the UCI thread at `ponderhit`; the engine thread turns pondering off.
    ponderhit: std.atomic.Value(bool) = .init(false),
    /// When the UCI thread read that `ponderhit` (nowNs; 0 = none): the campaign counters only.
    hit_ns: Shared64 = .{},
    /// The running search's iteration bookkeeping, for the time manager.
    completed_depth: u16 = 0,
    completed_score: i32 = 0,
    fails: u8 = 0,
    since_poll: u32 = 0,
    /// What the last search predicted: the reply ($0802/$0803) and the move after it ($0804/$0805).
    predicted: ?chess.Move = null,
    expect_next: ?chess.Move = null,
    /// The last `position` continued the game with exactly the move the machine waited for.
    continued: bool = false,
    /// Tests: a scripted clock in place of the monotonic one (milliseconds since `go`).
    test_clock: ?*const fn (e: *Engine) u64 = null,
    /// The clock is being read at an iteration boundary (for a scripted clock).
    at_boundary: bool = false,
    /// Tests: called at every legal make of a search, after the stop test's inputs are set.
    track: ?*const fn (e: *Engine) void = null,
    /// `--stats-dir DIR` on the command line (tests and game campaigns only, not UCI): at `quit`
    /// the counters below and the branch counts are written to a new file there.
    stats_dir: ?[]const u8 = null,
    /// Counters for the campaign's report (printed with `debug on` at `quit`).
    stats: struct { searches: u64 = 0, cap: u64 = 0, level8_stops: u64 = 0, time_stops_in: u64 = 0, time_stops_boundary: u64 = 0, max_share_permille: u64 = 0, min_clock_ms: u64 = std.math.maxInt(u64) } = .{},
    /// A search is running (read by the UCI thread to answer `isready` itself).
    busy: std.atomic.Value(bool) = .init(false),
    debug: bool = false,
    /// The root filter (AGENTS.md section 9.3 item 1); off only in the tests that show the
    /// unfiltered search equals the recording.
    root_filter: bool = true,
    /// Reporting (`info` lines); off in the tests that show it changes nothing.
    report: bool = true,
    quit: bool = false,
    cmd_buf: [line_max]u8 = undefined,
    // per search
    t0: Io.Timestamp = undefined,
    makes0: u64 = 0,
    seldepth: u8 = 0,
    /// The depth of the last completed iteration reported (1: the pre-scan alone).
    last_depth: u32 = 1,
    currmovenumber: u32 = 0,
    last_progress: u64 = 0,
    /// Tests: called at a search's start (after the limits are set) and end; may set `d.s.opts`.
    test_hook: ?*const fn (e: *Engine, at_start: bool) void = null,
    test_ctx: ?*anyopaque = null,
    hits: [branch_count]u32 = @splat(0),
    driver_hits: [drv.branch_count]u64 = @splat(0),
    /// The last bestmove printed, as text.
    last_best: [5]u8 = undefined,
    last_best_len: usize = 0,

    pub fn init(io: Io, out: *Out, q: *Queue, gpa: std.mem.Allocator) !Engine {
        const d = try gpa.create(Driver);
        d.* = Driver.init(Options.golden_baseline);
        const snaps = try gpa.alloc(Snapshot, max_plies + 1);
        for (snaps) |*s| s.valid = false;
        var e: Engine = .{ .io = io, .out = out, .q = q, .d = d, .snaps = snaps };
        if (engine_kind == .fast) {
            const f = try gpa.create(fast.F);
            f.* = .{ .s = &d.s };
            e.fast_engine = f;
        }
        e.attachTree();
        return e;
    }

    pub fn deinit(e: *Engine, gpa: std.mem.Allocator) void {
        gpa.destroy(e.d);
        gpa.free(e.snaps);
        if (e.fast_engine) |f| gpa.destroy(f);
    }

    /// Points the machine's state at F's search tree when F was selected (`engine_kind`). A driver
    /// state restored from a checkpoint keeps the pointers it was taken with.
    fn attachTree(e: *Engine) void {
        if (e.settings.original_speed) {
            fast.detach(&e.d.s);
            e.d.s.capture_scan = false;
            return;
        }
        e.d.s.capture_scan = @import("ref_config").capture_scan;
        if (e.fast_engine) |f| fast.attach(&e.d.s, f);
    }

    /// The engine thread: commands until `quit` or the end of input.
    pub fn run(e: *Engine) void {
        while (!e.quit) {
            const line = e.q.pop(&e.cmd_buf) orelse return;
            e.handle(line);
        }
    }

    inline fn hit(e: *Engine, b: Branch) void {
        e.hits[@backingInt(b)] += 1;
    }

    fn info(e: *Engine, comptime fmt: []const u8, args: anytype) void {
        e.out.print("info string " ++ fmt, args);
    }

    pub fn handle(e: *Engine, line: []const u8) void {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const verb = words.next() orelse return;
        if (std.mem.eql(u8, verb, "uci")) {
            e.out.print("id name " ++ engine_name ++ "\nid author " ++ engine_author ++
                "\noption name Level type combo default UCI var UCI var 1 var 2 var 3 var 4 var 5 var 6 var 7 var 8" ++
                "\noption name Original Speed type check default false" ++
                "\noption name OwnBook type check default false" ++
                "\noption name Random type check default false" ++
                "\noption name Seed type spin default 0 min 0 max 2147483647" ++
                "\noption name Move Overhead type spin default 30 min 0 max 5000" ++
                "\noption name Ponder type check default false" ++
                "\noption name Fix Bugs type check default true", .{});
            if (e.fast_engine != null) e.out.print("option name Extended Depth type check default true", .{});
            e.out.print("uciok", .{});
        } else if (std.mem.eql(u8, verb, "debug")) {
            e.debug = std.mem.eql(u8, words.next() orelse "", "on");
        } else if (std.mem.eql(u8, verb, "setoption")) {
            e.setOption(&words);
        } else if (std.mem.eql(u8, verb, "ucinewgame")) {
            e.pv.endGame();
            e.ready = false;
            for (e.snaps) |*s| s.valid = false;
            e.hist_len = 0;
            e.rng = .init(e.settings.seed);
        } else if (std.mem.eql(u8, verb, "position")) {
            e.position(&words);
        } else if (std.mem.eql(u8, verb, "go")) {
            e.go(parseGo(&words));
        } else if (std.mem.eql(u8, verb, "isready")) {
            e.out.print("readyok", .{});
        } else if (std.mem.eql(u8, verb, "quit")) {
            e.quit = true;
            e.pv.endGame();
            if (e.stats_dir != null) e.writeStats();
            if (e.debug) {
                e.printBranches();
                e.info("stats searches {d} cap {d} level8_stops {d} time_stops_in {d} time_stops_boundary {d} max_share_permille {d}", .{ e.stats.searches, e.stats.cap, e.stats.level8_stops, e.stats.time_stops_in, e.stats.time_stops_boundary, e.stats.max_share_permille });
            }
        }
        // stop with no search, isready (answered by the UCI thread), unknown commands: nothing
    }

    fn setOption(e: *Engine, words: *std.mem.TokenIterator(u8, .any)) void {
        // setoption name <id...> [value <x...>]
        var name_buf: [64]u8 = undefined;
        var nlen: usize = 0;
        var value: []const u8 = "";
        var in_name = false;
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, "name")) {
                in_name = true;
            } else if (std.mem.eql(u8, w, "value")) {
                value = words.rest();
                break;
            } else if (in_name) {
                if (nlen != 0 and nlen < name_buf.len) {
                    name_buf[nlen] = ' ';
                    nlen += 1;
                }
                const n = @min(w.len, name_buf.len - nlen);
                for (w[0..n], 0..) |ch, i| name_buf[nlen + i] = std.ascii.toLower(ch);
                nlen += n;
            }
        }
        const name = name_buf[0..nlen];
        const vtext = std.mem.trim(u8, value, " \t");
        const on = std.ascii.eqlIgnoreCase(vtext, "true");
        if (std.mem.eql(u8, name, "level")) {
            if (std.ascii.eqlIgnoreCase(vtext, "UCI")) {
                e.settings.level = 0;
            } else if (vtext.len == 1 and vtext[0] >= '1' and vtext[0] <= '8') {
                e.settings.level = vtext[0] - '0';
            } else e.info("error: Level must be UCI or 1 through 8", .{});
        } else if (std.mem.eql(u8, name, "original speed")) {
            if (on or std.ascii.eqlIgnoreCase(vtext, "false")) {
                e.settings.original_speed = on;
            } else e.info("error: Original Speed must be true or false", .{});
        } else if (std.mem.eql(u8, name, "extended depth") and e.fast_engine != null) {
            e.settings.extended_depth = on;
        } else if (std.mem.eql(u8, name, "ownbook")) {
            e.settings.own_book = on;
        } else if (std.mem.eql(u8, name, "random")) {
            e.settings.random = on;
        } else if (std.mem.eql(u8, name, "seed")) {
            e.settings.seed = std.fmt.parseInt(u64, std.mem.trim(u8, value, " "), 10) catch {
                e.info("error: Seed needs a number", .{});
                return;
            };
            e.rng = .init(e.settings.seed);
        } else if (std.mem.eql(u8, name, "move overhead")) {
            const v = std.fmt.parseInt(u32, std.mem.trim(u8, value, " "), 10) catch {
                e.info("error: Move Overhead needs a number", .{});
                return;
            };
            e.settings.move_overhead = @min(v, 5000);
        } else if (std.mem.eql(u8, name, "ponder")) {
            e.settings.ponder = on;
        } else if (std.mem.eql(u8, name, "fix bugs")) {
            if (on or std.ascii.eqlIgnoreCase(vtext, "false")) {
                e.settings.fix_bugs = on;
            } else e.info("error: Fix Bugs must be true or false", .{});
        } else {
            e.info("error: no option {s}", .{name});
        }
    }

    fn writeStats(e: *Engine) void {
        e.keepHits();
        e.d.hits = @splat(0);
        var name: [96]u8 = undefined;
        const now = Io.Timestamp.now(e.io, .awake).nanoseconds;
        const fname = std.fmt.bufPrint(&name, "stats-{d}-{x}.txt", .{ now, @intFromPtr(e) }) catch return;
        var body: [6000]u8 = undefined;
        var w: Io.Writer = .fixed(&body);
        w.print("stats searches {d} cap {d} level8_stops {d} time_stops_in {d} time_stops_boundary {d} max_share_permille {d} min_clock_ms {d}\n", .{ e.stats.searches, e.stats.cap, e.stats.level8_stops, e.stats.time_stops_in, e.stats.time_stops_boundary, e.stats.max_share_permille, e.stats.min_clock_ms }) catch {};
        w.writeAll("branches shell") catch {};
        for (e.hits, 0..) |h, i| w.print(" {t}={d}", .{ @as(Branch, @fromBackingInt(@intCast(i))), h }) catch {};
        w.writeAll("\nbranches driver") catch {};
        for (e.driver_hits, 0..) |h, i| w.print(" {t}={d}", .{ @as(drv.Branch, @fromBackingInt(@intCast(i))), h }) catch {};
        w.writeAll("\n") catch {};
        for (e.notes[0..e.notes_len]) |*n| w.print("note {s}\n", .{n.text[0..n.len]}) catch {};
        e.pv.syncIv(&e.d.s.iv_applied);
        w.print("ivacted DEV011={d} EPMARK={d} SCANKING={d}\n", .{ e.pv.iv_total[0], e.pv.iv_total[1], e.pv.iv_total[2] }) catch {};
        if (e.fast_engine) |f| w.print("handovers total={d} slot0={d} stack={d} deep={d}\n", .{ f.fallbacks, f.fallback_slot0, f.fallback_stack, f.deep_aborts }) catch {};
        w.writeAll("pvplay") catch {};
        for (0..pvstale.n_cats) |k| w.print(" {t}={d}/{d}/{d}/{d}", .{ @as(pvstale.Cat, @fromBackingInt(@intCast(k))), e.pv.plays[k], e.pv.searches[k], e.pv.games[k], e.pv.stops[k] }) catch {};
        w.writeAll("\n") catch {};
        var dir = Io.Dir.cwd().openDir(e.io, e.stats_dir.?, .{}) catch return;
        defer dir.close(e.io);
        dir.writeFile(e.io, .{ .sub_path = fname, .data = w.buffered() }) catch {};
    }

    /// With `--stats-dir`: the position command that reached a stopped machine, to replay it
    /// (fault-<time>.txt; the first 16 faults of a process).
    /// With `--stats-dir`: the position command of the current game, headed by `what` (counting only).
    fn writePosition(e: *Engine, prefix: []const u8, what: []const u8, side: u8) void {
        const dir_path = e.stats_dir orelse return;
        var name: [96]u8 = undefined;
        const now = Io.Timestamp.now(e.io, .awake).nanoseconds;
        const fname = std.fmt.bufPrint(&name, "{s}-{d}-{x}.txt", .{ prefix, now, @intFromPtr(e) }) catch return;
        var body: [max_plies * 6 + 400]u8 = undefined;
        var w: Io.Writer = .fixed(&body);
        w.print("# {s}, ZP_SIDE ${X:0>2}, {d} moves\n", .{ what, side, e.tlen }) catch {};
        if (e.target.startpos) w.writeAll("position startpos") catch {} else w.print("position fen {s}", .{e.target.fen[0..e.target.fen_len]}) catch {};
        if (e.tlen != 0) w.writeAll(" moves") catch {};
        var b: [5]u8 = undefined;
        for (e.tmoves[0..e.tlen]) |m| w.print(" {s}", .{chess.moveText(m, &b)}) catch {};
        w.writeAll("\n") catch {};
        var dir = Io.Dir.cwd().openDir(e.io, dir_path, .{}) catch return;
        defer dir.close(e.io);
        dir.writeFile(e.io, .{ .sub_path = fname, .data = w.buffered() }) catch {};
    }

    fn writeFault(e: *Engine, err: anyerror) void {
        const dir_path = e.stats_dir orelse return;
        if (e.notes_len > 16) return;
        var name: [96]u8 = undefined;
        const now = Io.Timestamp.now(e.io, .awake).nanoseconds;
        const fname = std.fmt.bufPrint(&name, "fault-{d}-{x}.txt", .{ now, @intFromPtr(e) }) catch return;
        var body: [max_plies * 6 + 400]u8 = undefined;
        var w: Io.Writer = .fixed(&body);
        w.print("# {t} at ${X:0>4}, after {d} of {d} moves entered\n", .{ err, e.d.s.exit_pc, e.hist_len, e.tlen }) catch {};
        if (e.target.startpos) w.writeAll("position startpos") catch {} else w.print("position fen {s}", .{e.target.fen[0..e.target.fen_len]}) catch {};
        if (e.tlen != 0) w.writeAll(" moves") catch {};
        var b: [5]u8 = undefined;
        for (e.tmoves[0..e.tlen]) |m| w.print(" {s}", .{chess.moveText(m, &b)}) catch {};
        w.writeAll("\n") catch {};
        var dir = Io.Dir.cwd().openDir(e.io, dir_path, .{}) catch return;
        defer dir.close(e.io);
        dir.writeFile(e.io, .{ .sub_path = fname, .data = w.buffered() }) catch {};
    }

    /// `info string` lines with the branch counts of the shell and of the driver (decision 18).
    pub fn printBranches(e: *Engine) void {
        e.keepHits();
        e.d.hits = @splat(0);
        var line: [3000]u8 = undefined;
        var w: Io.Writer = .fixed(&line);
        w.writeAll("branches shell") catch {};
        for (e.hits, 0..) |h, i| w.print(" {t}={d}", .{ @as(Branch, @fromBackingInt(@intCast(i))), h }) catch {};
        e.info("{s}", .{w.buffered()});
        w = .fixed(&line);
        w.writeAll("branches driver") catch {};
        for (e.driver_hits, 0..) |h, i| w.print(" {t}={d}", .{ @as(drv.Branch, @fromBackingInt(@intCast(i))), h }) catch {};
        e.info("{s}", .{w.buffered()});
    }

    fn reject(e: *Engine, comptime fmt: []const u8, args: anytype) void {
        e.hit(.rejected);
        e.rejected = true;
        e.out.print("info string error: position rejected: " ++ fmt, args);
    }

    /// `position [startpos | fen <fen>] [moves ...]`.
    fn position(e: *Engine, words: *std.mem.TokenIterator(u8, .any)) void {
        var start: Start = .{};
        const first = words.next() orelse return e.reject("no position", .{});
        var fen_text: []const u8 = "";
        if (std.mem.eql(u8, first, "startpos")) {
            start.startpos = true;
        } else if (std.mem.eql(u8, first, "fen")) {
            start.startpos = false;
            // the FEN runs to "moves" or the end
            const rest = words.rest();
            const mi = std.mem.indexOf(u8, rest, " moves");
            fen_text = std.mem.trim(u8, if (mi) |i| rest[0..i] else rest, " \t");
            if (fen_text.len == 0 or fen_text.len > start.fen.len) return e.reject("bad FEN", .{});
            @memcpy(start.fen[0..fen_text.len], fen_text);
            start.fen_len = fen_text.len;
            words.* = std.mem.tokenizeAny(u8, if (mi) |i| rest[i..] else "", " \t");
        } else return e.reject("expected startpos or fen, found {s}", .{first});
        var pos = if (start.startpos) chess.Position.startpos() else chess.Position.fromFen(fen_text) catch |err|
            return e.reject("bad FEN ({t})", .{err});
        if (!start.startpos) {
            if (checkSetUp(&pos)) |why| return e.reject("{s}", .{why});
        }
        var moves: [max_plies]chess.Move = undefined;
        var n: usize = 0;
        if (words.next()) |kw| {
            if (!std.mem.eql(u8, kw, "moves")) return e.reject("expected moves, found {s}", .{kw});
            while (words.next()) |mt| {
                if (n == max_plies) return e.reject("more than {d} moves", .{max_plies});
                const m = pos.parseMove(mt) orelse return e.reject("illegal move {s}", .{mt});
                moves[n] = m;
                n += 1;
                pos = pos.after(m);
            }
        }
        e.rejected = false;
        e.target = start;
        @memcpy(e.tmoves[0..n], moves[0..n]);
        e.tlen = n;
        e.tpos = pos;
        e.enter() catch |err| e.failed(err);
    }

    fn failed(e: *Engine, err: anyerror) void {
        e.ready = false;
        if (err == error.Cancelled) return;
        e.hit(.machine_stopped);
        e.info("error: the machine stopped ({t} at ${X:0>4}); the next position rebuilds it", .{ err, e.d.s.exit_pc });
        e.note("machine stopped {t} at ${X:0>4}, after {d} of {d} moves entered", .{ err, e.d.s.exit_pc, e.hist_len, e.tlen });
        // The next position builds a new machine (power-on, New Game, the moves): a checkpoint may
        // hold the state that led here. A step 6 campaign saw IllegalMove on entering the same move
        // from the same checkpoint at three positions running (not yet traced; a stale make of
        // DEV-011 that writes through slot 0 without stopping the search would leave such a state).
        for (e.snaps) |*sn| sn.valid = false;
        e.writeFault(err);
        if (e.searching != null) {
            // It stopped inside a search (docs/DEVIATIONS.md DEV-011's stale PV move from an empty
            // square ends R with BadDispatch at EvalPiece $94AC): the search's `go` still gets its
            // one bestmove, $0800/$0801 if the shell's rules find it legal, else the guard's move;
            // a ponder search's is held as usual.
            e.hit(.fault_bestmove);
            e.faulted = true;
            defer e.faulted = false;
            searchEnd(e.d) catch {};
        }
    }

    /// Keeps the first few faults' descriptions for the counters file (`--stats-dir`).
    fn note(e: *Engine, comptime fmt: []const u8, args: anytype) void {
        if (e.notes_len == e.notes.len) return;
        const n = &e.notes[e.notes_len];
        const t = std.fmt.bufPrint(&n.text, fmt, args) catch n.text[0..];
        n.len = @intCast(t.len);
        e.notes_len += 1;
    }

    /// Brings the machine to the target: from the checkpoint at the longest common start of the game
    /// it holds and the target, then the remaining moves (Multi Move for all but the last).
    fn enter(e: *Engine) drv.Error!void {
        if (!e.start.eql(&e.target) or !e.sameBuild() or !e.snaps[0].valid) {
            try e.newBase();
        }
        var p: usize = 0;
        while (p < e.hist_len and p < e.tlen and e.hist[p].eql(e.tmoves[p])) p += 1;
        var best = p;
        while (!e.snaps[best].valid) best -= 1;
        if (!(e.ready and e.hist_len == best)) {
            e.hit(.restore_checkpoint);
            e.keepHits();
            e.pv.syncIv(&e.d.s.iv_applied);
            e.d.* = e.snaps[best].d;
            e.pv.rebaseIv(&e.d.s.iv_applied);
            e.d.hits = @splat(0);
            e.hist_len = best;
            // the checkpoints after this one belong to the game being left: the moves entered from
            // here make another (a valid checkpoint at ply i always holds the game hist[0..i])
            for (e.snaps[best + 1 ..]) |*sn| sn.valid = false;
            e.hpos = e.startPosition();
            for (e.hist[0..best]) |m| e.hpos = e.hpos.after(m);
            e.ready = true;
        }
        const rest = e.tmoves[best..e.tlen];
        if (rest.len == 0) return;
        e.ready = false;
        const d = e.d;
        e.continued = rest.len == 1 and best == e.hist_len and best != 0;
        if (e.continued) e.hit(.continue_game);
        if (rest.len > 1) {
            e.hit(.multi_move_entry);
            try d.multiMoveKey();
            for (rest[0 .. rest.len - 1]) |m| {
                try d.userMove(sq88(m.from), sq88(m.to), promoKey(m.promo));
                e.pushHist(m);
            }
            try d.multiMoveKey();
        }
        // The last move as the user enters it: the machine starts its reply search, which runs when
        // `go` comes (searchStart), then plays its move.
        const last = rest[rest.len - 1];
        e.hit(.user_move_entry);
        const moved = e.computerMoves();
        try d.userMove(sq88(last.from), sq88(last.to), promoKey(last.promo));
        e.pushHist(last);
        e.afterMachine(moved);
    }

    /// The settings the machine is built with are the current ones (Move Overhead and Ponder aside).
    fn sameBuild(e: *Engine) bool {
        var a = e.settings;
        var b = e.built;
        a.move_overhead = 0;
        b.move_overhead = 0;
        a.ponder = false;
        b.ponder = false;
        return std.meta.eql(a, b);
    }

    fn startPosition(e: *Engine) chess.Position {
        if (e.start.startpos) return chess.Position.startpos();
        return chess.Position.fromFen(e.start.fen[0..e.start.fen_len]) catch unreachable;
    }

    fn pushHist(e: *Engine, m: chess.Move) void {
        e.hist[e.hist_len] = m;
        e.hist_len += 1;
        e.hpos = e.hpos.after(m);
    }

    fn computerMoves(e: *Engine) u32 {
        return e.d.hits[@backingInt(drv.Branch.computer_move)];
    }

    /// After the machine's key or move handling returned: if it played a move of its own, record it
    /// and take a checkpoint (the machine waits in its main loop).
    fn afterMachine(e: *Engine, moved_before: u32) void {
        const d = e.d;
        if (e.computerMoves() != moved_before) {
            const m = moveOfBytes(d.reply_from, d.reply_to);
            if (e.hist_len >= max_plies or !e.hpos.isLegal(m)) {
                e.hit(.machine_diverged);
                e.ready = false; // the machine's game is not one the shell can follow: rebuilt next time
                return;
            }
            e.pushHist(m);
        }
        e.ready = true;
        if (d.s.ram[0x3B] & 0x20 == 0) {
            e.hit(.checkpoint_taken);
            e.snaps[e.hist_len] = .{ .valid = true, .d = d.* };
        }
    }

    /// The machine as `ucinewgame` leaves it, with the target's FEN set up: power-on, New Game
    /// (decision 17), the level menu to level 8 with Training off (decision 12) and the book as
    /// OwnBook says, Random as set, then Set Up and decision 22's adaptations.
    fn keepHits(e: *Engine) void {
        for (e.d.hits, 0..) |h, i| e.driver_hits[i] += h;
    }

    fn newBase(e: *Engine) drv.Error!void {
        e.hit(.new_base);
        e.keepHits();
        for (e.snaps) |*s| s.valid = false;
        e.hist_len = 0;
        e.start = e.target;
        e.hpos = e.startPosition();
        e.built = e.settings;
        const d = e.d;
        e.pv.syncIv(&d.s.iv_applied);
        d.* = Driver.init(e.runOptions());
        e.attachTree();
        e.pv.rebaseIv(&d.s.iv_applied);
        d.ctx = e;
        d.before_search = searchStart;
        d.after_search = searchEnd;
        d.on_observe = observe;
        try d.powerOn();
        try d.newGame();
        var kb: [11]u8 = undefined;
        const level = if (e.settings.level == 0) 8 else e.settings.level;
        try d.levelMenu(Driver.trainingLevelKeys(&kb, d.s.ram[0xBD], level, false, e.settings.own_book));
        if (e.settings.random) try d.randomKey();
        if (!e.target.startpos) {
            e.hit(.new_base_fen);
            try e.setUpFen();
        }
        try d.idle();
        if (e.settings.level != 0 or e.settings.original_speed) {
            // Fix the panel phase at New Game. Checkpoints carry it with the side clocks.
            d.s.ram[0x3D] = @truncate(e.settings.seed >> 13);
            d.s.ram[0x3E] = 2;
            d.s.ram[0x31] = 7;
            d.s.ram[0x251] = @truncate(e.settings.seed >> 21);
            d.s.ram[0x252] = @truncate(e.settings.seed >> 29);
            d.s.next_irq = 8192 - (e.settings.seed & 8191);
        }
        e.snaps[0] = .{ .valid = true, .d = d.* };
        e.ready = true;
    }

    fn runOptions(e: *Engine) Options {
        var o = Options.golden_baseline;
        o.rng = true; // the seeded source stands in for $0251 at both reads
        o.book_bounds = true; // DEV-027: reject stale book indices before selection ($A086).
        o.fix_killer_double_push = e.settings.fix_bugs;
        o.fix_king_passed_pawn_branch = e.settings.fix_bugs;
        if (e.test_without_fixes) {
            o.dev011 = false; // tests: the original's fault (decision 27, DEV-011)
            o.epmark = false; // and its refusal (decision 28, DEV-020)
        }
        return o;
    }

    /// Set Up with the FEN's men (White's then Black's, each by square a1..h8), Change Color for
    /// Black to move, then decision 22's adaptations (docs/UCI.md, class F).
    fn setUpFen(e: *Engine) drv.Error!void {
        const pos = chess.Position.fromFen(e.target.fen[0..e.target.fen_len]) catch unreachable;
        var men: [32]drv.Man = undefined;
        var n: usize = 0;
        for ([_]chess.Color{ .white, .black }) |c| {
            for (pos.board, 0..) |pc, i| {
                if (pc.kind == .none or pc.color != c) continue;
                men[n] = .{ .piece = manOf(pc), .square = sq88(@intCast(i)) };
                n += 1;
            }
        }
        const d = e.d;
        try d.setUp(men[0..n]);
        if (pos.side == .black) {
            e.hit(.new_base_fen_black);
            try d.changeColor();
        }
        const r = &d.s.ram;
        // Castling (decision 38): a right the FEN does not give is lost ($022D bit), wherever its
        // king and rook stand, as the original's own move handling leaves it in the game that
        // reached the position (sub_F246). A king off its home square that steps back inside the
        // search then cannot castle. Set Up leaves the mask clear, which is the field KQkq.
        const rights = [_]struct { bit: u4, mask: u8 }{
            .{ .bit = chess.castle_wk, .mask = 0x80 },
            .{ .bit = chess.castle_wq, .mask = 0x40 },
            .{ .bit = chess.castle_bk, .mask = 0x20 },
            .{ .bit = chess.castle_bq, .mask = 0x10 },
        };
        for (rights) |c| {
            if (pos.castling & c.bit == 0) {
                e.hit(.fen_castling_lost);
                r[0x022D] |= c.mask;
            }
        }
        // En passant: the double step that made it, as the last history entry (sub_F20C, sub_F144:
        // $0400 the from-square with bit 7 for a Black man, $04FF the to-square, $05FE = 6, no capture)
        if (pos.ep) |ep| {
            e.hit(.fen_en_passant);
            const black_moved = pos.side == .white;
            const to: u6 = if (black_moved) ep - 8 else ep + 8;
            const from: u6 = if (black_moved) ep + 8 else ep - 8;
            r[0x0236] = 1;
            r[0x0401] = sq88(from) | (if (black_moved) @as(u8, 0x80) else 0);
            r[0x0500] = sq88(to);
            r[0x05FF] = 0x06;
        }
        // The move number (decisions 25 and 30): $1C as the game would have left it, by the
        // original's own rule (moveCounter). No move number, or 0, leaves Set Up's 0.
        if (pos.fullmove_given and pos.fullmove != 0) {
            e.hit(.fen_move_number);
            r[0x1C] = moveCounter(pos.fullmove, pos.side == .black);
        }
        // The halfmove clock: $07EF runs one ahead after an irreversible move (decision 22)
        if (pos.halfmove != 0) e.hit(.fen_halfmove);
        r[0x07EF] = if (pos.halfmove == 0) 0 else @intCast(@min(pos.halfmove +| 1, 0xFF));
    }

    // ---------------------------------------------------------------- go

    fn go(e: *Engine, l: Limits) void {
        e.t0 = Io.Timestamp.now(e.io, .awake);
        if (e.rejected) {
            e.hit(.go_rejected);
            return e.out.print("bestmove 0000", .{});
        }
        var legal: chess.MoveList = .{};
        e.tpos.legalMoves(&legal);
        if (legal.len == 0) {
            e.hit(.go_no_legal_move);
            e.out.print("info depth 0 score {s} 0", .{if (e.tpos.inCheck(e.tpos.side)) "mate" else "cp"});
            return e.out.print("bestmove 0000", .{});
        }
        e.pending = l;
        e.stop.store(false, .monotonic);
        e.enterAndGo() catch |err| {
            e.failed(err);
            if (err == error.IllegalMove and e.pending != null and checkSetUp(&e.tpos) == null) {
                // The machine refused a move the rules allow: its side had more than the 78 moves
                // the original's list holds ($90D3; DEV-024). Set the position up instead, so that
                // it is searched; the game behind it is lost to the machine.
                e.hit(.refused_set_up);
                e.info("the position is entered with Set Up instead", .{});
                e.target = .{ .startpos = false };
                e.target.fen_len = e.tpos.writeFen(&e.target.fen).len;
                e.tlen = 0;
                e.enterAndGo() catch |err2| e.failed(err2);
            }
        };
        if (e.pending != null) {
            // no search ran (the machine stopped): answer from the shell's own rules
            e.hit(.go_no_search);
            e.pending = null;
            var buf: [5]u8 = undefined;
            e.out.print("bestmove {s}", .{chess.moveText(legal.moves[0], &buf)});
        }
    }

    /// Enters the target where the machine does not hold it, and runs the search for `pending`.
    fn enterAndGo(e: *Engine) drv.Error!void {
        if (!(e.ready and e.hist_len == e.tlen and e.start.eql(&e.target) and e.sameBuild())) {
            try e.enter();
            if (e.pending == null) return; // `enter` parked and the search ran
        }
        // The machine waits in its main loop with the target entered: the Go key (sub_F416).
        e.ready = false;
        e.hit(.go_key);
        const moved = e.computerMoves();
        try e.d.goKey();
        e.afterMachine(moved);
    }

    /// Driver hook: a search for a move is about to start. Waits for `go` (parked), or gives it up
    /// for any other command.
    fn searchStart(d: *Driver) drv.Error!void {
        const e: *Engine = @ptrCast(@alignCast(d.ctx.?));
        var lim = e.pending;
        while (lim == null) {
            const line = e.q.pop(&e.cmd_buf) orelse return error.Cancelled;
            const verb = verbOf(line);
            if (std.mem.eql(u8, verb, "go")) {
                var w = std.mem.tokenizeAny(u8, line, " \t");
                _ = w.next();
                const l = parseGo(&w);
                e.t0 = Io.Timestamp.now(e.io, .awake);
                if (e.rejected) {
                    e.hit(.park_rejected_go);
                    e.out.print("bestmove 0000", .{});
                    continue;
                }
                var legal: chess.MoveList = .{};
                e.tpos.legalMoves(&legal);
                if (legal.len == 0) {
                    e.hit(.park_no_move_go);
                    e.out.print("bestmove 0000", .{});
                    continue;
                }
                e.hit(.park_go);
                lim = l;
            } else if (std.mem.eql(u8, verb, "stop") or verb.len == 0) {
                continue;
            } else if (std.mem.eql(u8, verb, "isready") or std.mem.eql(u8, verb, "debug")) {
                e.handle(line);
            } else {
                e.hit(.park_cancel);
                e.q.pushFront(line);
                return error.Cancelled;
            }
        }
        e.pending = null;
        const l = lim.?;
        e.searching = l;
        e.busy.store(true, .seq_cst);
        e.answerReady();
        e.stop.store(false, .monotonic);
        e.abandon.store(false, .monotonic);
        const s = &d.s;
        s.extended_depth = s.tree != null and e.settings.extended_depth;
        if (e.settings.level != 0) {
            s.opts.timer = false;
            s.opts.stop8291 = false;
            s.opts.stopnow = !e.settings.original_speed;
        }
        if (e.settings.original_speed) {
            s.beginPacing(@intCast((s.cycles + 8192 - s.next_irq) % 8192));
            s.pace = paceSearch;
        }
        s.timer_stop = false;
        s.slices = 0;
        e.panel_start = s.cycles;
        const cap = s.iterationLimit() + 1;
        s.opts.depth_cap = @intCast(std.math.clamp(l.depth orelse cap, 1, cap));
        e.node_limit = if (l.nodes) |n| @max(n, 1) else std.math.maxInt(u64);
        s.stop_request = &e.abandon;
        s.replay_poll = replayPoll;
        s.rng_source = &e.rng;
        e.setRootFilter();
        e.makes0 = s.makes;
        e.pv.syncIv(&s.iv_applied);
        e.pv.search_seen = 0;
        e.pv.dev011_at_start = s.iv_applied[8];
        e.seldepth = 0;
        e.last_depth = 1;
        e.currmovenumber = 0;
        e.last_progress = s.makes;
        e.startTimeManager(l);
        // a `stop` or `ponderhit` that came for this search before it started
        const early = e.q.pendingFlags();
        const limited = l.depth != null or l.nodes != null or l.movetime != null or l.wtime != null or l.btime != null or
            (e.settings.level != 0 and e.settings.level != 8);
        e.endless.store(l.infinite or l.ponder or !limited, .seq_cst);
        const orphan = e.input_ended.load(.seq_cst) and e.endless.load(.seq_cst);
        if (early.stop or orphan or e.quitting.load(.monotonic)) {
            e.hit(.early_stop);
            e.stop.store(true, .monotonic);
        }
        if (early.ponderhit) {
            e.hit(.early_ponderhit);
            e.ponderhit.store(true, .monotonic);
            e.hit_ns.store(nowNs(e.io));
        }
        e.stats.searches += 1;
        if (e.test_hook) |h| h(e, true);
    }

    /// Answers the `isready` lines that reached the queue behind a `go` before the search was seen to
    /// run. Both threads call it: the engine once `busy` is set, the UCI thread once the line is queued.
    fn answerReady(e: *Engine) void {
        for (0..e.q.takeReady()) |_| e.out.print("readyok", .{});
    }

    /// Driver hook: the search has ended. Reports, holds `go infinite` until `stop`, prints `bestmove`.
    fn searchEnd(d: *Driver) drv.Error!void {
        const e: *Engine = @ptrCast(@alignCast(d.ctx.?));
        const s = &d.s;
        if (s.paced) {
            _ = e.waitForCycles();
            s.paced = false;
            s.pace = null;
            s.i = true;
        } else if (e.settings.level != 0) {
            e.clockPanel();
        }
        if (e.test_hook) |h| h(e, false);
        if (e.fast_engine) |f| {
            if (f.fallbacks != e.handovers_seen) {
                e.info("the reference engine took over {d} iteration(s) of this search", .{f.fallbacks - e.handovers_seen});
                e.handovers_seen = f.fallbacks;
            }
        }
        s.make_limit = std.math.maxInt(u64);
        s.stop_request = null;
        s.replay_poll = null;
        s.rng_source = null;
        s.root_exclude_len = 0;
        e.pv.syncIv(&s.iv_applied);
        e.pv.endSearch(s.iv_applied[8], e.faulted);
        const l = e.searching orelse Limits{};
        if (e.report) e.reportIteration(true);
        e.searching = null;
        defer e.endless.store(false, .seq_cst);
        const cap = s.iterationLimit() + 1;
        if (s.iter_checks >= cap and s.opts.depth_cap == cap) e.stats.cap += 1;
        s.extended_depth = false;
        if (d.last_end == .ended and s.ram[0x38] & 0x01 != 0 and s.iter_checks < s.opts.depth_cap) e.stats.level8_stops += 1;
        if (e.pondering and e.ponderhit.load(.monotonic)) e.pondering = false;
        if ((l.infinite or e.pondering) and !e.stop.load(.monotonic)) {
            e.hit(if (e.pondering) .hold_ponder else .hold_infinite);
            while (true) {
                const line = e.q.pop(&e.cmd_buf) orelse break;
                const verb = verbOf(line);
                if (std.mem.eql(u8, verb, "stop")) break;
                if (std.mem.eql(u8, verb, "ponderhit")) {
                    e.pondering = false;
                    if (!l.infinite) break;
                    continue;
                }
                if (std.mem.eql(u8, verb, "quit")) {
                    e.q.pushFront(line);
                    break;
                }
                if (verb.len == 0) continue;
                // an option takes effect at the next position: it does not release the move
                if (std.mem.eql(u8, verb, "debug") or std.mem.eql(u8, verb, "isready") or
                    std.mem.eql(u8, verb, "setoption") or std.mem.eql(u8, verb, "uci"))
                {
                    e.handle(line);
                    continue;
                }
                if (std.mem.eql(u8, verb, "go")) continue; // a go during a search: ignored
                // anything else ends the hold, as a stop would, and is handled after it
                e.q.pushFront(line);
                break;
            }
        }
        // The move: $0800/$0801, guarded by the shell's rules (AGENTS.md section 9.3)
        const pos = &e.tpos;
        var best = moveOfBytes(s.ram[0x0800], s.ram[0x0801]);
        var buf: [5]u8 = undefined;
        if (!pos.isLegal(best)) {
            var bb: [5]u8 = undefined;
            const was = chess.moveText(best, &bb);
            e.hit(if (e.faulted) .fault_move_replaced else .net_replaced);
            best = e.firstLegalRootMove() orelse blk: {
                e.hit(.net_root_fallback);
                var l2: chess.MoveList = .{};
                pos.legalMoves(&l2);
                break :blk l2.moves[0];
            };
            e.info("the search's move {s} is illegal here; playing {s} (AGENTS.md 9.3)", .{ was, chess.moveText(best, &buf) });
            e.note("guard: the search's move {s} illegal after {d} moves, played {s}", .{ was, e.tlen, chess.moveText(best, &buf) });
        }
        const bt = chess.moveText(best, &buf);
        @memcpy(e.last_best[0..bt.len], bt);
        e.last_best_len = bt.len;
        const ponder = moveOfBytes(s.ram[0x0802], s.ram[0x0803]);
        const after = pos.after(best);
        var pb: [5]u8 = undefined;
        if (!e.faulted and (s.ram[0x0802] | s.ram[0x0803]) != 0 and after.isLegal(ponder)) {
            e.hit(.ponder_printed);
            e.out.print("bestmove {s} ponder {s}", .{ bt, chess.moveText(ponder, &pb) });
        } else e.out.print("bestmove {s}", .{bt});
        e.busy.store(false, .monotonic);
        e.pondering = false;
        e.predicted = if (!e.faulted and (s.ram[0x0802] | s.ram[0x0803]) != 0) moveOfBytes(s.ram[0x0802], s.ram[0x0803]) else null;
        e.expect_next = if (!e.faulted and s.ram[0x0201] >= 3) moveOfBytes(s.ram[0x0804], s.ram[0x0805]) else null;
        if (l.wtime != null or l.btime != null) {
            const x: u64 = (if (e.tpos.side == .white) l.wtime else l.btime) orelse 0;
            // the engine's own time for the move: from `go`, or from `ponderhit` after a ponder
            // search (the time before it was the opponent's); a ponder miss used none
            const hit_at = e.hit_ns.load();
            const used: ?u64 = if (!l.ponder) e.elapsedMs() else if (hit_at != 0) (nowNs(e.io) -| hit_at) / 1_000_000 else null;
            if (x > 0) if (used) |u| {
                e.stats.max_share_permille = @max(e.stats.max_share_permille, u * 1000 / x);
            };
            e.stats.min_clock_ms = @min(e.stats.min_clock_ms, x);
        }
        // The machine plays $0800/$0801 itself (sub_FDC3). The game it holds then has the engine's
        // move as the shell plays it; if the net replaced the move, the machine's game differs and
        // is rebuilt at the next `position`.
    }

    /// The root filter (AGENTS.md section 9.3 item 1): every move the shell's rules generate for the
    /// side to move and find illegal is rejected by the pre-scan as the original rejects a move
    /// that leaves its king in check ($8750, the shell switch ROOTFILTER). For a move the original
    /// also rejects this changes nothing; it removes the ones it does not (DEV-007's en passant), so
    /// they never enter the root list, nor the book's candidates, which come from it ($A0BB).
    fn setRootFilter(e: *Engine) void {
        const s = &e.d.s;
        s.root_exclude_len = 0;
        s.opts.root_filter = e.root_filter;
        if (!e.root_filter) return;
        var pseudo: chess.MoveList = .{};
        e.tpos.pseudoMoves(&pseudo);
        for (pseudo.slice()) |m| {
            if (e.tpos.isLegal(m)) continue;
            if (s.root_exclude_len == s.root_exclude.len) break;
            const promo: u8 = switch (m.promo) {
                .none => 0xFF,
                .queen => 0x00,
                .rook => 0x08,
                .bishop => 0x80,
                else => 0x88,
            };
            s.root_exclude[s.root_exclude_len] = .{ sq88(m.from), sq88(m.to), promo };
            s.root_exclude_len += 1;
        }
        e.hit(.root_filter_set);
        if (s.root_exclude_len != 0) e.hit(.root_filter_moves);
    }

    fn firstLegalRootMove(e: *Engine) ?chess.Move {
        const r = &e.d.s.ram;
        const n = r[0x24];
        var k: u16 = 0;
        while (k < n) : (k += 1) {
            const i = r[0x0B6F + k];
            const m = moveOfBytes(r[0x0837 + @as(u16, i)], r[0x08AF + @as(u16, i)]);
            if (e.tpos.isLegal(m)) return m;
        }
        return null;
    }

    // ---------------------------------------------------------------- reporting (observation only)

    /// The time manager for this search (docs/UCI_TIME.md sections 2-4, 10): its limits, and
    /// StartSearch with the expected move (the previous search's PV move 3, when the opponent
    /// played its predicted reply in a continued game), the opponent's last move and the number of
    /// legal moves.
    fn startTimeManager(e: *Engine, l: Limits) void {
        e.pondering = l.ponder;
        e.ponderhit.store(false, .monotonic);
        e.hit_ns.store(0);
        e.completed_depth = 0;
        e.completed_score = 0;
        e.fails = 0;
        e.since_poll = 0;
        e.tc = .{ .stable_margin = 0x40, .trouble_margin = 0x80 };
        var limits = l;
        e.reserve_ms = null;
        if (e.settings.level != 0) {
            // Tournament clocks leave a safety reserve. The ROM allocates the move.
            if (if (e.tpos.side == .white) l.wtime else l.btime) |ms| {
                e.reserve_ms = @intCast(@max(1, tcm.reserveCap(ms, e.settings.move_overhead)));
            }
            limits.wtime = null;
            limits.btime = null;
            const ceiling = [_]u64{ 0, 5000, 10000, 0, 0, 180000, 300000, 600000, 0 };
            const top = ceiling[e.settings.level];
            e.level_limit_ms = if (top == 0) 0 else @max(1, top -| e.settings.move_overhead);
        }
        e.tc.setLimits(tcLimits(limits, e.settings.move_overhead));
        var expected: ?tcm.Expected = null;
        var previous_to: ?u8 = null;
        if (e.tlen != 0) {
            const last = e.tmoves[e.tlen - 1];
            previous_to = last.to;
            if (e.continued and e.predicted != null and e.predicted.?.eql(last) and e.expect_next != null)
                expected = .{ .move = tcMove(e.expect_next.?), .to = e.expect_next.?.to };
        }
        var legal: chess.MoveList = .{};
        e.tpos.legalMoves(&legal);
        e.tc.start(if (e.tpos.side == .white) .white else .black, expected, previous_to, @intCast(@min(legal.len, 255)));
        if (expected != null) e.hit(.expected_move);
    }

    fn elapsedMs(e: *Engine) u64 {
        if (e.test_clock) |c| return c(e);
        return e.elapsedNs() / 1_000_000;
    }

    /// At native speed the same lifted IRQ sees the wall clock, independent of
    /// how many moves F or R searched. Keep its phase across moves and takebacks.
    fn clockPanel(e: *Engine) void {
        const s = &e.d.s;
        const ns = if (e.test_clock != null) e.elapsedMs() * 1_000_000 else e.elapsedNs();
        const until = e.panel_start + ns / 250;
        while (s.next_irq <= until) {
            s.next_irq += 8192;
            @import("../ref/gen_irq.zig").run(s);
        }
        s.cycles = until;
    }

    fn levelExpired(e: *Engine, elapsed: u64) bool {
        if (e.settings.level == 0) return false;
        if (!e.settings.original_speed) e.clockPanel();
        if (e.d.s.timer_stop or (e.level_limit_ms != 0 and elapsed >= e.level_limit_ms)) return true;
        if (e.reserve_ms) |ms| {
            if (!e.pondering and elapsed >= ms) {
                e.reserve_ms = null;
                e.info("Level stopped to protect the GUI clock", .{});
                return true;
            }
        }
        return false;
    }

    /// Pace the live search, including the pre-scan, so stop and movetime see
    /// only the work available by that point. One cycle at 4 MHz takes 250 ns.
    fn waitForCycles(e: *Engine) bool {
        const s = &e.d.s;
        const target = s.cycles * 250;
        while (!e.stop.load(.monotonic)) {
            const now = e.elapsedNs();
            const elapsed = now / 1_000_000;
            if (e.pondering and e.ponderhit.load(.monotonic)) e.pondering = false;
            if (e.levelExpired(elapsed)) return true;
            const trouble = e.completed_depth > 0 and @as(u16, s.ram[0x25]) + 2 <= s.ram[0x24] and
                e.tc.rootTroubleOf(e.completed_depth, e.completed_score, rootScore(&s.ram));
            if (e.tc.shouldStopInSearch(@intCast(elapsed), s.makes - e.makes0, trouble, e.pondering)) return true;
            if (now >= target) return false;
            Io.sleep(e.io, .fromNanoseconds(@min(target - now, 2_048_000)), .awake) catch return true;
        }
        return true;
    }

    fn paceSearch(s: *drv.State) bool {
        const d: *Driver = @fieldParentPtr("s", s);
        const e: *Engine = @ptrCast(@alignCast(d.ctx.?));
        if (!e.waitForCycles()) return false;
        // Finish the pre-scan without waiting if necessary to get a legal move.
        if (e.completed_depth == 0) {
            e.stop.store(true, .monotonic);
            return false;
        }
        return true;
    }

    fn rootScore(ram: *const [0x1000]u8) i32 {
        return ((@as(i32, ram[0x09F6]) << 8) | ram[0x0A0C]) - 0x8000;
    }

    /// Observation only (it may set the stop request and the depth cap, which is what the time
    /// manager writes: docs/UCI_TIME.md section 1).
    /// The clock and the stop at a legal make ($875A): `ponderhit`, the clock every 1,024 makes,
    /// the node limit and `stop`. Also run for the makes R replays after F has handed it a search
    /// (`replayPoll`), which the observer does not see a second time.
    fn pollMake(e: *Engine) void {
        const s = &e.d.s;
        const ram = &s.ram;
        if (e.pondering and e.ponderhit.load(.monotonic)) {
            e.pondering = false;
            e.hit(.ponderhit_in_search);
        }
        // The clock every 1,024 legal makes (D2), never in the pre-scan (section 5.4)
        e.since_poll += 1;
        if (e.since_poll >= 1024) {
            e.since_poll = 0;
            if (ram[0x21] >= 1) {
                const trouble = e.completed_depth > 0 and @as(u16, ram[0x25]) + 2 <= ram[0x24] and
                    tcm.rootTrouble(e.completed_depth, e.completed_score, rootScore(ram), e.tc.trouble_margin);
                const elapsed = e.elapsedMs();
                if (e.levelExpired(elapsed)) e.abandon.store(true, .monotonic);
                if (e.tc.shouldStopInSearch(@intCast(elapsed), s.makes - e.makes0, trouble, e.pondering)) {
                    e.hit(.time_stop_in_iteration);
                    e.stats.time_stops_in += 1;
                    e.stop.store(true, .monotonic); // acted on by this make's test (State.onMake)
                }
            }
        }
        // A stop asked for is acted on at this make, unless it is the pre-scan's (section 5.4)
        if (ram[0x21] >= 1) {
            if (s.makes - e.makes0 >= e.node_limit) e.stop.store(true, .monotonic);
            if (e.stop.load(.monotonic)) e.abandon.store(true, .monotonic);
        }
    }

    /// `State.replay_poll`: a legal make of R's replay of a search F began.
    fn replayPoll(s: *drv.State) void {
        const d: *Driver = @ptrCast(@alignCast(s.observer_ctx.?));
        const e: *Engine = @ptrCast(@alignCast(d.ctx.?));
        if (e.searching == null) return;
        e.pollMake();
    }

    fn observe(d: *Driver, what: drv.Observation, r: drv.Regs) void {
        const e: *Engine = @ptrCast(@alignCast(d.ctx.?));
        if (e.searching == null) return;
        const s = &d.s;
        const ram = &s.ram;
        switch (what) {
            .make => {
                e.pollMake();
                if (e.report) e.reportMake();
                if (e.track) |f| f(e);
            },
            // counting only (decision 27's scope): the kind of each stale PV move played
            .pv_play => if (r.x >= 2) {
                const cat = pvstale.classify(ram, r.x);
                e.pv.play(cat);
                // the position commands that reach a king capture (counting only)
                if ((cat == .own_king or cat == .enemy_king) and e.pv.kingcap_files < 8) {
                    e.pv.kingcap_files += 1;
                    e.writePosition("kingcap", @tagName(cat), ram[0x27]);
                }
            },
            .fail_low => e.fails +|= 1,
            .fail_high => {
                if (ram[0x22] <= 1) e.fails +|= 1;
            },
            .iter_check => {
                // An iteration boundary: iteration iter_checks has been completed (0: the pre-scan),
                // UCI depth iter_checks + 1. The end-of-iteration test; then the clock at the
                // iteration's start (D2), both stopping here, where Training would (section 5.4).
                e.at_boundary = true;
                defer e.at_boundary = false;
                const depth: u16 = @as(u16, s.iter_checks) + 1;
                const score = rootScore(ram);
                const it: tcm.Iteration = .{
                    .depth = depth,
                    .score = score,
                    .best_move = tcMove(moveOfBytes(ram[0x0800], ram[0x0801])),
                    .fail_high_low = e.fails,
                    .nodes = s.makes - e.makes0,
                    .elapsed_ms = @intCast(e.elapsedMs()),
                    .pondering = e.pondering,
                    .mate_moves = mateMoves(ram[0x09F6]),
                };
                e.fails = 0;
                e.completed_depth = depth;
                e.completed_score = score;
                const expired = e.levelExpired(@intCast(it.elapsed_ms));
                var stop = e.tc.shouldStopAfterIteration(it) or expired;
                if (!stop and e.tc.shouldStopInSearch(it.elapsed_ms, it.nodes, false, e.pondering)) {
                    stop = true;
                }
                if (expired or (stop and e.tc.limits.kind != .depth)) {
                    e.hit(.time_stop_at_boundary);
                    e.stats.time_stops_boundary += 1;
                    s.opts.depth_cap = s.iter_checks + 1;
                } else if (e.stop.load(.monotonic) or s.makes - e.makes0 >= e.node_limit) {
                    // a stop or node limit reached in the pre-scan (or as an iteration ends): here
                    e.hit(if (s.iter_checks == 0) .stop_after_prescan else .stop_at_boundary);
                    s.opts.depth_cap = s.iter_checks + 1;
                }
            },
            .after_iteration => {
                if (e.report) e.reportIteration(false);
                e.currmovenumber = 0;
            },
            else => {},
        }
    }

    fn reportMake(e: *Engine) void {
        const s = &e.d.s;
        const ram = &s.ram;
        const ply = ram[0x22];
        if (ply > e.seldepth) e.seldepth = ply;
        if (ply == 1) {
            e.currmovenumber += 1;
            // only once the search has made 2^20 legal makes: a short search's root moves would be
            // most of its output (and of a fast game's cost); counted in makes, not by the clock,
            // so the output stays deterministic (docs/UCI_TIME.md section 10)
            if (s.makes - e.makes0 >= currmove_from) {
                const m = moveOfBytes(ram[0x55], ram[0x6A]);
                var buf: [5]u8 = undefined;
                e.out.print("info currmove {s} currmovenumber {d}", .{ chess.moveText(m, &buf), e.currmovenumber });
            }
        }
        if (s.makes - e.last_progress >= 1 << 20) {
            e.last_progress = s.makes;
            const ns = e.elapsedNs();
            const nodes = s.makes - e.makes0;
            e.out.print("info nodes {d} nps {d} time {d}", .{ nodes, nps(nodes, ns), ns / 1_000_000 });
        }
    }

    fn elapsedNs(e: *Engine) u64 {
        const now = Io.Timestamp.now(e.io, .awake);
        const ns = e.t0.durationTo(now).nanoseconds;
        return if (ns < 0) 0 else @intCast(ns);
    }

    fn nps(nodes: u64, ns: u64) u64 {
        return if (ns == 0) 0 else @intCast(@as(u128, nodes) * 1_000_000_000 / ns);
    }

    /// `info depth ... pv ...` from the image: depth = the iteration ($21) + 1, the score $09F6:$0A0C,
    /// the PV $0800 + 2i ($0201 moves), cut at its first move that is illegal by the shell's rules.
    fn reportIteration(e: *Engine, final: bool) void {
        const ram = &e.d.s.ram;
        // An iteration k ends at $81D4 with $21 = k: depth k + 1. At the end of the search $21 may
        // already count the next iteration ($81C1), so the final line repeats the last depth.
        if (!final) e.last_depth = @as(u32, ram[0x21]) + 1;
        const depth = e.last_depth;
        const ns = e.elapsedNs();
        const nodes = e.d.s.makes - e.makes0;
        var line: [1200]u8 = undefined;
        var w: Io.Writer = .fixed(&line);
        w.print("info depth {d} seldepth {d} score ", .{ depth, e.seldepth }) catch {};
        scoreText(&w, ram[0x09F6], ram[0x0A0C]) catch {};
        w.print(" nodes {d} nps {d} time {d} pv", .{ nodes, nps(nodes, ns), ns / 1_000_000 }) catch {};
        var pos = e.tpos;
        const n = @min(ram[0x0201], 28);
        if (n == 0) {
            // no PV line (a stop in the pre-scan): the stored best move
            const m = moveOfBytes(ram[0x0800], ram[0x0801]);
            var buf: [5]u8 = undefined;
            if (pos.isLegal(m)) w.print(" {s}", .{chess.moveText(m, &buf)}) catch {};
        }
        var i: u16 = 0;
        while (i < n) : (i += 1) {
            const m = moveOfBytes(ram[0x0800 + 2 * i], ram[0x0801 + 2 * i]);
            if (!pos.isLegal(m)) break;
            var buf: [5]u8 = undefined;
            w.print(" {s}", .{chess.moveText(m, &buf)}) catch break;
            pos = pos.after(m);
        }
        e.out.print("{s}", .{w.buffered()});
    }
};

/// `cp N` (raw - $8000) * 100 / 256, or `mate N`: a root score of $10000 - (p << 8) is a mate at ply p
/// for the side to move (docs/arch/30-search-root.md, $87D8), p << 8 a mate against it; N = p / 2
/// (the Pre-Scan Heuristic scores a mate in one $FDxx: root_79_moves_depth2, `fd41`).
pub fn scoreText(w: *Io.Writer, hi: u8, lo: u8) !void {
    if (hi >= 0xE0) return w.print("mate {d}", .{@max(1, (0x100 - @as(u32, hi)) / 2)});
    if (hi < 0x20) return w.print("mate -{d}", .{@max(1, @as(u32, hi) / 2)});
    const raw: i32 = (@as(i32, hi) << 8) | lo;
    return w.print("cp {d}", .{@divTrunc((raw - 0x8000) * 100, 256)});
}

/// What Set Up or decision 22 refuses in a FEN position, or null.
pub fn checkSetUp(p: *const chess.Position) ?[]const u8 {
    for ([_]chess.Color{ .white, .black }) |c| {
        const k = p.count(c, .king);
        if (k == 0) return "a side has no king";
        if (k > 1) return "a side has two kings";
        if (p.count(c, null) > 16) return "more than 16 men on a side";
        // Set Up's limits ($F78C: P 8, K 1, N R B 10, Q 9; sub_F760 at $F599)
        if (p.count(c, .pawn) > 8 or p.count(c, .queen) > 9 or p.count(c, .knight) > 10 or
            p.count(c, .bishop) > 10 or p.count(c, .rook) > 10) return "more men of a kind than Set Up accepts";
    }
    for (0..8) |f| {
        if (p.board[f].kind == .pawn or p.board[56 + f].kind == .pawn) return "a pawn on the first or last rank";
    }
    if (p.inCheck(chess.other(p.side))) return "the side not to move is in check";
    return null;
}

// ------------------------------------------------------------------------------------- the process

/// The UCI thread: reads commands until `quit` or the end of input, answers `isready` during a
/// search and passes `stop` on at once; everything else goes to the engine thread in order.
pub fn serve(e: *Engine, in: *Io.Reader) void {
    while (true) {
        const raw = in.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = in.discardDelimiterInclusive('\n') catch break;
                e.info("error: a line longer than {d} bytes is ignored", .{line_max});
                continue;
            },
            else => break,
        } orelse break;
        const line = clean(raw);
        if (line.len == 0) continue;
        if (line.len > line_max) {
            e.info("error: a line longer than {d} bytes is ignored", .{line_max});
            continue;
        }
        const verb = verbOf(line);
        if (std.mem.eql(u8, verb, "isready") and e.busy.load(.seq_cst)) {
            e.out.print("readyok", .{});
            continue;
        }
        // queued first, flagged second: a search starting in between finds the line (Queue.pendingFlags)
        e.q.push(line);
        if (std.mem.eql(u8, verb, "isready") and e.busy.load(.seq_cst)) e.answerReady();
        if (std.mem.eql(u8, verb, "quit")) e.quitting.store(true, .monotonic);
        if (std.mem.eql(u8, verb, "stop") or std.mem.eql(u8, verb, "quit")) e.stop.store(true, .monotonic);
        if (std.mem.eql(u8, verb, "ponderhit")) {
            e.hit_ns.store(nowNs(e.io));
            e.ponderhit.store(true, .monotonic);
        }
        if (std.mem.eql(u8, verb, "quit")) break;
    }
    // A GUI that has gone without a `quit` must not leave a search running for ever. A search with a
    // limit of its own ends by it, so that commands piped from a file give the same output every time.
    e.input_ended.store(true, .seq_cst);
    if (e.endless.load(.seq_cst)) e.stop.store(true, .monotonic);
    e.q.close();
}
