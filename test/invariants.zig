const std = @import("std");
const rasp = @import("rasp");

fn checkAllInvariants(
    alloc: std.mem.Allocator,
    input: []const u8,
    opts: rasp.SanitizeOptions,
) !void {
    const val_opts: rasp.ValidateOptions = .{
        .platform = opts.platform,
        .max_len = opts.max_len,
        .length_unit = opts.length_unit,
    };

    const was_valid = rasp.isValid(input, val_opts);
    const alloc_res = rasp.sanitize(alloc, input, opts) catch |err| {
        // If sanitize fails, sanitizeInto must fail with the exact same error.
        var big_buf: [2048]u8 = undefined;
        const into_res = rasp.sanitizeInto(&big_buf, input, opts);
        try std.testing.expectError(err, into_res);
        return;
    };
    defer alloc.free(alloc_res);

    // 1. Valid output
    const post_diag = try rasp.validate(alloc_res, val_opts);
    try std.testing.expect(post_diag == null);

    // 2. Unicode integrity
    try std.testing.expect(std.unicode.utf8ValidateSlice(alloc_res));

    // 3. Length compliance
    const unit = opts.length_unit orelse opts.platform.defaultLengthUnit();
    const max_len = opts.max_len orelse opts.platform.defaultMaxLen();
    const actual = try rasp.measureLength(alloc_res, unit);
    try std.testing.expect(actual <= max_len);

    // 4. Preservation
    if (was_valid) {
        try std.testing.expectEqualStrings(input, alloc_res);
    }

    // 5. Idempotence
    const second = try rasp.sanitize(alloc, alloc_res, opts);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(alloc_res, second);

    // 6. API consistency & tight buffer boundary
    const exact_buf = try alloc.alloc(u8, alloc_res.len);
    defer alloc.free(exact_buf);
    const into_exact = try rasp.sanitizeInto(exact_buf, input, opts);
    try std.testing.expectEqualStrings(alloc_res, into_exact);

    if (alloc_res.len > 0) {
        const short_buf = try alloc.alloc(u8, alloc_res.len - 1);
        defer alloc.free(short_buf);
        try std.testing.expectError(error.BufferTooSmall, rasp.sanitizeInto(short_buf, input, opts));
    }
}

test "qualification invariants across diverse inputs and options" {
    const alloc = std.testing.allocator;
    const inputs = [_][]const u8{
        "",
        ".",
        "..",
        "...",
        "   ",
        "Report?.pdf",
        "CON.txt",
        "COM¹.txt",
        "CONIN$.log",
        "CON___",
        "Invoice: December.pdf",
        "report.txt...",
        "日本語.pdf",
        "தமிழ்.txt",
        "📁 notes.txt",
        "a/b/c\\d:e*f?g\"h<i|j>k.tar.gz",
        "\x00\x01\x1f\x7f\xc2\x80\xff\xfe",
        &(@as([300]u8, @splat('a')) ++ ".pdf".*),
        "📁📁📁📁📁📁📁📁📁📁" ++ "📁📁📁📁📁📁📁📁📁📁" ++ "📁📁📁📁📁📁📁📁📁📁" ++ ".txt",
        &("CON.".* ++ @as([251]u8, @splat('x'))),
        "???.txt",
    };

    const platforms = [_]rasp.Platform{ .portable, .windows, .posix, .macos };
    const max_lens = [_]?usize{ null, 1, 3, 4, 10, 64 };
    const replacements = [_][]const u8{ "_", "", "--" };

    for (inputs) |inp| {
        for (platforms) |plat| {
            for (max_lens) |ml| {
                for (replacements) |rep| {
                    try checkAllInvariants(alloc, inp, .{
                        .platform = plat,
                        .max_len = ml,
                        .replacement = rep,
                        .collapse_replacements = false,
                        .preserve_extension = true,
                    });
                    try checkAllInvariants(alloc, inp, .{
                        .platform = plat,
                        .max_len = ml,
                        .replacement = rep,
                        .collapse_replacements = true,
                        .preserve_extension = false,
                    });
                }
            }
        }
    }
}

test "large custom max_len (> 1024) API consistency" {
    const alloc = std.testing.allocator;
    const long_in = try alloc.alloc(u8, 1500);
    defer alloc.free(long_in);
    @memset(long_in, 'a');
    long_in[10] = '?';
    long_in[1499] = '.';

    try checkAllInvariants(alloc, long_in, .{
        .platform = .portable,
        .max_len = 1400,
    });
}

fn allocFailureCase(alloc: std.mem.Allocator) !void {
    const cases = [_][]const u8{
        "valid.txt",
        "Report?.pdf",
        "CON.txt",
        &(@as([400]u8, @splat('a')) ++ ".pdf".*),
        "日本語日本語日本語日本語日本語" ++ "日本語日本語日本語日本語日本語" ++ ".txt",
    };
    for (cases) |c| {
        const res = try rasp.sanitize(alloc, c, .{ .platform = .portable });
        alloc.free(res);
    }

    // Also test large max_len path (> 1024) which allocates temporary work buffer
    const big = try rasp.sanitize(alloc, &("a?".* ++ @as([1200]u8, @splat('b'))), .{
        .platform = .portable,
        .max_len = 1200,
    });
    alloc.free(big);
}

test "allocation failure resilience (OOM injection)" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocFailureCase, .{});
}
