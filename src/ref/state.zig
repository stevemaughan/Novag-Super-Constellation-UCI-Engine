//! HAND-WRITTEN support for the reference engine R (the generated src/ref/gen_*.zig).
//!
//! R's state is the original's: the 4 KB RAM image at the ROM's addresses, the registers A X Y,
//! the flags C Z N V, the stack pointer and the I bit (which only matters because PHP pushes it;
//! SEI and CLI change nothing else). The 6502 stack is the stack page of the image: a JSR pushes its
//! return address there and the caller checks it on return, so every stack byte equals the
//! original's. Every memory access stays inside the image or reads the ROM through src/rom.zig:
//! nothing the ROM code does can write outside `ram`. Decimal mode is never used (the ROM has no
//! SED), so ADC and SBC are binary only.
//!
//! The generated code keeps the registers in a local copy (`Regs`) and writes them back here at
//! every call, return and exit. This file, `options` (generated: gen_options.zig) and ref.zig (the
//! public interface) are the only hand-written parts of R.

const std = @import("std");
const rom = @import("../rom.zig");
const config = @import("ref_config");
const gen_options = @import("gen_options.zig");
pub const Options = gen_options.Options;

/// Cycle counting for the reference mode (decision 11). A compile-time switch: when it is off, the
/// generated `if (rt.count_cycles) s.cycles += n;` lines compile to nothing.
pub const count_cycles: bool = config.count_cycles;

/// How a lifted routine can end other than by returning.
pub const Exit = error{
    /// The run reached $8134, EngineMain's idle loop (the original waits there for an interrupt).
    EndRun,
    /// Control reached code that is deliberately not lifted (`State.exit_pc`).
    NotLifted,
    /// The caller's `State.make_limit` was reached: the run is abandoned at a legal make ($875A),
    /// where the original's interrupt could have stopped it (docs/UCI_TIME.md section 5.1).
    Abandoned,
    /// An indirect jump found a target outside its ROM table (`State.exit_pc` = the JMP).
    BadDispatch,
    /// A return found another address on the stack than its JSR pushed (`State.exit_pc` = the JSR).
    StackMismatch,
};

/// A, X, Y and the flags C Z N V, as the generated code keeps them.
pub const Regs = struct {
    a: u8 = 0,
    x: u8 = 0,
    y: u8 = 0,
    c: bool = false,
    z: bool = false,
    n: bool = false,
    v: bool = false,

    pub inline fn zn(r: *Regs, val: u8) void {
        r.z = val == 0;
        r.n = val & 0x80 != 0;
    }

    pub inline fn adc(r: *Regs, m: u8) void {
        const sum: u16 = @as(u16, r.a) + m + @intFromBool(r.c);
        const res: u8 = @truncate(sum);
        r.v = (r.a ^ res) & (m ^ res) & 0x80 != 0;
        r.c = sum > 0xFF;
        r.a = res;
        r.zn(res);
    }

    pub inline fn sbc(r: *Regs, m: u8) void {
        r.adc(~m);
    }

    pub inline fn cmp(r: *Regs, reg: u8, m: u8) void {
        r.c = reg >= m;
        r.zn(reg -% m);
    }

    pub inline fn bit(r: *Regs, m: u8) void {
        r.z = r.a & m == 0;
        r.n = m & 0x80 != 0;
        r.v = m & 0x40 != 0;
    }

    pub inline fn asl(r: *Regs, val: u8) u8 {
        r.c = val & 0x80 != 0;
        const res = val << 1;
        r.zn(res);
        return res;
    }

    pub inline fn lsr(r: *Regs, val: u8) u8 {
        r.c = val & 1 != 0;
        const res = val >> 1;
        r.zn(res);
        return res;
    }

    pub inline fn rol(r: *Regs, val: u8) u8 {
        const res = (val << 1) | @intFromBool(r.c);
        r.c = val & 0x80 != 0;
        r.zn(res);
        return res;
    }

    pub inline fn ror(r: *Regs, val: u8) u8 {
        const res = (val >> 1) | (@as(u8, @intFromBool(r.c)) << 7);
        r.c = val & 1 != 0;
        r.zn(res);
        return res;
    }

    /// The status byte PHP pushes: N V 1 B(1) D(0) I Z C.
    pub inline fn packP(r: Regs, i: bool) u8 {
        return (@as(u8, @intFromBool(r.n)) << 7) | (@as(u8, @intFromBool(r.v)) << 6) | 0x30 |
            (@as(u8, @intFromBool(i)) << 2) | (@as(u8, @intFromBool(r.z)) << 1) | @intFromBool(r.c);
    }

    /// PLP: sets C Z N V from `p` and returns its I bit.
    pub inline fn unpackP(r: *Regs, p: u8) bool {
        r.n = p & 0x80 != 0;
        r.v = p & 0x40 != 0;
        r.z = p & 0x02 != 0;
        r.c = p & 0x01 != 0;
        return p & 0x04 != 0;
    }
};

/// R's observation points (generated from tools/port/ref_patches.py OBSERVE).
pub const Observation = @import("gen_options.zig").Observation;

/// A user-interface routine called by lifted code (gen_index.zig `ui_calls`): `routine` is its
/// address and `site` the JSR's. The hook may change the state as the routine would; by default
/// nothing happens, as if the routine returned at once.
pub const UiHook = *const fn (s: *State, routine: u16, site: u16) void;

/// An observer, given the registers at the observation point. It must never change anything the
/// ROM code reads; `State.observer_ctx` is its own context.
pub const Observer = *const fn (s: *State, what: Observation, r: Regs) void;

pub const State = struct {
    /// Port of NextMove / sub_8A5D ($8A6A-$8A81). Leave the last slot to
    /// the lifted code so the scratch writes and flags are exact at the exit.
    pub inline fn skipNonAttackers(s: *State, ply: u8) void {
        if (count_cycles or !s.capture_scan) return;
        const cursor = @as(u8, 0xA8) +% ply;
        s.ram[cursor] = @import("../capture.zig").candidate(&s.ram, s.ram[cursor], s.ram[@as(u8, 0x69) +% ply]);
    }

    /// $0000-$0FFF, at the original's addresses.
    ram: [0x1000]u8,
    r: Regs = .{},
    sp: u8 = 0xFF,
    i: bool = true,
    opts: Options = .{},

    /// Cycles of the lifted instructions (only when `count_cycles`).
    cycles: u64 = 0,
    /// Original Speed. R runs at instruction granularity, F never enters this path.
    paced: bool = false,
    next_irq: u64 = 0,
    slices: u8 = 0,
    timer_stop: bool = false,
    pace: ?*const fn (*State) bool = null,
    boundaries: ?*[19]u64 = null,
    boundary_limit: u8 = 0,

    /// Interventions taken and those where the unmodified ROM would have acted differently, by
    /// tools/oracle/interventions.py index (as the oracle counts them).
    iv_applied: [gen_options.intervention_names.len]u64 = @splat(0),
    iv_changed: [gen_options.intervention_names.len]u64 = @splat(0),
    /// Legal makes ($875A) and, when `make_log` is set, their bytes (ply, from, to) as the oracle logs
    /// them; makes beyond the buffer are counted but not stored.
    makes: u64 = 0,
    make_log: ?[]u8 = null,
    /// The run is abandoned (error.Abandoned) when `makes` reaches this, before the instruction at
    /// $875A executes.
    make_limit: u64 = std.math.maxInt(u64),
    observer: ?Observer = null,
    observer_ctx: ?*anyopaque = null,
    ui_hook: ?UiHook = null,
    ui_calls: u64 = 0,
    /// Writes the ROM code made outside the image (dropped), and the last one's address.
    stray_writes: u64 = 0,
    last_stray: u16 = 0,
    /// Reads of the I/O page $1000-$1FFF (answered 0), and the last one's address.
    io_reads: u64 = 0,
    last_io: u16 = 0,
    /// The address an Exit other than EndRun refers to.
    exit_pc: u16 = 0,
    /// CheckIterStop's boundary checks in the current run (the shell switch `depth_cap`; reset at
    /// EngineMain's entry, the `run_entry` observation).
    iter_checks: u8 = 0,
    /// A stop request (the UCI shell's `stop`, its clock): tested at every legal make, where the run
    /// is then abandoned (error.Abandoned), as `make_limit` (docs/UCI_TIME.md section 5.3).
    stop_request: ?*const std.atomic.Value(bool) = null,
    /// Called at each legal make that R replays for F (src/fast/core.zig `treeEntry`) while the
    /// observer is not shown it, with `observer_ctx` as the observer has it. The caller's clock
    /// and stop tests go here, so that a replay can be abandoned like any search.
    replay_poll: ?*const fn (s: *State) void = null,
    /// The seeded source standing in for the entropy byte $0251 (AGENTS.md section 8.2): when set,
    /// each read the RNG switch covers ($A0A7, $C6CC) gets its next byte instead of `opts.rng_value`.
    rng_source: ?*std.Random.Xoshiro256 = null,
    /// The root filter (the shell switch `root_filter`, AGENTS.md section 9.3 item 1): moves the
    /// pre-scan rejects as leaving the king in check, as (from & $77, to & $77, promotion code:
    /// to & $88 for a promotion, else $FF).
    root_exclude: [128][3]u8 = undefined,
    root_exclude_len: u8 = 0,
    /// The fast engine F (src/fast/): when set, the lifted code's JSRs to Search ($81D1 in
    /// EngineMain, $834F in PreScanRoot) call it in place of R's Search, with the return address
    /// already pushed, as for R's (tools/port/lift.py TREE_ENTRIES). `tree_ctx` is its own context.
    tree: ?*const fn (s: *State) Exit!void = null,
    tree_ctx: ?*anyopaque = null,
    /// The ordinary reference and cycle-counting paths keep the original scan.
    capture_scan: bool = false,
    /// UCI_TIME §7. Only a hand-written tree may raise the iteration cap.
    extended_depth: bool = false,
    tail: @import("../ply.zig").Tail = .{},

    /// Start at EngineMain ($80C9), phase cycles after the last IRQ pulse.
    pub fn beginPacing(s: *State, phase: u16) void {
        s.cycles = 0;
        s.paced = true;
        s.i = false;
        s.timer_stop = false;
        s.slices = 0;
        s.next_irq = 8192 - phase;
    }

    /// Port of vec_IRQ ($EEF7-$F091) scheduling. The IRQ line stays high for
    /// 41 cycles. The 6502 services it between instructions unless masked by SEI.
    pub noinline fn step(s: *State, cost: u8, pc: u16, r: *const Regs) Exit!void {
        if (s.cycles >= s.next_irq) try s.interrupt(pc, r);
        s.cycles += cost;
    }

    fn interrupt(s: *State, pc: u16, r: *const Regs) Exit!void {
        if (s.cycles - s.next_irq < 41) {
            if (s.i) return;
            // Hardware IRQ and vec_IRQ ($EEF7-$EEFB). Even after RTI, a
            // pawn probe through $0180 can read a saved byte at $8A45.
            const sp = s.sp;
            s.push(@truncate(pc >> 8));
            s.push(@truncate(pc));
            s.push(r.packP(false) & 0xEF);
            s.push(r.a);
            s.push(r.x);
            s.push(r.y);
            s.cycles += 7;
            @import("gen_irq.zig").run(s);
            s.sp = sp;
        }
        s.next_irq += 8192;
        if (s.timer_stop or (s.pace != null and s.pace.?(s))) return error.Abandoned;
    }

    /// Return to the UI ($F0AD-$F0BF), tone wait ($FC07-$FC17), then
    /// ResumeSearchStack ($F092-$F0A8). Durations from the C emulator at
    /// $F0AD, $F0BF and $F08C. Reply to a user move has a second tone pair.
    pub fn uiSlice(s: *State) void {
        if (s.ram[0x38] & 2 == 0) {
            s.timer_stop = true;
            return;
        }
        const reply = s.ram[0x1FA] == 0xEE;
        s.slices += 1;
        s.ram[0x38] &= 0xFD;
        s.ram[0x39] &= 0xF8;
        const again = s.slices < (if (reply) @as(u8, 4) else 2);
        if (again) s.ram[0xBD0] = 10 else s.ram[0x187] |= 0x80;
        const delay: u64 = if (!again) (if (reply) @as(u64, 243) else 258) else if (s.slices == 2) 139 else 106;
        s.cycles += 32 + delay + 22;
    }

    /// NextMove ($8A1E, $8A39) probes both pawn sources before masking off
    /// invalid squares. Above rank eight it sees the UI return addresses.
    /// Reconstruct only these probes. Keep the PSH stack frozen (DEV-014).
    pub inline fn pawnSlot(s: *const State, y: u8) u8 {
        const addr = @as(u16, 0x108) + y;
        if (s.paced and s.slices != 0 and addr >= 0x1F7 and addr <= 0x1FE) {
            const reply = s.ram[0x1FA] == 0xEE;
            if (reply and s.slices == 1) return s.ram[addr];
            if (reply and addr == 0x1FA) return 0xFC; // $F7FA JSR sub_FBEE
            if (reply and s.slices == 2) return s.ram[addr];
            switch (addr) {
                0x1F7 => return s.ram[if (reply) @as(u16, 0x1F3) else 0x1F5],
                0x1F8 => return 0x06, // $FC04 JSR ResumeSearchStack
                0x1F9 => return 0xFC,
                else => {},
            }
            if (s.slices == (if (reply) @as(u8, 4) else 2)) switch (addr) {
                0x1FC => return if (reply) s.ram[0x1F2] else 0,
                0x1FD => return s.ram[if (reply) @as(u16, 0x1F3) else 0x1F5],
                0x1FE => return 0x6C, // $EE6A JSR ResumeSearchStack
                else => {},
            };
        }
        return s.ram[addr];
    }

    pub inline fn atBoundary(s: *State) Exit!void {
        if (s.boundaries) |points| {
            if (s.iter_checks < points.len) points[s.iter_checks] = s.cycles;
            if (s.boundary_limit == s.iter_checks + 1) return error.Abandoned;
        }
    }
    pub inline fn iterationLimit(s: *const State) u8 {
        return if (s.extended_depth and s.tree != null and !count_cycles) 31 else 18;
    }

    /// A state on `ram` with the registers zero, SP $FF, I set and the options given.
    pub fn init(ram: *const [0x1000]u8, opts: Options) State {
        return .{ .ram = ram.*, .opts = opts };
    }

    /// Any address: RAM, ROM (through src/rom.zig) or the I/O page (a counted fault reading 0, and a
    /// panic in Debug and ReleaseSafe, where R cannot be faithful).
    pub inline fn read(s: *State, addr: u16) u8 {
        if (addr < 0x1000) return s.ram[addr];
        if (addr >= rom.base) return rom.read(addr);
        return s.ioRead(addr);
    }

    fn ioRead(s: *State, addr: u16) u8 {
        s.io_reads += 1;
        s.last_io = addr;
        if (std.debug.runtime_safety) std.debug.panic("R read the I/O page at ${X:0>4}", .{addr});
        return 0;
    }

    /// Any address: a write outside the image is dropped and counted (the ROM ignores it too).
    pub inline fn write(s: *State, addr: u16, val: u8) void {
        if (addr < 0x1000) {
            s.ram[addr] = val;
        } else {
            s.stray_writes += 1;
            s.last_stray = addr;
        }
    }

    /// The 16-bit pointer at zero-page `zp` (the high byte wraps within page 0).
    pub inline fn ptr(s: *State, zp: u8) u16 {
        return @as(u16, s.ram[zp]) | (@as(u16, s.ram[zp +% 1]) << 8);
    }

    pub inline fn push(s: *State, val: u8) void {
        s.ram[0x100 | @as(u16, s.sp)] = val;
        s.sp -%= 1;
    }

    pub inline fn pull(s: *State) u8 {
        s.sp +%= 1;
        return s.ram[0x100 | @as(u16, s.sp)];
    }

    /// A JSR's push: the address of its last byte, `ret - 1`, high byte first.
    pub inline fn pushRet(s: *State, ret: u16) void {
        const a = ret -% 1;
        s.push(@truncate(a >> 8));
        s.push(@truncate(a));
    }

    /// The RTS that returns to `ret`, checked against what the JSR at `site` pushed.
    pub inline fn popRet(s: *State, ret: u16, site: u16) Exit!void {
        const lo = s.pull();
        const hi = s.pull();
        if ((@as(u16, lo) | (@as(u16, hi) << 8)) +% 1 != ret) {
            s.exit_pc = site;
            return error.StackMismatch;
        }
    }

    /// The return address on top of the stack, as the oracle's interventions read it.
    pub inline fn retAddr(s: *State) u16 {
        return @as(u16, s.ram[0x100 | @as(u16, s.sp +% 1)]) | (@as(u16, s.ram[0x100 | @as(u16, s.sp +% 2)]) << 8);
    }

    pub inline fn ivCount(s: *State, comptime index: u4, changed: bool) void {
        s.iv_applied[index] += 1;
        s.iv_changed[index] += @intFromBool(changed);
    }

    /// Is the move of the original's bytes `from`, `to` in `root_exclude`?
    pub fn rootExcluded(s: *const State, from: u8, to: u8) bool {
        const promo: u8 = if (from & 0x88 == 0x88) to & 0x88 else 0xFF;
        for (s.root_exclude[0..s.root_exclude_len]) |m| {
            if (m[0] == from & 0x77 and m[1] == to & 0x77 and m[2] == promo) return true;
        }
        return false;
    }

    /// The byte the RNG switch stores in $0251 before an engine read.
    pub fn rngByte(s: *State) u8 {
        if (s.rng_source) |g| return @truncate(g.next());
        return s.opts.rng_value;
    }

    pub fn observe(s: *State, comptime what: Observation, r: Regs) void {
        if (what == .run_entry) s.iter_checks = 0;
        if (what == .make) {
            const ply = s.ram[0x22];
            if (s.make_log) |log| {
                const at = s.makes * 3;
                if (at + 3 <= log.len) {
                    log[@intCast(at)] = ply;
                    const deep = ply > 19 and s.extended_depth;
                    log[@intCast(at + 1)] = if (deep) s.tail.get(.from, ply) else s.ram[@as(u8, 0x54) +% ply];
                    log[@intCast(at + 2)] = if (deep) s.tail.get(.to, ply) else s.ram[@as(u8, 0x69) +% ply];
                }
            }
            s.makes += 1;
        }
        if (s.observer) |o| o(s, what, r);
    }

    /// The observation point $875A (a legal make), and the caller's make limit.
    pub inline fn onMake(s: *State, r: Regs) Exit!void {
        s.observe(.make, r);
        if (s.makes >= s.make_limit or (s.stop_request != null and s.stop_request.?.load(.monotonic))) {
            s.r = r;
            return error.Abandoned;
        }
    }

    pub fn uiCall(s: *State, routine: u16, site: u16) void {
        s.ui_calls += 1;
        if (s.ui_hook) |h| h(s, routine, site);
    }

    pub fn notLifted(s: *State, addr: u16) Exit {
        s.exit_pc = addr;
        return error.NotLifted;
    }

    pub fn badDispatch(s: *State, site: u16, target: u16) Exit {
        _ = target;
        s.exit_pc = site;
        return error.BadDispatch;
    }
};

/// tools/oracle/interventions.py `ep_marker_below` (EPMARK at $80F4, Y = $0236): a legality run
/// ($3A bit 1), an end-of-game marker on top of the history (sub_FC8D's test) and a pawn's double
/// step below it (docs/DEVIATIONS.md DEV-020).
pub fn epMarkerBelow(s: *const State, y: u8) bool {
    if (s.ram[0x3A] & 0x02 == 0 or y < 2) return false;
    const yy: u16 = y;
    if ((s.ram[0x0400 + yy] | s.ram[0x04FF + yy]) & 0x77 != 0) return false;
    const f = s.ram[0x0400 + yy - 1] & 0x77;
    const t = s.ram[0x04FF + yy - 1] & 0x77;
    if (s.ram[0x05FE + yy - 1] & 0x38 != 0) return false;
    const dr = @as(i16, f & 0x70) - @as(i16, t & 0x70);
    return f & 0x07 == t & 0x07 and (dr == 0x20 or dr == -0x20);
}

/// EPMARK: the last move ($2A/$2B) from the entry below the marker.
pub fn epMarkerLoad(s: *State, y: u8) void {
    const yy: u16 = y;
    s.ram[0x2A] = s.ram[0x0400 + yy - 1] & 0x77;
    s.ram[0x2B] = s.ram[0x04FF + yy - 1] & 0x77;
}

/// tools/oracle/interventions.py DEV005: whether the oscillation test the intervention skips
/// ($A241-$A251) would have matched.
pub fn dev005Changed(s: *const State, x: u8) bool {
    return s.ram[@as(u8, 0x54) +% x] == s.ram[@as(u8, 0x67) +% x] and
        s.ram[@as(u8, 0x69) +% x] == s.ram[@as(u8, 0x52) +% x];
}

/// tools/oracle/interventions.py `_dev010_original_carry`: the carry sub_9825's unmodified walk
/// would have returned from X.
pub fn dev010Changed(s: *const State, x0: u8, y: u8) bool {
    var x = x0;
    var k: u16 = 0;
    while (k < 256) : (k += 1) {
        const t = s.ram[@as(u8, 0xD0) +% x];
        if (t != 0 and t & 0x80 == 0) {
            const sq = s.ram[@as(u8, 0xB0) +% x];
            if (sq & 0x80 == 0) {
                const q = (s.ram[0x0A] & 7) | rom.read(@as(u16, 0x85D1) + y);
                const att = rom.read(@as(u16, 0xEB00) + (q -% sq));
                if (att == 0) return false;
                return rom.read(@as(u16, 0xEC78) + t) & att != 0;
            }
        }
        x +%= 1;
    }
    return false;
}
