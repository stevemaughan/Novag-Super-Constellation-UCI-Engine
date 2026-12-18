//! Per-ply fields shared by the search and its move logger.
//! Original addresses and alias limits are listed in fast/core.zig.

pub const standard = 19;
pub const maximum = 32;
pub const entries = maximum + 2; // leaf writes to ply + 1

pub const A = enum(u8) {
    flags,
    from,
    to,
    phase,
    capt,
    mslot,
    pvlen,
    save_h,
    save_l,
    inc_h,
    inc_l,
    best_h,
    best_l,
    k1f,
    k1t,
    k2f,
    k2t,
    rem,
    diridx,
    dircnt,
};

/// Additional storage for the optional extension (UCI_TIME §7). A search
/// at iteration 19 or later uses these bytes for plies 20..33. In particular,
/// flags[20] and mslot[21] must never alias $53 and $BD in the original image.
/// Keeping these bytes in State preserves deep killers across game snapshots.
pub const Tail = struct {
    const count = @typeInfo(A).@"enum".field_names.len;
    const width = entries - standard - 1;
    v: [count][width]u8 = @splat(@splat(0)),

    pub inline fn get(t: *const Tail, comptime field: A, index: i16) u8 {
        return t.v[@backingInt(field)][@intCast(index - (standard + 1))];
    }

    pub inline fn set(t: *Tail, comptime field: A, index: i16, value: u8) void {
        t.v[@backingInt(field)][@intCast(index - (standard + 1))] = value;
    }
};
