const std = @import("std");
const rasp = @import("rasp");

const BenchResult = struct {
    name: []const u8,
    iters: usize,
    median_ns_per_op: f64,
    ops_per_sec: f64,
};

const BufInputCtx = struct {
    buf: []u8,
    input: []const u8,
};

const BatchCtx = struct {
    buf: []u8,
    items: []const []const u8,
};

fn runBench(
    io: std.Io,
    name: []const u8,
    warmup: usize,
    iters: usize,
    comptime func: anytype,
    ctx: anytype,
) !BenchResult {
    var sink: usize = 0;
    for (0..warmup) |_| {
        sink +%= try func(ctx);
    }

    var trials: [3]f64 = undefined;
    for (0..3) |t| {
        const start = std.Io.Clock.awake.now(io);
        for (0..iters) |_| {
            sink +%= try func(ctx);
        }
        const end = std.Io.Clock.awake.now(io);
        const total_ns: f64 = @floatFromInt(start.durationTo(end).toNanoseconds());
        trials[t] = total_ns / @as(f64, @floatFromInt(iters));
    }
    std.mem.doNotOptimizeAway(sink);

    std.mem.sort(f64, &trials, {}, std.sort.asc(f64));
    const median = trials[1];
    const ops_per_sec = if (median > 0) 1_000_000_000.0 / median else 0.0;

    return .{
        .name = name,
        .iters = iters,
        .median_ns_per_op = median,
        .ops_per_sec = ops_per_sec,
    };
}

/// Minimal ASCII-only byte-copy baseline (replaces Windows forbidden ASCII chars only;
/// does NOT validate UTF-8, reserved names, trailing chars, or extensions).
fn naiveAsciiBaseline(out: []u8, input: []const u8) usize {
    const n = @min(input.len, @min(out.len, 255));
    for (input[0..n], 0..) |b, i| {
        out[i] = switch (b) {
            0...31, '<', '>', ':', '"', '/', '\\', '|', '?', '*' => '_',
            else => b,
        };
    }
    return n;
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const io = init.io;

    const long_ascii_arr = @as([400]u8, @splat('a')) ++ ".pdf".*;
    const long_ascii: []const u8 = &long_ascii_arr;
    const long_unicode: []const u8 =
        "日本語テスト文書日本語テスト文書日本語テスト文書日本語テスト文書" ++
        "日本語テスト文書日本語テスト文書日本語テスト文書日本語テスト文書" ++
        "日本語テスト文書日本語テスト文書日本語テスト文書日本語テスト文書" ++
        "日本語テスト文書日本語テスト文書日本語テスト文書日本語テスト文書.pdf";
    const batch = [_][]const u8{
        "Report.pdf",
        "Report?.pdf",
        "CON.txt",
        "COM¹.txt",
        "Invoice: December.pdf",
        "report.txt...",
        "日本語.pdf",
        "📁 notes.txt",
        long_ascii,
        "../../etc/passwd",
    };

    var out_buf: [512]u8 = undefined;

    const results = [_]BenchResult{
        try runBench(io, "baseline/naive-ascii-short", 10_000, 1_000_000, struct {
            fn f(buf: []u8) !usize {
                var inp: []const u8 = "Invoice: December?.pdf";
                std.mem.doNotOptimizeAway(&inp);
                const n = naiveAsciiBaseline(buf, inp);
                std.mem.doNotOptimizeAway(buf.ptr);
                return n;
            }
        }.f, &out_buf),
        try runBench(io, "validate/valid-short-ascii", 10_000, 1_000_000, struct {
            fn f(_: void) !usize {
                return if (rasp.isValid("quarterly-report-2026.pdf", .{ .platform = .portable })) 1 else 0;
            }
        }.f, {}),
        try runBench(io, "validate/invalid-short-ascii", 10_000, 1_000_000, struct {
            fn f(_: void) !usize {
                return if (rasp.isValid("Invoice: December?.pdf", .{ .platform = .portable })) 1 else 0;
            }
        }.f, {}),
        try runBench(io, "validate/valid-unicode", 10_000, 1_000_000, struct {
            fn f(_: void) !usize {
                return if (rasp.isValid("日本語_தமிழ்_Résumé.docx", .{ .platform = .portable })) 1 else 0;
            }
        }.f, {}),
        try runBench(io, "sanitizeInto/already-valid", 10_000, 1_000_000, struct {
            fn f(buf: []u8) !usize {
                const s = try rasp.sanitizeInto(buf, "quarterly-report-2026.pdf", .{ .platform = .portable });
                return s.len;
            }
        }.f, &out_buf),
        try runBench(io, "sanitizeInto/short-ascii-dirty", 10_000, 1_000_000, struct {
            fn f(buf: []u8) !usize {
                const s = try rasp.sanitizeInto(buf, "Invoice: December?.pdf", .{ .platform = .portable });
                return s.len;
            }
        }.f, &out_buf),
        try runBench(io, "sanitizeInto/reserved-name", 10_000, 1_000_000, struct {
            fn f(buf: []u8) !usize {
                const s = try rasp.sanitizeInto(buf, "COM¹.txt", .{ .platform = .portable });
                return s.len;
            }
        }.f, &out_buf),
        try runBench(io, "sanitizeInto/long-ascii-truncate-ext", 5_000, 200_000, struct {
            fn f(ctx: BufInputCtx) !usize {
                const s = try rasp.sanitizeInto(ctx.buf, ctx.input, .{ .platform = .portable });
                return s.len;
            }
        }.f, BufInputCtx{ .buf = &out_buf, .input = long_ascii }),
        try runBench(io, "sanitizeInto/long-unicode-truncate-ext", 5_000, 200_000, struct {
            fn f(ctx: BufInputCtx) !usize {
                const s = try rasp.sanitizeInto(ctx.buf, ctx.input, .{ .platform = .portable });
                return s.len;
            }
        }.f, BufInputCtx{ .buf = &out_buf, .input = long_unicode }),
        try runBench(io, "sanitize/alloc-short-ascii-dirty", 5_000, 500_000, struct {
            fn f(a: std.mem.Allocator) !usize {
                const s = try rasp.sanitize(a, "Invoice: December?.pdf", .{ .platform = .portable });
                defer a.free(s);
                return s.len;
            }
        }.f, alloc),
        try runBench(io, "sanitizeInto/batch-10-mixed", 2_000, 100_000, struct {
            fn f(ctx: BatchCtx) !usize {
                var total: usize = 0;
                for (ctx.items) |item| {
                    const s = try rasp.sanitizeInto(ctx.buf, item, .{ .platform = .portable });
                    total += s.len;
                }
                return total;
            }
        }.f, BatchCtx{ .buf = &out_buf, .items = &batch }),
    };

    var stdout_buf: [4096]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    try stdout_w.interface.print("{s:<40} {s:>10} {s:>12} {s:>14}\n", .{
        "Workload", "Iters", "median ns/op", "ops/sec",
    });
    for (results) |r| {
        try stdout_w.interface.print("{s:<40} {d:>10} {d:>12.1} {d:>14.0}\n", .{
            r.name, r.iters, r.median_ns_per_op, r.ops_per_sec,
        });
    }
    try stdout_w.interface.flush();
}
