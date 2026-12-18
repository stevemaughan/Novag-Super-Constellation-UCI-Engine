//! Read-only lookup of the ROM bytes the engine reads as data, by original 6502 address.
//!
//! The bytes and their ranges come from the generated `rom_data.zig`; nothing here is typed by
//! hand (AGENTS.md section 2.10). Addresses `$2000-$FFFF` are the 56 KB of active ROM
//! (docs/arch/00-overview.md). Only the populated ranges hold ROM bytes: an address outside them
//! reads as zero in ReleaseFast and ReleaseSmall, and is a panic in Debug and ReleaseSafe, so that a
//! table byte missing from `tools/port/rom_data_ranges.txt` shows up in the golden tests instead of
//! being read silently as zero.

const std = @import("std");
const rom_data = @import("rom_data.zig");

/// First address of the active ROM (`$0000-$1FFF` of `novag_8443` is padding, never mapped).
pub const base: u16 = 0x2000;
const size: usize = 0x10000 - @as(usize, base);

pub const rom_sha256_hex = rom_data.rom_sha256_hex;
pub const ranges = rom_data.ranges;
pub const Range = rom_data.Range;
pub const Kind = rom_data.Kind;

const Tables = struct {
    image: [size]u8,
    populated: [size / 8]u8,
};

/// The flat image ($2000-$FFFF) and a bitmap of the populated bytes, built at compile time.
const tables: Tables = blk: {
    @setEvalBranchQuota(400_000);
    var t: Tables = .{ .image = @splat(0), .populated = @splat(0) };
    var previous_end: u32 = 0;
    for (rom_data.ranges) |r| {
        if (r.start < base or r.end < r.start or r.bytes.len != @as(usize, r.end - r.start) + 1)
            @compileError("rom_data.zig: malformed range " ++ r.name);
        if (r.start <= previous_end and previous_end != 0)
            @compileError("rom_data.zig: ranges overlap or are out of order at " ++ r.name);
        previous_end = r.end;
        for (r.bytes, 0..) |byte, i| {
            const index = @as(usize, r.start - base) + i;
            t.image[index] = byte;
            t.populated[index >> 3] |= @as(u8, 1) << @intCast(index & 7);
        }
    }
    break :blk t;
};

/// Total number of populated bytes.
pub const populated_bytes: usize = blk: {
    var n: usize = 0;
    for (rom_data.ranges) |r| n += r.bytes.len;
    break :blk n;
};

/// True when `addr` holds a ROM byte copied by the generator.
pub fn isPopulated(addr: u16) bool {
    if (addr < base) return false;
    const index: usize = addr - base;
    return tables.populated[index >> 3] & (@as(u8, 1) << @intCast(index & 7)) != 0;
}

/// The ROM byte at `addr`, as a 6502 `LDA abs` would read it.
/// An unpopulated address is a panic when runtime safety is on, and zero otherwise.
pub fn read(addr: u16) u8 {
    if (std.debug.runtime_safety and !isPopulated(addr)) unpopulatedRead(addr);
    return readImage(addr);
}

// The image was zero-filled before copying the ranges. In an unchecked build
// that is already the required answer for every hole above the base address.
inline fn readImage(addr: u16) u8 {
    return if (addr < base) 0 else tables.image[addr - base];
}

test "release ROM lookup equals the bitmap rule for all 65536 addresses" {
    for (0..0x10000) |i| {
        const addr: u16 = @intCast(i);
        const expected: u8 = if (isPopulated(addr)) tables.image[addr - base] else 0;
        try std.testing.expectEqual(expected, readImage(addr));
    }
}

/// The ROM word at `addr` (low byte first), as the 6502 reads a pointer or a jump-table entry.
pub fn readWord(addr: u16) u16 {
    return @as(u16, read(addr)) | (@as(u16, read(addr +% 1)) << 8);
}

/// The populated range that contains `addr`, if any.
pub fn rangeOf(addr: u16) ?*const Range {
    for (&rom_data.ranges) |*r| {
        if (addr >= r.start and addr <= r.end) return r;
    }
    return null;
}

fn unpopulatedRead(addr: u16) noreturn {
    std.debug.panic(
        "ROM read of ${X:0>4}, which is not in src/rom_data.zig; add it to tools/port/rom_data_ranges.txt with its reason and regenerate",
        .{addr},
    );
}

test "the flat image holds each range's bytes at its addresses" {
    for (&rom_data.ranges) |*r| {
        try std.testing.expect(isPopulated(r.start));
        try std.testing.expect(isPopulated(r.end));
        try std.testing.expectEqual(r.bytes[0], read(r.start));
        try std.testing.expectEqual(r.bytes[r.bytes.len - 1], read(r.end));
        try std.testing.expectEqual(r, rangeOf(r.start).?);
    }
    var counted: usize = 0;
    var addr: u32 = 0;
    while (addr <= 0xFFFF) : (addr += 1) {
        if (isPopulated(@intCast(addr))) counted += 1;
    }
    try std.testing.expectEqual(populated_bytes, counted);
}

test "addresses outside the ranges are unpopulated" {
    try std.testing.expect(!isPopulated(0x0000));
    try std.testing.expect(!isPopulated(0x1FFF));
    // EngineMain's first instruction ($80C9 LDX #$C0) is code, and no instruction reads it as data.
    try std.testing.expect(!isPopulated(0x80C9));
    try std.testing.expect(rangeOf(0x80C9) == null);
}

test "instruction bytes the original reads as data are populated (docs/OBSERVATIONS.md)" {
    // $9BC3 LDA $9B7C,X with X = 16: the JSR opcode of sub_9B8C.
    try std.testing.expectEqual(@as(u8, 0x20), read(0x9B8C));
    // $9ACB LDA $9AD2,X with counts 7..10: the first bytes of sub_9AD9 (LDA #$00 / STA $08).
    try std.testing.expectEqual(@as(u8, 0xA9), read(0x9AD9));
    try std.testing.expectEqual(@as(u8, 0x08), read(0x9ADC));
    // $8458 LDA $8443,Y with Y = 0: the RTS of sub_8438.
    try std.testing.expectEqual(@as(u8, 0x60), read(0x8443));
    // Search's first instruction ($8657 LDX $1A), the first entry of the book's random table.
    try std.testing.expectEqual(@as(u8, 0xA6), read(0x8657));
    try std.testing.expectEqual(Kind.code_read_as_data, rangeOf(0x8700).?.kind);
}
