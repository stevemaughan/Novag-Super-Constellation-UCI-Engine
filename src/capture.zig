//! Candidate selection for the original 0x88 board and piece lists.

const rom = @import("rom.zig");

/// Port of NextMove / sub_8A5D ($8A6A-$8A81). The pawn probes have already
/// run. Visit the remaining slots in descending order, stopping before the
/// king even if it looks captured (DEV-021). Leave ray tests to the caller.
pub inline fn candidate(ram: *const [0x1000]u8, first: u8, to: u8) u8 {
    // A stale PV can leave a side without a king. Follow the original's
    // entire scan then, including its asymmetric walk through the other list.
    if (first < 0x10 or first >= 0x30 or ram[0xB0 + @as(usize, first & 0xF0)] >= 0x80) return first;
    var slot = first;
    while (slot & 15 != 0) : (slot -= 1) {
        const from = ram[0xB0 + @as(usize, slot)];
        if (from >= 0x80) continue;
        const kind = ram[0xD0 + @as(usize, slot)];
        // The ROM indexes its attack table by an eight-bit square difference.
        if (rom.read(0xEC78 + @as(u16, kind)) & rom.read(0xEB00 + @as(u16, from -% to)) != 0) break;
    }
    return slot;
}
