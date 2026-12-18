//! Entry point of the Windows 7 build (`zig build -Dwin7=true`; docs/UCI.md, "Windows 7 build"):
//! the same two threads and the same UCI shell as src/main.zig, on the small I/O layer of
//! src/uci/win7_io.zig, without `std.Io.Threaded`, which needs Windows 8.

const std = @import("std");
const shell = @import("uci/shell.zig");
const pipe_io = @import("uci/pipe_io.zig");
const win7_io = @import("uci/win7_io.zig");

comptime {
    if (!win7_io.enabled) @compileError("main_win7.zig is the entry point of -Dwin7=true builds only");
}

pub const engine_name = shell.engine_name;
pub const engine_author = shell.engine_author;

// std's panic handler, segfault handler and debug output all print through
// `std.Io.Threaded`. This build replaces the first, switches off the second and makes any use
// of the third a compile error, because win7_io's `Io` cannot lock standard error. So this
// build is ReleaseFast or ReleaseSafe: a Debug build reaches std's debug output.
pub const panic = std.debug.FullPanic(win7_io.panic);
pub const std_options: std.Options = .{ .enable_segfault_handler = false };
const no_debug_io = "the Windows 7 build cannot use std's debug output: build it ReleaseFast or ReleaseSafe";
pub const std_options_debug_io: std.Io = @compileError(no_debug_io);
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = @compileError(no_debug_io);

pub fn main(init: std.process.Init.Minimal) u8 {
    run(init) catch |err| {
        win7_io.stderrWrite("error: ");
        win7_io.stderrWrite(@errorName(err));
        win7_io.stderrWrite("\n");
        return 1;
    };
    return 0;
}

/// As `main` of src/main.zig, line for line, with `win7_io` in place of `init.io` and
/// `std.Thread`.
fn run(init: std.process.Init.Minimal) !void {
    const io = win7_io.io;
    const gpa = std.heap.page_allocator;
    var in_buf: [shell.line_max + 16]u8 = undefined;
    // In this build standard input and output always go through pipe_io's kernel32 calls.
    var stdin: pipe_io.Stdin = undefined;
    stdin.init(io, &in_buf);
    var stdout_pipe: pipe_io.Stdout = undefined;
    stdout_pipe.init(io);
    if (stdin.pipe == null or stdout_pipe.pipe == null) return error.NoStandardHandles;
    var unused: std.Io.Writer = .failing;
    const out = try gpa.create(shell.Out);
    defer gpa.destroy(out);
    out.* = .{ .io = io, .w = &unused, .pipe = &stdout_pipe };
    const q = try gpa.create(shell.Queue);
    defer gpa.destroy(q);
    q.* = .{ .io = io };
    // `--engine reference|fast`: which engine searches (F by default). `--stats-dir` is accepted
    // and ignored: this build writes no files.
    var args = try init.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--stats-dir")) _ = args.next();
        if (std.mem.eql(u8, arg, "--engine")) {
            const which = args.next() orelse "";
            if (std.mem.eql(u8, which, "fast")) shell.engine_kind = .fast else if (std.mem.eql(u8, which, "reference")) shell.engine_kind = .reference else {
                win7_io.stderrWrite("supercon: --engine takes `reference` or `fast`\n");
                return error.BadArgument;
            }
        }
    }
    const e = try gpa.create(shell.Engine);
    defer gpa.destroy(e);
    e.* = try shell.Engine.init(io, out, q, gpa);
    defer e.deinit(gpa);
    const t = try win7_io.Thread.spawn(shell.Engine, shell.Engine.run, e);
    shell.serve(e, stdin.reader());
    t.join();
}
