//! HAND-WRITTEN: R's game driver (docs/PHASE3_PLAN.md sections 3.1 and 3.3; Phase 3 step 4).
//!
//! The original runs two coroutines on one 6502 stack page: the search (EngineMain, its stack from
//! $01C0 down) and the user interface (its stack from $01FF down). The user interface resumes the
//! search with ResumeSearchStack ($F092-$F0AA, which starts EngineMain when $3A bit 4 is clear);
//! the interrupt hands the processor back ($F0AD-$F0BF). This driver is the user interface's part,
//! written by hand around R's lifted routines, in the original's order: power-on and New Game, the
//! level menu, Set Up, the keys that start a search (Go, Solve Mate), the user's move (sub_FC9C with
//! its legality run), the reply search and the computer's move (sub_FDC3), and the side flips
//! between them. Every routine below cites the ROM range it follows.
//!
//! What the driver reproduces, and how it is proved (src/ref_driver_test.zig against the golden
//! files): every byte outside UI_OWNED at every recorded checkpoint, the bytes of UI_OWNED that the
//! engine reads ($00-$02, $28/$29, $38 without bits 0-1, $3A, $3B, $0234), and the top of the user
//! interface's stack ($01F0-$01FF) and the clock page bytes the square tests can read off the board
//! (DEV-014, docs/OPEN_QUESTIONS.md Q11). The driver therefore pushes on the user interface's stack
//! what the original pushes, as far as the golden files show it to survive to a search: every JSR's
//! return address on the paths below, the registers ResumeSearchStack saves, and the PHA bytes.
//!
//! What it does not reproduce: the interrupt's own work (clocks $0180-$0186 and $0300-$0305, the
//! entropy $0251, LEDs, beeper, the key scan) and what the user interface writes while a search runs
//! (DEV-014). Its waits end at once: a key wait sees the key the caller gives, a tone wait ends, and
//! a search runs to its end inside the ResumeSearchStack that starts it. Pondering is the golden
//! baseline (decision 14): the original's ponder runs happen and are stopped at $8137 by PONDER, and
//! the user's move always takes the miss path (HIT). The paths the golden files and the generated
//! games never reach return error.NotModelled rather than guess.

const std = @import("std");
const state = @import("state.zig");
const g = @import("gen_index.zig");
const rom = @import("../rom.zig");

pub const State = state.State;
pub const Options = state.Options;
pub const Exit = state.Exit;
pub const Observation = state.Observation;
pub const Regs = state.Regs;

pub const Error = Exit || error{
    /// The user's move is not in the legality run's root list ($FCD5 BEQ $FD24).
    IllegalMove,
    /// Set Up refuses the position: a king count, both kings attacked, a pawn on the first or last
    /// rank, too many men of a kind ($F541-$F55D, $F599-$F5B4), or an occupied square.
    SetUpRejected,
    /// A user-interface path no golden recording or generated game reaches (`State.exit_pc`).
    NotModelled,
    /// The caller's `before_search` gave up the reply search (the UCI shell, on a new `position`).
    Cancelled,
};

/// The checkpoints of the golden files (tests/golden/README.md, `states.json` labels).
pub const Event = enum(u8) {
    run_entry,
    run_stop,
    run_end,
    book_select,
    book_rng,
    after_book,
    after_psh,
    after_iteration,
    game_move_before,
    game_move_after,
    side_flip_before,
    side_flip_after,
    end_check_before,
    end_check_after,
};

/// What an EngineMain run is (as the oracle classifies it, tools/oracle/oracle.py parse_runs).
pub const RunKind = enum(u8) {
    /// $3A bit 1: sub_FC42's legality run (PreScanRoot to the ply in $0234).
    legality,
    /// The search for a move.
    fresh,
    /// $38 bit 5 at $8137: the original's thinking on the opponent's time (PONDER stops it).
    ponder,
};

/// The key codes of the side panel ($32 with bit 7 set: TBL_KEYPAD_JMP $EEB6 index = code AND $0F;
/// in Set Up and the menus, the codes sub_F792 and sub_F816 compare).
pub const key = struct {
    pub const king: u8 = 0x80;
    pub const new_game: u8 = 0x81;
    pub const queen: u8 = 0x82; // also Training (level menu) and Random (main loop)
    pub const setup: u8 = 0x83;
    pub const bishop: u8 = 0x84;
    pub const change_color: u8 = 0x85;
    pub const knight: u8 = 0x86; // also Solve Mate (main loop)
    pub const clear_board: u8 = 0x87;
    pub const rook: u8 = 0x88; // also Book (level menu)
    pub const pawn: u8 = 0x8A;
    pub const set_level: u8 = 0x8C;
    pub const go: u8 = 0x8F;
};

/// A man for Set Up: the piece byte ($1x White, $2x Black; x = 0 P, 1 K, 2 N, 3 R, 4 B, 5 Q) and its
/// 0x88 square (row 0 = rank 8).
pub const Man = struct { piece: u8, square: u8 };

/// The driver's branches, counted for decision 18: hand-written code counts as verified only where a
/// test executes it (src/ref_driver_test.zig reports the ones never taken).
pub const Branch = enum(u8) {
    power_on,
    new_game,
    legality_run,
    fresh_run,
    ponder_run,
    resume_idle,
    user_move,
    user_castling_rook_wait,
    user_promotion_key,
    user_move_ponder_kept,
    user_move_ponder_cleared,
    user_f7fe_tone,
    user_f7fe_skip,
    side_flip_tone,
    side_flip_game_over,
    computer_move,
    computer_castling_rook_wait,
    computer_promotion_shown,
    computer_mate_display,
    computer_mate_mode,
    computer_mate_mode_dec,
    f7dc_tone,
    f7dc_skip,
    hook_f6f2,
    hook_e106,
    hook_f7dc,
    level_menu,
    level_changed,
    level_key_training,
    level_key_book_off,
    level_key_book_on,
    level_key_next,
    set_up,
    set_up_color,
    set_up_piece,
    set_up_square,
    set_up_white_attacked,
    change_color,
    go_key,
    solve_mate,
    solve_mate_next,
    random_key,
    move_60_message,
    multi_move_key,
    multi_move_search_not_run,
    multi_move_legality,
    game_over_legality,
    run_abandoned,
    main_loop_search_start,
};
pub const branch_count = @typeInfo(Branch).@"enum".field_names.len;

/// The user interface's call chains when it resumes the search for a reply (DEV-014): the return
/// addresses ResumeSearchStack's caller chain leaves from $01FF down. The square tests sub_C7F8 and
/// sub_C800 read $01F8-$01FF as BOARD_SLOT of the squares above rank 8 ($F0-$F7), so these values
/// enter the Pre-Scan Heuristic. What decides between the first two is $3A bit 2 (the clock-running
/// flag) at the user's move: sub_F7FE ($F7FE-$F80D) sets it and calls sub_FBEE ($F80A) only when it
/// is clear, and sub_F7DC ($F7DC-$F7EB) clears it, so after a computer's move (sub_FDC3 $FE10
/// sub_F7DC, then the side flip's sub_F7EC $FB28 -> sub_F7FE sets it again) the reply search starts
/// in sub_F7EF's tone ($F7FA), and after New Game or Set Up (bit 2 clear) in sub_F7FE's ($F80A).
pub const SearchStart = enum(u8) {
    /// $EE2D JSR sub_FC9C, $FD21 JMP sub_FB1B, $FB28 JSR sub_F7EC, $F7EC JSR sub_F7FE returns,
    /// $F7FA JSR sub_FBEE, $FBEE JSR sub_FBF3, $FC04 JSR ResumeSearchStack: $3A bit 2 was set.
    user_move,
    /// As `user_move`, but sub_F7FE's $F80A JSR sub_FBEE ($3A bit 2 was clear).
    user_move_clock_started,
    /// $EE1F JSR sub_EED6 (the Go key, sub_F416, or Solve Mate, sub_F4BA -> $F41C), $F426 JSR sub_F7FE,
    /// $F80A JSR sub_FBEE, $FBEE JSR sub_FBF3, $FC04 JSR ResumeSearchStack.
    go_key,
    /// The main loop's $EE6A JSR ResumeSearchStack: the Go key with $3A bit 2 already set (after
    /// Multi Move), so that sub_F7FE ($F426) has no tone and the search starts in the main loop.
    main_loop,
};

/// What each `SearchStart`'s JSRs leave on the stack, from $01FF down: each JSR pushes the address of
/// its own last byte (the return address minus one), high byte first; below them ResumeSearchStack's
/// X and Y ($F093, $F095).
pub const search_start_frames = [_][]const u16{
    &.{ 0xEE2F, 0xFB2A, 0xF7FC, 0xFBF0, 0xFC06 },
    &.{ 0xEE2F, 0xFB2A, 0xF7EE, 0xF80C, 0xFBF0, 0xFC06 },
    &.{ 0xEE21, 0xF428, 0xF80C, 0xFBF0, 0xFC06 },
    &.{0xEE6C},
};

/// The top of the user interface's stack as a search for a move starts. Decision 23 (DEV-014): for
/// the whole search the bytes the square tests read there hold what the original's own handling of
/// the game left when the search began, which is what the driver's pushes have left; this function
/// checks them against `search_start_frames` in Debug and ReleaseSafe.
pub fn uiStackAtSearchStart(d: *Driver, path: SearchStart) void {
    const frames = search_start_frames[@backingInt(path)];
    if (std.debug.runtime_safety) {
        var a: u16 = 0x01FF;
        for (frames) |pushed| {
            std.debug.assert(d.s.ram[a] == @as(u8, @truncate(pushed >> 8)));
            std.debug.assert(d.s.ram[a - 1] == @as(u8, @truncate(pushed)));
            a -= 2;
        }
        std.debug.assert(d.s.ram[a] == d.s.r.x and d.s.ram[a - 1] == d.s.r.y);
    }
}

pub const Driver = struct {
    /// R's state: the RAM image, the registers and SP. Between the driver's steps they are the user
    /// interface's (SP is the user interface's stack pointer).
    s: State,
    /// Called at every golden checkpoint (tests); may replace `s.ram`.
    on_event: ?*const fn (d: *Driver, ev: Event, pc: u16) void = null,
    /// The options of each EngineMain run (default: `s.opts`).
    run_options: ?*const fn (d: *Driver, kind: RunKind) Options = null,
    /// When set, a reply search is not run: `skip_search` is called instead (tests).
    skip_search: ?*const fn (d: *Driver) void = null,
    /// Called where a search for a move starts (a fresh run), before it runs: the UCI shell waits
    /// there for `go` and sets the run's options, limits and stop request; error.Cancelled gives the
    /// search up (the driver's state is then to be discarded).
    before_search: ?*const fn (d: *Driver) Error!void = null,
    /// Called when a search for a move has ended (at $8134, or abandoned), before the user interface
    /// goes on to play it: the UCI shell reports `bestmove` there.
    after_search: ?*const fn (d: *Driver) Error!void = null,
    /// Read-only: every observation of every run (the UCI shell's reporting).
    on_observe: ?*const fn (d: *Driver, what: Observation, r: Regs) void = null,
    /// How the last fresh run ended: at $8134, or abandoned at a legal make (`go nodes`, `stop`).
    last_end: enum { ended, abandoned } = .ended,
    ctx: ?*anyopaque = null,
    /// The kind of the last EngineMain run, and how many of each have run.
    last_kind: RunKind = .fresh,
    runs: [3]u32 = @splat(0),
    /// The computer's last move ($01/$02 at $FDD8-$FDDD: $0800/$0801).
    reply_from: u8 = 0,
    reply_to: u8 = 0,
    /// An error a user-interface hook met (the hook cannot return one).
    hook_error: ?Error = null,
    hits: [branch_count]u32 = @splat(0),
    /// The user interface waits in the main loop's key wait ($EE12 JSR sub_FBDC): the main loop has
    /// run and the wait has resumed the search coroutine once (`idle`).
    waiting: bool = false,

    pub fn init(opts: Options) Driver {
        const ram: [0x1000]u8 = @splat(0);
        var d: Driver = .{ .s = State.init(&ram, opts) };
        d.s.ui_hook = uiHook;
        return d;
    }

    inline fn hit(d: *Driver, b: Branch) void {
        d.hits[@backingInt(b)] += 1;
    }

    fn ev(d: *Driver, e: Event, pc: u16) void {
        if (d.on_event) |f| f(d, e, pc);
    }

    // ---------------------------------------------------------------- the user interface's stack

    fn push(d: *Driver, v: u8) void {
        d.s.push(v);
    }
    fn pull(d: *Driver) u8 {
        return d.s.pull();
    }
    /// The push of a JSR at `site` (its return address is `site + 3`).
    fn jsr(d: *Driver, site: u16) void {
        d.s.pushRet(site +% 3);
    }
    fn rts(d: *Driver) void {
        d.s.sp +%= 2;
    }
    /// PHA and PLA of the same byte: the byte is left below SP.
    fn phaPla(d: *Driver, v: u8) void {
        d.push(v);
        _ = d.pull();
    }

    /// A lifted routine, entered as the JSR at `site` enters it.
    fn call(d: *Driver, entry: *const fn (*State) Exit!void, site: u16) Error!void {
        d.s.pushRet(site +% 3);
        try entry(&d.s);
        try d.s.popRet(site +% 3, site);
        if (d.hook_error) |e| {
            d.hook_error = null;
            return e;
        }
    }

    fn rom8(addr: u16) u8 {
        return rom.read(addr);
    }

    // ---------------------------------------------------------------- the search coroutine

    /// ResumeSearchStack ($F092-$F0AA) called by the JSR at `site`, and the interrupt's return to the
    /// user interface ($F0AD-$F0BF): EngineMain runs to its end when $3A bit 4 is clear.
    fn rss(d: *Driver, site: u16) Error!void {
        d.rssEnter(site);
        if (d.s.ram[0x3A] & 0x10 == 0) {
            try d.engine();
        } else d.hit(.resume_idle);
        d.rssLeave();
    }

    fn rssEnter(d: *Driver, site: u16) void {
        d.jsr(site);
        d.push(d.s.r.x); // $F092 TXA / PHA
        d.push(d.s.r.y); // $F094 TYA / PHA
        d.s.ram[0x0232] = d.s.sp; // $F096 TSX / STX $0232
        d.s.ram[0x38] |= 0x80; // $F09E-$F0A2
    }

    fn rssLeave(d: *Driver) void {
        d.s.ram[0x38] &= 0x7F; // $F0B5-$F0B9
        d.s.sp +%= 2; // $F0BB PLA / TAY / PLA / TAX
        d.s.r.a = d.s.r.x;
        d.s.r.zn(d.s.r.x);
        d.rts();
    }

    /// One EngineMain run from the state as it stands, on the search's stack; the user interface's
    /// registers and SP are restored after it.
    fn engine(d: *Driver) Error!void {
        const kind: RunKind = if (d.s.ram[0x3A] & 0x02 != 0) .legality else if (d.s.ram[0x38] & 0x20 != 0) .ponder else .fresh;
        d.hit(switch (kind) {
            .legality => .legality_run,
            .fresh => .fresh_run,
            .ponder => .ponder_run,
        });
        const ui_sp = d.s.sp;
        const ui_r = d.s.r;
        const saved_opts = d.s.opts;
        if (d.run_options) |f| d.s.opts = f(d, kind);
        defer d.s.opts = saved_opts;
        if (kind == .fresh and d.s.ram[0x3B] & 0x20 != 0) {
            // Multi Move ($3B bit 5): the side flip's tone after a user's move resumes the search
            // coroutine with $3A bit 4 clear, so the original starts a search here, which $EE36-$EE3C
            // then abandons for the legality run of the next move ($EDF2). It runs only as long as
            // the tone (the interrupt's timing) and is not reproduced: the legality run's own entry
            // ($80C9-$8121) redoes everything such a run does before its first make. Pending owner
            // decision (the shell's move entry without a search).
            d.hit(.multi_move_search_not_run);
            return;
        }
        if (kind == .fresh) {
            if (d.before_search) |f| try f(d);
        }
        d.last_kind = kind;
        d.runs[@backingInt(kind)] += 1;
        d.ev(.run_entry, 0x80C9);
        if (kind == .fresh and d.skip_search != null) {
            d.skip_search.?(d);
        } else {
            const saved_obs = d.s.observer;
            const saved_ctx = d.s.observer_ctx;
            d.s.observer = observe;
            d.s.observer_ctx = d;
            defer {
                d.s.observer = saved_obs;
                d.s.observer_ctx = saved_ctx;
            }
            if (kind == .fresh) d.last_end = .ended;
            if (g.engineMain(&d.s)) |_| unreachable else |e| switch (e) {
                error.EndRun => {},
                error.Abandoned => {
                    // Abandoned at a legal make where the original's interrupt could have stopped it
                    // (docs/UCI_TIME.md section 5.3): the stop flag, and the search coroutine is left
                    // frozen ($3A bit 4 still set), as the original leaves it.
                    d.hit(.run_abandoned);
                    d.s.ram[0x38] |= 0x01;
                    d.last_end = .abandoned;
                },
                else => return e,
            }
            d.ev(.run_end, 0x8134);
        }
        d.s.sp = ui_sp;
        d.s.r = ui_r;
        if (kind == .fresh) {
            if (d.after_search) |f| try f(d);
        }
    }

    fn observe(s: *State, what: Observation, r: Regs) void {
        const d: *Driver = @ptrCast(@alignCast(s.observer_ctx.?));
        if (d.on_observe) |f| f(d, what, r);
        switch (what) {
            .run_stop => d.ev(.run_stop, 0x8131),
            .book_select => d.ev(.book_select, 0xA086),
            .book_rng => d.ev(.book_rng, 0xA0A7),
            .after_book => d.ev(.after_book, 0x8190),
            .after_psh => d.ev(.after_psh, 0x8193),
            .after_iteration => d.ev(.after_iteration, 0x81D4),
            else => {},
        }
    }

    // ---------------------------------------------------------------- user-interface routines

    /// The three user-interface routines the lifted end-of-game checks call (lift.py UI_CALLS).
    fn uiHook(s: *State, routine: u16, site: u16) void {
        _ = site;
        const d: *Driver = @fieldParentPtr("s", s);
        switch (routine) {
            0xF6F2 => {
                d.hit(.hook_f6f2);
                d.f6f2Body();
            },
            0xE106 => d.hit(.hook_e106), // the printer is off ($BF bit 5 clear): $E160 BEQ $E1AC
            0xF7DC => {
                d.hit(.hook_f7dc);
                d.f7dcBody() catch |e| {
                    d.hook_error = e;
                };
            },
            else => unreachable,
        }
    }

    /// sub_F6F2 ($F6F2-$F707): a message on the display, Y its index.
    fn f6f2Body(d: *Driver) void {
        const r = &d.s.ram;
        r[0x39] &= 0x7F;
        r[0x024C] = d.s.r.y;
        r[0x024A] = rom8(0xED12 + @as(u16, d.s.r.y));
        r[0x024B] = 1;
        d.s.r.a = 1;
        d.s.r.c = false;
    }

    /// sub_F69A ($F69A-$F6A6): display off.
    fn f69a(d: *Driver, site: u16) void {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x36] = 0;
        r[0x37] = 0;
        r[0x024D] = 0;
        r[0x024E] = 0;
        d.s.r.a = 0;
        d.rts();
    }

    /// sub_F6CE ($F6CE-$F6DA) on A (the caller's JSR is in place).
    fn f6ceBody(d: *Driver, a: u8) void {
        d.phaPla(a);
        d.s.ram[0x35] = (d.s.ram[0x35] & 0xC0) | a;
        d.s.r.a = d.s.ram[0x35];
    }

    /// sub_F6B3 ($F6B3-$F6CD, then sub_F6CE): the game-state LEDs.
    fn f6b3(d: *Driver, site: u16) void {
        d.jsr(site);
        const r = &d.s.ram;
        const y = r[0x0236];
        d.s.r.y = y;
        var a: u8 = r[0x04FF + @as(u16, y)] & 0x08;
        a |= (r[0x05FE + @as(u16, y)] & 0xC0) >> 2;
        r[0x00] = a;
        a |= r[0x35] & 0x01;
        d.f6ceBody(a);
        d.rts();
    }

    /// sub_F70E ($F70E-$F722): the side-to-move LEDs.
    fn f70e(d: *Driver, site: u16) void {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x35] = (r[0x35] & 0x3F) | 0x40;
        if (r[0x3A] & 0x08 == 0) r[0x35] ^= 0xC0;
        d.s.r.a = r[0x35];
        d.rts();
    }

    /// sub_FBF3 ($FBF3-$FC17; the caller's JSR is in place): a tone A, then the wait at $FC04 for
    /// the interrupt's end-of-tone flag ($38 bit 1), resuming the search coroutine meanwhile.
    fn fbf3Body(d: *Driver, a: u8) Error!void {
        const r = &d.s.ram;
        d.phaPla(a); // $FBF3 PHA / $FBFA PLA
        r[0x39] = (r[0x39] & 0xF8) | a;
        r[0x0BD0] = 0x0A;
        try d.rss(0xFC04);
        r[0x38] &= 0xFD; // the interrupt set bit 1; $FC0D EOR clears it
        r[0x39] &= 0xF8;
        d.s.r.a = r[0x39];
    }

    /// The JSR sub_FBEE at `site` ($FBEE-$FBF2): a tone A, then a silence (LDA #0, sub_FBF3).
    fn fbee(d: *Driver, site: u16, a: u8) Error!void {
        d.jsr(site);
        d.jsr(0xFBEE);
        try d.fbf3Body(a);
        d.rts();
        try d.fbf3Body(0);
        d.rts();
    }

    /// The reply search's ResumeSearchStack: as `fbf3Body`, with `uiStackAtSearchStart` at the point
    /// where the search starts.
    fn fbeeSearch(d: *Driver, site: u16, a: u8, path: SearchStart) Error!void {
        d.jsr(site);
        d.jsr(0xFBEE);
        const r = &d.s.ram;
        d.phaPla(a);
        r[0x39] = (r[0x39] & 0xF8) | a;
        r[0x0BD0] = 0x0A;
        d.rssEnter(0xFC04);
        if (r[0x3A] & 0x10 == 0) {
            uiStackAtSearchStart(d, path);
            try d.engine();
        } else d.hit(.resume_idle);
        d.rssLeave();
        r[0x38] &= 0xFD;
        r[0x39] &= 0xF8;
        d.s.r.a = r[0x39];
        d.rts();
        try d.fbf3Body(0);
        d.rts();
    }

    /// sub_F7DC ($F7DC-$F7EB; the caller's JSR is in place): stop the clock ($3A bit 2) with a tone.
    fn f7dcBody(d: *Driver) Error!void {
        if (d.s.ram[0x3A] & 0x04 != 0) {
            d.hit(.f7dc_tone);
            d.s.ram[0x3A] ^= 0x04;
            try d.fbee(0xF7E8, 0x04);
        } else d.hit(.f7dc_skip);
    }

    /// sub_F7FE ($F7FE-$F80D): start the clock ($3A bit 2) with a tone; `path` when this tone starts
    /// the reply search.
    fn f7fe(d: *Driver, site: u16, path: ?SearchStart) Error!void {
        d.jsr(site);
        if (d.s.ram[0x3A] & 0x04 == 0) {
            d.s.ram[0x3A] |= 0x04;
            if (path) |p| try d.fbeeSearch(0xF80A, 0x04, p) else try d.fbee(0xF80A, 0x04);
        }
        d.rts();
    }

    /// sub_F7EF ($F7EF-$F7FD; the caller's JSR is in place): the side-to-move tone, 1 for Black and
    /// 2 for White; `path` when it starts the reply search.
    fn f7efBody(d: *Driver, path: ?SearchStart) Error!void {
        const black = d.s.ram[0x3A] & 0x08 != 0;
        // $F7F3 PHP: the flags of AND #$08 (N clear, Z for White), C and V as they stand, I set.
        var p = d.s.r;
        p.n = false;
        p.z = !black;
        d.phaPla(p.packP(true));
        const a: u8 = if (black) 0x01 else 0x02;
        if (path) |pt| try d.fbeeSearch(0xF7FA, a, pt) else try d.fbee(0xF7FA, a);
    }

    /// sub_FB1B ($FB1B-$FB2B; entered by JSR or JMP, the caller's frame in place): the side flip
    /// (sub_F708, lifted) and, unless the game is over, sub_F7EC ($FB28: sub_F7FE then sub_F7EF).
    fn fb1b(d: *Driver, search: bool) Error!void {
        const r = &d.s.ram;
        d.ev(.side_flip_before, 0xFB1B);
        try d.call(g.sideFlip, 0xFB1B);
        d.ev(.side_flip_after, 0xFB1E);
        d.s.r.y = r[0x0236];
        if (r[0x05FE + @as(u16, d.s.r.y)] & 0xC0 != 0) {
            d.hit(.side_flip_game_over);
            return;
        }
        d.hit(.side_flip_tone);
        d.jsr(0xFB28); // JSR sub_F7EC
        const clock_was_running = r[0x3A] & 0x04 != 0;
        if (search) d.hit(if (clock_was_running) .user_f7fe_skip else .user_f7fe_tone);
        try d.f7fe(0xF7EC, if (search) .user_move_clock_started else null);
        try d.f7efBody(if (search and clock_was_running) .user_move else null);
        d.rts();
    }

    /// sub_FC80 ($FC80-$FC8C): the ponder flag ($38 bit 5) and sub_FC86 ($3A bit 4 clear: the next
    /// ResumeSearchStack starts EngineMain).
    fn fc80(d: *Driver, site: u16) void {
        d.jsr(site);
        d.s.ram[0x38] |= 0x20;
        d.s.ram[0x3A] &= 0xEF;
        d.s.r.a = d.s.ram[0x3A];
        d.rts();
    }

    /// sub_FBE5 ($FBE5-$FBED): clear the key flag ($38 bit 6), A kept.
    fn fbe5(d: *Driver, site: u16, a: u8) void {
        d.jsr(site);
        d.phaPla(a);
        d.s.ram[0x38] &= 0xBF;
        d.s.r.a = a;
        d.rts();
    }

    /// sub_FBDC ($FBDC-$FBED): wait for a key; the interrupt's key scan leaves it in $32 with $38
    /// bit 6 ($F0C0-$F10D). Returns it in A.
    fn fbdc(d: *Driver, site: u16, k: u8) Error!u8 {
        d.jsr(site);
        try d.rss(0xFBDC);
        const r = &d.s.ram;
        r[0x32] = k;
        d.phaPla(k); // sub_FBE5 (fallen into)
        r[0x38] &= 0xBF;
        d.s.r.a = k;
        d.rts();
        return k;
    }

    /// sub_FC1B ($FC1B-$FC2C, `rss_site` $FC1B) or sub_FC30 ($FC30-$FC41, `rss_site` $FC30), entered by
    /// the JSR at `site`: wait for a key (a square for sub_FC1B, a function key for sub_FC30); the
    /// interrupt sets $32 and $38 bit 6, $FC24/$FC39 EOR clears the bit.
    fn waitKey(d: *Driver, site: u16, rss_site: u16, k: u8) Error!void {
        d.jsr(site);
        try d.rss(rss_site);
        d.s.ram[0x32] = k;
        d.s.ram[0x38] &= 0xBF;
        d.s.r.a = k;
        d.rts();
    }

    /// sub_F9B6 ($F9B6-$F9CF): show square A on the rank and file LEDs.
    fn f9b6(d: *Driver, site: u16, a0: u8) void {
        d.jsr(site);
        const r = &d.s.ram;
        var a = a0 & 0x77;
        d.jsr(0xF9B8); // sub_F9D0: the board is turned round ($3B bit 7)
        if (r[0x3B] & 0x80 != 0) a ^= 0x77;
        d.rts();
        d.phaPla(a);
        r[0x36] = rom8(0xEC78 + @as(u16, a >> 4));
        const y = a & 0x07;
        r[0x37] = rom8(0xEC78 + @as(u16, y));
        d.s.r.y = y;
        d.s.r.a = r[0x37];
        d.rts();
    }

    /// sub_FAAF ($FAAF-$FABF; the caller's JSR is in place): show square $00,X and wait until it is
    /// pressed (the user makes the computer's move on the board).
    fn faafBody(d: *Driver, x: u8) Error!void {
        d.s.r.x = x;
        const sq = d.s.ram[x] & 0x77;
        d.f9b6(0xFAB3, sq);
        _ = try d.fbdc(0xFAB6, sq);
    }

    /// sub_F7AC ($F7AC-$F7C4): show the piece A.
    fn f7ac(d: *Driver, site: u16, a: u8) void {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x0235] = a;
        d.s.r.x = a;
        d.s.r.y = a & 0xCF;
        const v: u8 = ((a & 0x30) ^ 0x30) << 2;
        r[0x35] = v | rom8(0xF7CB + @as(u16, d.s.r.y));
        r[0x024D] = 0x16;
        d.s.r.a = 0x16;
        d.rts();
    }

    /// sub_FD73 ($FD73-$FD9C): castling: light the rook's move and wait for it on the board.
    fn fd73(d: *Driver, site: u16) Error!void {
        d.jsr(site);
        const r = &d.s.ram;
        d.s.r.x = 0;
        if (r[0x02] & 0x80 == 0) {
            d.jsr(0xFD79); // sub_FA7C ($FA7C-$FA8F)
            r[0x0237] = (r[0x01] & 0x70) | (r[0x02] & 0x07);
            d.s.r.a = 0;
            d.rts();
        } else {
            // $FD7E: AND #$88, LSR x3 (C = 0), ADC #$F6; sub_FA5D ($FA5D-$FA7B)
            const a: u8 = ((r[0x02] & 0x88) >> 3) +% 0xF6;
            d.jsr(0xFD85);
            d.phaPla(a);
            var y: u8 = (r[0x02] & 0x77) +% 1;
            if (a & 1 != 0) y -%= 3;
            d.s.r.y = y;
            r[0x0238] = y;
            r[0x0237] = ((r[0x02] & 0xF7) +% r[0x01]) >> 1;
            d.s.r.a = 1;
            d.rts();
            r[0x00] = r[0x0238];
            r[0x024E] = 0x3C; // $FD8F JSR sub_FAA7: STA $024E / BNE sub_FAAF
            d.jsr(0xFD8F);
            try d.faafBody(0);
            d.rts();
        }
        r[0x00] = r[0x0237]; // loc_FD92
        r[0x024E] = 0x2D;
        d.jsr(0xFD99);
        try d.faafBody(0);
        d.rts();
        d.rts();
    }

    /// sub_FD2A ($FD2A-$FD38): A = square X's man if it is the side to move's (else 0).
    fn fd2a(d: *Driver, site: u16, sq: u8) void {
        d.jsr(site);
        const r = &d.s.ram;
        d.s.r.x = sq;
        var m: u8 = (r[0x3A] << 2) & 0x20; // ROL / ROL / AND #$20: $3A bit 3 to bit 5
        if (m == 0) m = 0x10;
        d.s.r.a = m & r[0x0100 + @as(u16, sq)];
        d.s.r.zn(d.s.r.a);
        d.rts();
    }

    /// sub_FC42 ($FC42-$FC67): the legality run to ply `a` ($0234), then sub_FC61.
    fn fc42(d: *Driver, site: u16, a: u8) Error!void {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x0234] = a;
        r[0x30] = 0x70;
        d.jsr(0xFC49); // sub_FC61
        r[0x28] = 0;
        r[0x29] = 0;
        d.s.r.a = 0;
        d.rts();
        r[0x3A] = (r[0x3A] & 0xEF) | 0x02;
        try d.rss(0xFC54);
        r[0x38] &= 0xFE; // the run's SetSearchStop set bit 0; $FC5D EOR clears it
        r[0x28] = 0;
        r[0x29] = 0;
        d.s.r.a = 0;
        d.rts();
    }

    // ---------------------------------------------------------------- power-on and New Game

    fn clearPages(d: *Driver, hi: u8, n: u8) void {
        var p: u16 = hi;
        var k: u8 = 0;
        while (k < n) : (k += 1) {
            @memset(d.s.ram[p << 8 .. (p << 8) + 0x100], 0);
            p -= 1;
        }
    }

    /// A factory-fresh machine switched on (decision 17, DEV-008): RAM all $FF with the user-book
    /// area $0BD2-$0FFF clear (decision 7), then the RESET path $ED28-$EDFD: the first legality run,
    /// the end-of-game checks; the driver then waits in the main loop ($EE00-$EE12).
    pub fn powerOn(d: *Driver) Error!void {
        d.hit(.power_on);
        const r = &d.s.ram;
        @memset(r[0..], 0xFF);
        @memset(r[0x0BD2..], 0);
        d.s.sp = 0xFF; // $ED2A TXS
        d.f69a(0xED2D);
        r[0x38] = 0; // $ED30-$ED35 STA with A = 0
        r[0x0187] = 0;
        r[0xBF] = 0;
        r[0x02] = 3;
        r[0x01] = 0x0A;
        r[0x00] = 0;
        d.s.r.y = 0;
        d.clearPages(0x0A, 3); // $ED42-$ED4B: $0800-$0AFF
        r[0x01] = 0x07;
        r[0x02] = 0;
        try d.call(g.subFB42, 0xED4D);
        if (r[0x0246] == r[0x022A] and r[0x0247] == r[0x022B]) {
            // $ED5E BEQ $EDC6: the warm start (RAM kept). RAM $FF cannot pass this test.
            d.s.exit_pc = 0xED5E;
            return error.NotModelled;
        }
        @memset(r[0..0x100], 0); // $ED60-$ED66
        d.s.r.x = 1;
        r[0xBD] = 1; // $ED68-$ED6B
        r[0xBE] = 1;
        try d.newGameBody();
    }

    /// The New Game key pressed while the main loop waits for a key: the main loop's wait starts the
    /// pre-think (a ponder run), then the interrupt's key scan jumps to $ED6D ($F0F6-$F0FA), which
    /// resets the stack. `ucinewgame` is `powerOn` then `newGame` (decision 17).
    pub fn newGame(d: *Driver) Error!void {
        try d.mainIdle();
        try d.newGameBody();
    }

    /// $ED6D-$EDFD: New Game.
    fn newGameBody(d: *Driver) Error!void {
        d.hit(.new_game);
        const r = &d.s.ram;
        d.s.sp = 0xFF; // $ED6F TXS
        r[0x02] = r[0x0187] & 0x40;
        d.f69a(0xED79);
        r[0x3A] = 0;
        r[0x01] = 0x0A;
        r[0x00] = 0;
        d.s.r.y = 0;
        d.clearPages(0x0A, 10); // $ED85-$ED8C: $0100-$0AFF
        r[0x01] = 0;
        r[0x1C] = 0;
        r[0x0187] = r[0x02];
        d.jsr(0xED95); // sub_FC68 ($FC68-$FC7F)
        d.clocksClear();
        d.rts();
        var x: u16 = 8;
        while (x > 0) { // $ED98-$EDAF
            x -= 1;
            const v = rom8(0xEEAA + x);
            r[0x0100 + x] = v;
            r[0x0170 + x] = v ^ 0x30;
            r[0x0110 + x] = 0x20;
            r[0x0160 + x] = 0x10;
        }
        d.s.r.x = 0xFF;
        r[0x35] = 0x80;
        r[0x3B] &= 0x5F;
        r[0xBF] &= 0xBF;
        d.s.r.y = 0x0A;
        d.jsr(0xEDC3);
        d.f6f2Body();
        d.rts();
        r[0x0B3A] = 0x80; // $EDC6-$EDCB
        r[0x0B4A] = 0x80;
        // $EDCE LDA IO_MUX_IN2: $FF with no key down (MAME const.cpp input2_r, tools/oracle/sconst_emu.py)
        d.s.r.x = (0xFF >> 4) & 0x03;
        r[0x0BD1] = rom8(0xEEB2 + @as(u16, d.s.r.x));
        d.jsr(0xEDDE); // sub_F1F6
        r[0x1B] = 0;
        d.s.r.a = 0;
        d.rts();
        d.jsr(0xEDE1);
        d.f6ceBody(0);
        d.rts();
        r[0x38] = (r[0x38] & 0x0C) | 0x20;
        r[0x3B] &= 0x8D;
        try d.edf2();
    }

    /// $EDF2-$EDFD: the legality run of the side to move, the end-of-game checks, sub_FC80; then
    /// the main loop ($EE00).
    fn edf2(d: *Driver) Error!void {
        try d.fc42(0xEDF4, 2);
        d.ev(.end_check_before, 0xFE96);
        try d.call(g.mateChecks, 0xEDF7);
        d.ev(.end_check_after, 0xEDFA);
        d.ev(.end_check_before, 0xFEC7);
        try d.call(g.drawChecks, 0xEDFA);
        d.ev(.end_check_after, 0xEDFD);
        d.fc80(0xEDFD);
    }

    /// sub_FC68 ($FC68-$FC7F) without its JSR: the clocks $0300-$0305 and $0180-$0186.
    fn clocksClear(d: *Driver) void {
        @memset(d.s.ram[0x0300..0x0306], 0);
        @memset(d.s.ram[0x0180..0x0187], 0);
        d.s.r.x = 0xFF;
        d.s.r.a = 0;
    }

    // ---------------------------------------------------------------- the main loop

    /// $EE00-$EE11: the main loop up to its key wait.
    fn mainLoop(d: *Driver) void {
        const r = &d.s.ram;
        d.jsr(0xEE00); // sub_E10F: the printer port off ($E246-$E24E, I/O writes only)
        d.s.r.a = 0;
        d.rts();
        d.f70e(0xEE03);
        d.jsr(0xEE06); // sub_FBCD: IO_MUX_IN2 bit 3 is high with no key down: Y = $1E
        d.s.r.y = 0x1E;
        r[0x024D] = 0x1E;
        d.rts();
        d.f6b3(0xEE09);
        r[0x3B] &= 0xF2; // $EE0C-$EE10
    }

    /// The main loop's key wait ($EE12 JSR sub_FBDC) ends with the key `k` (`idle` first if the user
    /// interface is not waiting yet). Returns the key, as sub_FBDC does in A.
    fn mainWait(d: *Driver, k: u8) Error!u8 {
        try d.idle();
        d.waiting = false;
        // sub_FBDC's loop resumes the search coroutine until the key's interrupt sets $38 bit 6
        try d.rss(0xFBDC);
        const r = &d.s.ram;
        r[0x32] = k;
        d.phaPla(k); // sub_FBE5 (fallen into)
        r[0x38] &= 0xBF;
        d.s.r.a = k;
        d.rts();
        return k;
    }

    /// The main loop ($EE00-$EE11) and the first ResumeSearchStack of its key wait, where the
    /// original's pre-think starts (a ponder run, stopped by PONDER). Nothing happens if the user
    /// interface is already waiting.
    pub fn idle(d: *Driver) Error!void {
        if (d.waiting) return;
        d.mainLoop();
        d.jsr(0xEE12);
        try d.rss(0xFBDC);
        d.waiting = true; // with the wait's JSR frame on the stack ($01FE/$01FF)
    }

    fn mainIdle(d: *Driver) Error!void {
        try d.idle();
        d.waiting = false;
    }

    /// $EE17-$EE1F and sub_EED6 ($EED6-$EEEF) for the function key `k`: returns its handler.
    fn functionKey(d: *Driver, k: u8) Error!u16 {
        const r = &d.s.ram;
        _ = try d.mainWait(k);
        d.phaPla(k); // $EE17 PHA / $EE1E PLA
        r[0x3B] &= 0xFA;
        d.jsr(0xEE1F);
        const y: u8 = (k & 0x0F) << 1;
        d.s.r.y = y;
        r[0x00] = rom8(0xEEB6 + @as(u16, y));
        r[0x01] = rom8(0xEEB7 + @as(u16, y));
        d.fbe5(0xEEE4, r[0x01]);
        r[0x3B] |= 0x01;
        return @as(u16, r[0x00]) | (@as(u16, r[0x01]) << 8);
    }

    /// The handler's RTS to $EE21 and $EE22-$EE34 when it has not set $3B bit 2: back to $EE00.
    fn afterHandler(d: *Driver) Error!void {
        d.rts();
        const r = &d.s.ram;
        if (r[0x3B] & 0x01 == 0 or r[0x3B] & 0x04 != 0) {
            d.s.exit_pc = 0xEE22;
            return error.NotModelled;
        }
    }

    // ---------------------------------------------------------------- the keys

    /// The level menu: sub_F4A3 ($F4A3-$F4B9) with sub_F816 ($F816-$F94A), opened by the Set Level
    /// key; `keys` are the keys pressed in it, ending with Go ($8F). Set Level again moves to the next
    /// level, Training ($82) toggles $3B bit 6, Book ($88) $38 bit 2.
    pub fn levelMenu(d: *Driver, keys: []const u8) Error!void {
        d.hit(.level_menu);
        const r = &d.s.ram;
        if (try d.functionKey(key.set_level) != 0xF4A3) unreachable;
        d.jsr(0xF4A3);
        try d.f7dcBody();
        d.rts();
        const x = try d.f816(0xF4AA, key.set_level, r[0xBD], keys);
        d.s.r.x = x;
        if (x != r[0xBD]) {
            d.hit(.level_changed);
            r[0xBD] = x;
            d.fc80(0xF4B3);
            d.jsr(0xF4B6); // sub_FC72
            @memset(r[0x0180..0x0187], 0);
            d.s.r.x = 0xFF;
            d.s.r.a = 0;
            d.rts();
        }
        try d.afterHandler();
    }

    /// The level menu's keys for Training level `depth` 1-8, as the oracle presses them after New
    /// Game (tools/oracle/sconst_emu.py configure_training_level): Set Level until the LEDs show it,
    /// Training, Book off unless `book`, Go. `buf` must hold 11 bytes.
    pub fn trainingLevelKeys(buf: []u8, level_now: u8, depth: u8, training: bool, book: bool) []const u8 {
        var n: usize = 0;
        const steps = (@as(u8, depth -% 1) -% level_now) & 7;
        var k: u8 = 0;
        while (k < steps) : (k += 1) {
            buf[n] = key.set_level;
            n += 1;
        }
        if (training) {
            buf[n] = key.queen;
            n += 1;
        }
        if (!book) {
            buf[n] = key.rook;
            n += 1;
        }
        buf[n] = key.go;
        n += 1;
        return buf[0..n];
    }

    /// sub_F816 ($F816-$F94A) entered by the JSR at `site`: a selector shown in $36 for X, A = the
    /// key that opened it ($00); returns the X chosen with Go.
    fn f816(d: *Driver, site: u16, a00: u8, x0: u8, keys: []const u8) Error!u8 {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x00] = a00;
        var x = x0;
        var i: usize = 0;
        while (true) {
            x &= 7; // $F818
            d.s.r.x = x;
            r[0x36] = rom8(0xF80E + @as(u16, x));
            if (a00 == key.set_level) {
                // $F827-$F89D: the option LEDs in $35, each through PHA / PLA
                const opts = [_]struct { on: bool, val: u8, clr: u8 }{
                    .{ .on = r[0x3B] & 0x40 != 0, .val = 0x02, .clr = 0xFD },
                    .{ .on = r[0x38] & 0x04 != 0, .val = 0x10, .clr = 0xEF },
                    .{ .on = r[0x38] & 0x08 != 0, .val = 0x01, .clr = 0xDF },
                    .{ .on = r[0x0187] & 0x40 != 0, .val = 0x04, .clr = 0xFB },
                    .{ .on = r[0x0187] & 0x20 != 0, .val = 0x08, .clr = 0xF7 },
                    .{ .on = r[0xBF] & 0x04 != 0, .val = 0x20, .clr = 0xDF },
                };
                for (opts) |o| {
                    const a: u8 = if (o.on) o.val else 0;
                    d.phaPla(a);
                    r[0x35] = (r[0x35] & o.clr) | a;
                }
            }
            if (i >= keys.len) {
                d.s.exit_pc = 0xF89F;
                return error.NotModelled;
            }
            const k = keys[i];
            i += 1;
            try d.waitKey(0xF89F, 0xFC30, k);
            if (k == key.go) {
                d.rts(); // $F94A RTS
                return x;
            }
            if (k == a00) {
                d.hit(if (a00 == key.set_level) .level_key_next else .solve_mate_next);
                x +%= 1; // $F947 INX
                continue;
            }
            d.push(k); // $F8B2 PHA
            if (a00 != key.set_level) {
                d.s.exit_pc = 0xF8B9;
                return error.NotModelled;
            }
            _ = d.pull(); // $F8BC PLA
            switch (k) {
                0x82 => {
                    d.hit(.level_key_training);
                    r[0x3B] ^= 0x40;
                },
                0x88 => {
                    r[0x38] ^= 0x04;
                    if (r[0x38] & 0x04 == 0) {
                        d.hit(.level_key_book_on);
                        r[0x38] &= 0xF7;
                        r[0x0187] &= 0xDF;
                    } else d.hit(.level_key_book_off);
                },
                else => {
                    d.s.exit_pc = 0xF8C9;
                    return error.NotModelled;
                },
            }
        }
    }

    /// The Multi Move key in the main loop: sub_F4DB ($F4DB-$F4E3: sub_FC72, then sub_F723 on $3B
    /// bit 5). With Multi Move on, the user enters the moves of both sides: after each one the main
    /// loop runs the next side's legality run ($EE36-$EE3C -> $EDF2) instead of a reply.
    pub fn multiMoveKey(d: *Driver) Error!void {
        d.hit(.multi_move_key);
        const r = &d.s.ram;
        if (try d.functionKey(key.king) != 0xF4DB) unreachable;
        d.jsr(0xF4DB); // sub_FC72
        @memset(r[0x0180..0x0187], 0);
        d.s.r.a = 0;
        d.rts();
        d.s.r.x = 0x3B; // JMP sub_F723 with X = $3B, A = $20
        d.phaPla(0x20);
        r[0x3B] ^= 0x20;
        d.s.r.y = if (r[0x3B] & 0x20 != 0) 0x10 else 0x14;
        if (r[0x3B] & 0x10 == 0) d.f6f2Body() else d.s.r.c = false; // sub_F6EC
        try d.afterHandler();
    }

    /// The Random key in the main loop: sub_F4E4 ($F4E4-$F4EA), sub_F723 ($F723-$F733), sub_F6EC.
    pub fn randomKey(d: *Driver) Error!void {
        d.hit(.random_key);
        const r = &d.s.ram;
        if (try d.functionKey(key.queen) != 0xF4E4) unreachable;
        d.s.r.x = 0x3A;
        d.phaPla(0x80);
        r[0x3A] ^= 0x80;
        d.s.r.y = if (r[0x3A] & 0x80 != 0) 0x10 else 0x14;
        if (r[0x3B] & 0x10 == 0) d.f6f2Body() else d.s.r.c = false;
        try d.afterHandler();
    }

    /// sub_F67E ($F67E-$F699): an empty game history after Set Up.
    fn f67e(d: *Driver, site: u16) Error!void {
        d.jsr(site);
        const r = &d.s.ram;
        d.s.r.y = 0;
        r[0x0236] = 0;
        d.jsr(0xF683); // sub_F6A7 with Y = 0
        r[0x0400] = 0;
        r[0x04FF] = 0;
        r[0x05FE] = 0;
        d.s.r.a = 0;
        d.rts();
        r[0x1B] = 0;
        r[0x07EF] = 0;
        r[0x07F0] = 0;
        r[0x022D] = 0;
        try d.call(g.subFC86, 0xF691);
        d.s.r.a = 0x80;
        r[0x02BB] = 0x80;
        d.rts();
    }

    /// sub_F6DB ($F6DB-$F707): the error tone.
    fn f6db(d: *Driver, site: u16) void {
        d.jsr(site);
        const r = &d.s.ram;
        r[0x024D] = 7;
        r[0x024E] = 0x25;
        d.jsr(0xF6E7);
        d.f6ceBody(1);
        d.rts();
        d.s.r.y = 0;
        if (r[0x3B] & 0x10 == 0) d.f6f2Body();
        d.s.r.c = false;
        d.rts();
    }

    /// Set Up (sub_F4EB, $F4EB-$F57C) with the keys the oracle presses (tools/oracle/sconst_emu.py
    /// setup_position_via_ui): Set Up twice, Clear Board, then for each man Change Color when its
    /// colour changes, its piece key when the piece changes, and its square; then Go ($F541).
    pub fn setUp(d: *Driver, men: []const Man) Error!void {
        d.hit(.set_up);
        const r = &d.s.ram;
        if (try d.functionKey(key.setup) != 0xF4EB) unreachable;
        r[0x01] = 0xFF;
        r[0x07] = 0xFF;
        d.jsr(0xF4F1);
        try d.f7dcBody();
        d.rts();
        r[0x0235] = 0; // $F4F4
        r[0x35] |= 0x02;
        _ = try d.fbdc(0xF4FF, key.setup); // the second Set Up key: $F50F-$F51E -> $F583
        r[0x35] |= 0x04;
        _ = try d.fbdc(0xF589, key.clear_board); // $F5D2-$F5E7
        var xx: u16 = 0x100;
        while (xx > 0) {
            xx -= 1;
            r[0x0100 + (xx & 0x77)] = 0;
        }
        d.s.r.x = 0xFF;
        r[0x0235] = 0;
        d.jsr(0xF5F2); // sub_F792 with A = 0: no piece key (C = 0)
        d.s.r.y = 0xFF;
        d.s.r.c = false;
        d.rts();
        d.f6db(0xF5F7);
        r[0x35] |= 0x04; // $F583
        var white = true;
        var piece_key: u8 = 0;
        for (men) |m| {
            const is_white = m.piece & 0x10 != 0;
            if (is_white != white) {
                d.hit(.set_up_color);
                _ = try d.fbdc(0xF589, key.change_color);
                d.jsr(0xF5ED); // sub_F7D1 ($F7D1-$F7DB, $F71C)
                r[0x0235] ^= 0x30;
                r[0x35] ^= 0xC0;
                d.s.r.a = r[0x35];
                d.rts();
                r[0x35] |= 0x04;
                white = is_white;
            }
            const t = m.piece & 0x07;
            const pk = rom8(0xF7C5 + @as(u16, t));
            if (pk != piece_key) {
                d.hit(.set_up_piece);
                _ = try d.fbdc(0xF589, pk);
                d.jsr(0xF5F2); // sub_F792 ($F792-$F7AB)
                var a: u8 = t | 0x20;
                if (r[0x35] & 0x80 != 0) a ^= 0x30;
                d.s.r.y = t;
                d.f7ac(0xF7A7, a);
                d.s.r.c = true;
                d.rts();
                piece_key = pk;
            }
            d.hit(.set_up_square);
            _ = try d.fbdc(0xF589, m.square);
            d.s.r.x = m.square;
            if (r[0x0100 + @as(u16, m.square)] != 0 or r[0x0235] != m.piece) return error.SetUpRejected;
            d.s.r.a = r[0x0235];
            try d.call(g.subF760, 0xF599);
            if (d.s.r.c) return error.SetUpRejected;
            d.s.r.x = m.square;
            r[0x00] = r[0x0235];
            if (r[0x00] & 0x07 == 0 and (m.square & 0x70 == 0 or m.square & 0x70 == 0x70)) return error.SetUpRejected;
            r[0x0100 + @as(u16, m.square)] = r[0x00]; // $F5B6
            d.f7ac(0xF5BE, r[0x0235]);
            r[0x07] = 0;
        }
        _ = try d.fbdc(0xF589, key.go); // $F5C7 -> $F541
        d.s.r.a = 0x11;
        try d.call(g.subF760, 0xF543);
        if (d.s.r.y != 1) return error.SetUpRejected;
        d.s.r.a = 0x21;
        try d.call(g.subF760, 0xF54B);
        if (d.s.r.y != 1) return error.SetUpRejected;
        d.s.r.a = 0x10;
        try d.call(g.kingAttacked, 0xF553);
        if (!d.s.r.z) {
            d.hit(.set_up_white_attacked);
            d.s.r.a = 0x20;
            try d.call(g.kingAttacked, 0xF55A);
            if (!d.s.r.z) return error.SetUpRejected;
        }
        if (r[0x07] != 0) return error.SetUpRejected; // $F55F: no man placed
        try d.f67e(0xF563);
        try d.call(g.hash7th, 0xF566);
        r[0x1C] = 0;
        r[0xBF] &= 0xBF;
        r[0x3B] &= 0xFD; // sub_F573
        d.jsr(0xF579); // sub_FC68
        d.clocksClear();
        d.rts();
        try d.afterHandler();
    }

    /// Change Color in the main loop after Set Up: sub_F3FF ($F3FF-$F415): the other side to move.
    pub fn changeColor(d: *Driver) Error!void {
        d.hit(.change_color);
        const r = &d.s.ram;
        if (try d.functionKey(key.change_color) != 0xF3FF) unreachable;
        if (r[0x02BB] == 0) {
            d.s.exit_pc = 0xF402; // BEQ $F40F: turn the board round
            return error.NotModelled;
        }
        try d.call(g.sideFlip, 0xF404);
        d.jsr(0xF407);
        try d.f7efBody(null);
        d.rts();
        try d.f67e(0xF40A);
        try d.afterHandler();
    }

    /// $F41C-$F432 (sub_F416's ponder path and sub_F4BA): A toggles $38 (the ponder flag), sub_FC86,
    /// sub_F7FE (its tone starts the search), sub_F429 ($3B |= $0C).
    fn f41c(d: *Driver, a: u8) Error!void {
        const r = &d.s.ram;
        r[0x38] ^= a;
        d.f69a(0xF420);
        try d.call(g.subFC86, 0xF423);
        try d.f7fe(0xF426, .go_key);
        r[0x3B] |= 0x0C;
        d.s.r.a = r[0x3B];
        d.rts(); // -> $EE21
        if (r[0x3B] & 0x01 == 0) {
            d.s.exit_pc = 0xEE26;
            return error.NotModelled;
        }
        try d.afterReply();
    }

    /// The Go key (sub_F416, $F416-$F432) after Set Up: the search for the side to move, and the
    /// computer's move.
    pub fn goKey(d: *Driver) Error!void {
        d.hit(.go_key);
        if (try d.functionKey(key.go) != 0xF416) unreachable;
        if (d.s.ram[0x38] & 0x20 == 0) {
            d.s.exit_pc = 0xF41A; // BEQ $F430: Go while the computer thinks (move now)
            return error.NotModelled;
        }
        try d.f41c(0x20);
    }

    /// Solve Mate in `n` (sub_F4BA, $F4BA-$F4CE; the selector sub_F816 shows $BE): the search, and
    /// the computer's move.
    pub fn solveMate(d: *Driver, n: u8) Error!void {
        d.hit(.solve_mate);
        const r = &d.s.ram;
        if (try d.functionKey(key.knight) != 0xF4BA) unreachable;
        d.jsr(0xF4BA);
        try d.f7dcBody();
        d.rts();
        var keys: [9]u8 = undefined;
        const steps = ((n -% 1) -% (r[0xBE] & 7)) & 7;
        var k: u8 = 0;
        while (k < steps) : (k += 1) keys[k] = key.knight;
        keys[steps] = key.go;
        const x = try d.f816(0xF4C1, key.knight, r[0xBE], keys[0 .. @as(usize, steps) + 1]);
        d.s.r.x = x;
        r[0xBE] = x;
        r[0x3B] |= 0x02;
        try d.f41c(0x20);
    }

    // ---------------------------------------------------------------- the moves

    /// error.IllegalMove, with the site of the original's rejection in `State.exit_pc`.
    fn illegal(d: *Driver, site: u16) Error {
        d.s.exit_pc = site;
        return error.IllegalMove;
    }

    /// The user's move `from`-`to` (0x88 squares) in the main loop's key wait: sub_FC9C
    /// ($FC9C-$FD23) with the legality run (sub_FC42), sub_FD58, sub_F144 and the side flip, whose
    /// tone runs the reply search; then $EE30-$EE9D and the computer's move (`computerMove`). For a
    /// promotion, `promo` is the piece key ($82 queen, $88 rook, $84 bishop, $86 knight).
    pub fn userMove(d: *Driver, from: u8, to: u8, promo: u8) Error!void {
        d.hit(.user_move);
        const r = &d.s.ram;
        const a = try d.mainWait(from);
        d.jsr(0xEE2D); // JSR sub_FC9C
        r[0x01] = a;
        d.fd2a(0xFC9E, a);
        if (d.s.r.z) return d.illegal(0xFCA1); // $FCA1 BEQ: not the side to move's man
        try d.waitKey(0xFCA3, 0xFC1B, to); // sub_FC1B: the second key (a square: $FC2A BMI not taken)
        r[0x02] = to;
        d.fd2a(0xFCA8, to);
        if (!d.s.r.z) return d.illegal(0xFCAB); // $FCAB BNE: the side to move's man on the to-square
        // $FCAD-$FCCB: the ponder-hit test; the HIT baseline takes the miss path ($FCCD)
        try d.fc42(0xFCCF, 2);
        try d.userMoveRest(promo);
    }

    /// $FCD2-$FD23 after the legality run, and the rest of the move.
    fn userMoveRest(d: *Driver, promo: u8) Error!void {
        const r = &d.s.ram;
        try d.call(g.rootIndex, 0xFCD2);
        if (d.s.r.z) return d.illegal(0xFCD5); // $FCD5 BEQ $FD24
        const x = d.s.r.x;
        r[0x01] = r[0x0837 + @as(u16, x)];
        r[0x02] = r[0x08AF + @as(u16, x)];
        r[0x38] &= 0xDF; // $FCE1
        if (r[0x01] & 0x80 != 0) {
            if (r[0x01] & 0x08 != 0) {
                d.hit(.user_promotion_key);
                try d.fda1(0xFCEF, promo);
            } else {
                d.hit(.user_castling_rook_wait);
                try d.fd73(0xFCF4);
            }
        }
        d.f69a(0xFCF7);
        d.ev(.game_move_before, 0xF144);
        try d.call(g.gameMove, 0xFCFA);
        d.ev(.game_move_after, 0xFCFD);
        d.push(r[0x01]);
        d.push(r[0x02]);
        d.jsr(0xFD03); // sub_E106: the printer is off
        d.rts();
        r[0x02] = d.pull();
        r[0x01] = d.pull();
        if (r[0x28] != r[0x01] or r[0x29] != r[0x02]) {
            d.hit(.user_move_ponder_cleared);
            d.jsr(0xFD18); // sub_FC86
            r[0x3A] &= 0xEF;
            d.s.r.a = r[0x3A];
            d.rts();
        } else d.hit(.user_move_ponder_kept);
        r[0x3B] |= 0x04;
        try d.fb1b(true); // $FD21 JMP sub_FB1B: its tone runs the reply search
        d.rts(); // sub_FC9C's RTS (sub_FB1B's) -> $EE2F
        try d.afterReply();
    }

    /// sub_FDA1 ($FDA1-$FDC2): the promotion piece key.
    fn fda1(d: *Driver, site: u16, promo: u8) Error!void {
        d.jsr(site);
        d.jsr(0xFDA3);
        d.f6ceBody(0x1E);
        d.rts();
        try d.waitKey(0xFDA6, 0xFC30, promo);
        var x: u8 = 3;
        while (true) : (x -%= 1) {
            if (rom8(0xF7C7 + @as(u16, x)) == promo) break;
            if (x == 0) return d.illegal(0xFDB3); // $FDB3: another key (the original beeps and waits)
        }
        d.s.r.x = x;
        d.s.ram[0x02] = (d.s.ram[0x02] & 0x77) | rom8(0xFD9D + @as(u16, x));
        d.s.r.c = false;
        d.rts();
    }

    /// $EE30-$EE9D after sub_FC9C or a Go-type key returns: the main loop's thinking path, then the
    /// computer's move.
    fn afterReply(d: *Driver) Error!void {
        const r = &d.s.ram;
        if (r[0x3B] & 0x04 == 0) {
            d.s.exit_pc = 0xEE34; // BEQ $EE00: no reply is due
            return error.NotModelled;
        }
        if (r[0x3B] & 0x28 == 0x20 or r[0x05FE + @as(u16, r[0x0236])] & 0xC0 != 0) {
            // $EE36-$EE46 -> $EDF2: Multi Move, or the game is over (sub_FE96/sub_FEC7 marked the
            // last history entry): the legality run of the side to move and the end-of-game checks,
            // with no reply.
            d.hit(if (r[0x3B] & 0x28 == 0x20) .multi_move_legality else .game_over_legality);
            try d.edf2();
            return;
        }
        d.jsr(0xEE48); // sub_F1F6
        r[0x1B] = 0;
        d.s.r.a = 0;
        d.rts();
        d.f6b3(0xEE4B);
        try d.f7fe(0xEE4E, null);
        if (r[0x1C] == 0x3C and (r[0xBD] -% 2) & 0x80 != 0) { // $EE51-$EE5F: move 60 at levels 1-2
            d.hit(.move_60_message);
            d.s.r.y = 0x0A;
            d.jsr(0xEE5F);
            d.f6f2Body();
            d.rts();
        }
        r[0x0187] |= 0x80;
        d.rssEnter(0xEE6A);
        if (r[0x3A] & 0x10 == 0) {
            // The search starts here when the key that asked for it found the clock running (Go after
            // Multi Move: sub_F7FE had nothing to do, $F7FE BIT / BNE $F80D).
            d.hit(.main_loop_search_start);
            uiStackAtSearchStart(d, .main_loop);
            try d.engine();
        } else d.hit(.resume_idle);
        d.rssLeave();
        r[0x0187] &= 0x7F;
        d.fbe5(0xEE75, d.s.r.a);
        if (r[0x38] & 0x01 == 0) {
            d.s.exit_pc = 0xEE7C; // the search has not stopped
            return error.NotModelled;
        }
        try d.computerMove();
    }

    /// $EE9D-$EEA7: the computer plays its move: sub_FDC3 ($FDC3-$FE34), then sub_FFAB ($FFAB-$FFC9).
    fn computerMove(d: *Driver) Error!void {
        d.hit(.computer_move);
        const r = &d.s.ram;
        r[0x38] &= 0xFE; // $EE9D EOR
        d.jsr(0xEEA1); // JSR sub_FDC3
        d.s.r.y = 6;
        d.jsr(0xFDC5);
        d.f6f2Body();
        d.rts();
        try d.call(g.drawScoreFlag, 0xFDC8);
        r[0x28] = r[0x0802];
        r[0x29] = r[0x0803];
        r[0x01] = r[0x0800];
        r[0x02] = r[0x0801];
        d.reply_from = r[0x01];
        d.reply_to = r[0x02];
        d.fc80(0xFDDF);
        r[0x3A] = d.s.r.a | 0x40;
        d.ev(.end_check_before, 0xFE96);
        try d.call(g.mateChecks, 0xFDE6);
        d.ev(.end_check_after, 0xFDE9);
        if (d.s.r.c) {
            d.s.exit_pc = 0xFDEB; // no legal move: JMP sub_F7DC
            return error.NotModelled;
        }
        if (r[0x3B] & 0x02 != 0) { // $FDEE-$FE07: Solve Mate
            d.hit(.computer_mate_mode);
            if (r[0x0230] < 0xE0) {
                d.s.exit_pc = 0xFDFB; // no mate found
                return error.NotModelled;
            }
            if (r[0x0230] != 0xFE) {
                d.hit(.computer_mate_mode_dec);
                r[0xBE] -%= 1;
            }
        }
        const score = r[0x0230];
        d.push(score); // $FE09-$FE0C
        d.ev(.game_move_before, 0xF144);
        try d.call(g.gameMove, 0xFE0D);
        d.ev(.game_move_after, 0xFE10);
        d.jsr(0xFE10); // sub_F7DC: its tone starts the ponder run
        try d.f7dcBody();
        d.rts();
        try d.f734(0xFE13);
        d.jsr(0xFE16); // sub_E106
        d.rts();
        const a = d.pull();
        d.push(a);
        d.s.r.a = a;
        d.ev(.end_check_before, 0xFE90);
        try d.call(g.mateScoreCheck, 0xFE1B);
        d.ev(.end_check_after, 0xFE1E);
        d.ev(.end_check_before, 0xFEC7);
        try d.call(g.drawChecks, 0xFE1E);
        d.ev(.end_check_after, 0xFE21);
        const sc = d.pull();
        if (sc >= 0xEE) { // $FE22-$FE2F: the mate-in-N display
            const n = (sc ^ 0xFF) >> 1;
            if (n != 0) {
                d.hit(.computer_mate_display);
                d.s.r.x = n;
                r[0x36] = rom8(0xF80D + @as(u16, n));
            }
        }
        d.jsr(0xFE31);
        try d.fb1b(false);
        d.rts();
        d.rts(); // sub_FDC3's RTS -> $EEA3
        d.jsr(0xEEA4); // JSR sub_FFAB
        d.jsr(0xFFAB); // sub_F1F6
        r[0x1B] = 0;
        d.s.r.a = 0;
        d.rts();
        r[0x0BD0] = 0x0A;
        r[0x38] |= 0x40;
        try d.rss(0xFFB9);
        r[0x38] &= 0xFD; // $FFC2 EOR / STA: A = the new $38
        d.fbe5(0xFFC6, r[0x38]);
        d.rts();
    }

    /// sub_F734 ($F734-$F75F): show the computer's move and wait until it is made on the board.
    fn f734(d: *Driver, site: u16) Error!void {
        d.jsr(site);
        const r = &d.s.ram;
        d.f69a(0xF734);
        d.jsr(0xF739);
        try d.faafBody(1);
        d.rts();
        if (r[0x01] & 0x08 != 0) { // $F742-$F74A: the promoted piece
            d.hit(.computer_promotion_shown);
            d.f7ac(0xF74A, r[0x0100 + @as(u16, r[0x02] & 0x77)]);
        }
        d.jsr(0xF74F);
        try d.faafBody(2);
        d.rts();
        if (r[0x01] & 0x88 == 0x80) {
            d.hit(.computer_castling_rook_wait);
            try d.fd73(0xF75A);
        }
        r[0x36] = 0; // JMP sub_F69A
        r[0x37] = 0;
        r[0x024D] = 0;
        r[0x024E] = 0;
        d.s.r.a = 0;
        d.rts();
    }

    // ---------------------------------------------------------------- callable entries

    /// The legality run of the side to move to ply `max_ply` (EngineMain on $8121-$8131), as
    /// sub_FC42 starts it ($FC42-$FC52) from the main loop; the root list it leaves is $24, $0837+X,
    /// $08AF+X.
    pub fn legalityRun(d: *Driver, max_ply: u8) Error!void {
        try d.fc42(0xFCCF, max_ply);
    }
};

/// The book probe (sub_7900, lifted) on `s`: the candidates' root indices in $0B43+i, their count in
/// $0C. `s.sp` must leave room for the JSR.
pub fn bookProbe(s: *State) Exit!void {
    s.pushRet(0x818D);
    try g.bookProbe(s);
    try s.popRet(0x818D, 0x818A);
}

/// The book selection (sub_A086, lifted) on `s` with `$0251` = `rng` (the RNG intervention, as the
/// interrupt-decremented entropy cannot be reproduced): true on a hit, with the move in $0800/$0801
/// (the original ends the run there, $A0D2 JMP $8131).
pub fn bookSelect(s: *State, rng: u8) Exit!bool {
    const saved = s.opts;
    defer s.opts = saved;
    s.opts.rng = true;
    s.opts.rng_value = rng;
    s.pushRet(0x8190);
    g.bookSelect(s) catch |e| switch (e) {
        error.EndRun => return true,
        else => return e,
    };
    try s.popRet(0x8190, 0x818D);
    return false;
}
