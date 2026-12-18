//! `supercon`: the Novag Super Constellation UCI engine (docs/PHASE3_PLAN.md section 5, docs/UCI.md).
//!
//! Two threads: this one reads the commands (and answers `isready` while a search runs, and passes
//! `stop` on at once). The engine thread runs the fast engine F or, with `--engine reference`,
//! the reference engine R through the UCI shell (src/uci/shell.zig). All
//! memory is allocated here, before any search.

const std = @import("std");
const Io = std.Io;
const builtin = @import("builtin");
const shell = @import("uci/shell.zig");
const pipe_io = @import("uci/pipe_io.zig");

pub const engine_name = shell.engine_name;
pub const engine_author = shell.engine_author;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.page_allocator;
    var in_buf: [shell.line_max + 16]u8 = undefined;
    var out_buf: [8192]u8 = undefined;
    // Overlapped pipes (fastchess on Windows) are read and written through pipe_io.
    var stdin: pipe_io.Stdin = undefined;
    stdin.init(io, &in_buf);
    var stdout_pipe: pipe_io.Stdout = undefined;
    stdout_pipe.init(io);
    var stdout = Io.File.stdout().writerStreaming(io, &out_buf);
    const out = try gpa.create(shell.Out);
    defer gpa.destroy(out);
    out.* = .{ .io = io, .w = &stdout.interface };
    if (builtin.os.tag == .windows and stdout_pipe.pipe != null) out.pipe = &stdout_pipe;
    const q = try gpa.create(shell.Queue);
    defer gpa.destroy(q);
    q.* = .{ .io = io };
    // `--stats-dir DIR`: counters for test campaigns; `--engine reference|fast`: which engine
    // searches (src/uci/shell.zig `engine_kind`; F by default). Neither is a UCI option.
    var stats_dir: ?[]const u8 = null;
    var args = try init.minimal.args.iterateAllocator(init.arena.allocator());
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--stats-dir")) stats_dir = args.next();
        if (std.mem.eql(u8, arg, "--engine")) {
            const which = args.next() orelse "";
            if (std.mem.eql(u8, which, "fast")) shell.engine_kind = .fast else if (std.mem.eql(u8, which, "reference")) shell.engine_kind = .reference else {
                std.debug.print("supercon: --engine takes `reference` or `fast`\n", .{});
                std.process.exit(2);
            }
        }
    }
    const e = try gpa.create(shell.Engine);
    defer gpa.destroy(e);
    e.* = try shell.Engine.init(io, out, q, gpa);
    defer e.deinit(gpa);
    e.stats_dir = stats_dir;
    const t = try std.Thread.spawn(.{ .stack_size = 16 << 20 }, shell.Engine.run, .{e});
    shell.serve(e, stdin.reader());
    t.join();
}
