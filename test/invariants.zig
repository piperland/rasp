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
        // Semantically justify expected errors rather than blindly accepting parity.
        switch (err) {
            error.EmptyResult => try std.testing.expect(opts.fallback == null),
            error.BudgetTooSmall => {},
            else => return err,
        }
        var big_buf: [4096]u8 = undefined;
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

    // 6. API consistency across exact, 1-byte-short, oversized, and empty output buffers
    const exact_buf = try alloc.alloc(u8, alloc_res.len);
    defer alloc.free(exact_buf);
    const into_exact = try rasp.sanitizeInto(exact_buf, input, opts);
    try std.testing.expectEqualStrings(alloc_res, into_exact);

    const over_buf = try alloc.alloc(u8, alloc_res.len + 64);
    defer alloc.free(over_buf);
    const into_over = try rasp.sanitizeInto(over_buf, input, opts);
    try std.testing.expectEqualStrings(alloc_res, into_over);

    if (alloc_res.len > 0) {
        const short_buf = try alloc.alloc(u8, alloc_res.len - 1);
        defer alloc.free(short_buf);
        try std.testing.expectError(error.BufferTooSmall, rasp.sanitizeInto(short_buf, input, opts));

        var empty_buf: [0]u8 = .{};
        try std.testing.expectError(error.BufferTooSmall, rasp.sanitizeInto(&empty_buf, input, opts));
    }
}

test "regression: exact-sized caller buffer with large custom max_len (Finding 1)" {
    // Exact CTO reproduction: final output "x" is 1 byte while intermediate ".." is 2 bytes and max_len is 2000.
    const opts: rasp.SanitizeOptions = .{
        .platform = .posix,
        .max_len = 2000,
        .fallback = "x",
    };
    var buf: [1]u8 = undefined;
    const result = try rasp.sanitizeInto(&buf, "..", opts);
    try std.testing.expectEqualStrings("x", result);

    // Intermediate much longer than final output (2000 dots/spaces -> 1-byte fallback "x")
    const dots = @as([2000]u8, @splat('.'));
    const res2 = try rasp.sanitizeInto(&buf, &dots, .{
        .platform = .portable,
        .max_len = 4096,
        .fallback = "x",
    });
    try std.testing.expectEqualStrings("x", res2);

    // Stripping 2000 invalid chars leaving 3-byte valid name in exact 3-byte buffer
    var mixed: [2003]u8 = @splat('?');
    mixed[0] = 'a';
    mixed[1000] = 'b';
    mixed[2002] = 'c';
    var buf3: [3]u8 = undefined;
    const res3 = try rasp.sanitizeInto(&buf3, &mixed, .{
        .platform = .portable,
        .max_len = 5000,
        .replacement = "",
    });
    try std.testing.expectEqualStrings("abc", res3);
}

test "regression: large extension preservation above 1024 bytes across all length units (Finding 2)" {
    const alloc = std.testing.allocator;

    // Exact CTO reproduction: 2000-byte ASCII stem + "." + 1100-byte extension, .posix, max_len = 1200.
    const stem_part = @as([2000]u8, @splat('s'));
    const ext_part = ".".* ++ @as([1100]u8, @splat('e'));
    const input = stem_part ++ ext_part;

    const opts: rasp.SanitizeOptions = .{
        .platform = .posix,
        .max_len = 1200,
        .preserve_extension = true,
    };
    const res = try rasp.sanitize(alloc, &input, opts);
    defer alloc.free(res);

    try std.testing.expectEqual(@as(usize, 1200), res.len);
    try std.testing.expect(std.mem.endsWith(u8, res, &ext_part));
    try std.testing.expect(std.mem.startsWith(u8, res, &@as([99]u8, @splat('s'))));

    // Exact-sized caller buffer must also succeed with zero heap allocations
    const exact = try alloc.alloc(u8, 1200);
    defer alloc.free(exact);
    const res_into = try rasp.sanitizeInto(exact, &input, opts);
    try std.testing.expectEqualStrings(res, res_into);

    // Large multibyte Unicode extension (400 CJK chars = 1200 UTF-8 bytes, 400 UTF-16 units)
    const cjk_ext = try alloc.alloc(u8, 1 + 400 * 3);
    defer alloc.free(cjk_ext);
    cjk_ext[0] = '.';
    for (0..400) |k| {
        @memcpy(cjk_ext[1 + k * 3 .. 1 + (k + 1) * 3], "日");
    }
    const u_in = try std.mem.concat(alloc, u8, &.{ &@as([500]u8, @splat('a')), cjk_ext });
    defer alloc.free(u_in);

    // UTF-8 bytes budget = 1300 -> 99 'a' + 1201-byte ext
    try checkAllInvariants(alloc, u_in, .{
        .platform = .portable,
        .max_len = 1300,
        .length_unit = .utf8_bytes,
        .preserve_extension = true,
    });
    const u_utf8 = try rasp.sanitize(alloc, u_in, .{
        .platform = .portable,
        .max_len = 1300,
        .length_unit = .utf8_bytes,
        .preserve_extension = true,
    });
    defer alloc.free(u_utf8);
    try std.testing.expect(std.mem.endsWith(u8, u_utf8, cjk_ext));

    // UTF-16 code units budget = 450 -> 49 'a' + 401 UTF-16 unit ext
    try checkAllInvariants(alloc, u_in, .{
        .platform = .windows,
        .max_len = 450,
        .length_unit = .utf16_code_units,
        .preserve_extension = true,
    });
    const u_utf16 = try rasp.sanitize(alloc, u_in, .{
        .platform = .windows,
        .max_len = 450,
        .length_unit = .utf16_code_units,
        .preserve_extension = true,
    });
    defer alloc.free(u_utf16);
    try std.testing.expect(std.mem.endsWith(u8, u_utf16, cjk_ext));

    // Code points budget = 420 -> 19 'a' + 401 code-point ext
    try checkAllInvariants(alloc, u_in, .{
        .platform = .macos,
        .max_len = 420,
        .length_unit = .code_points,
        .preserve_extension = true,
    });
}

test "regression: boundary budgets around 256, 341, 342, 1023, 1024, 1025, 2000" {
    const alloc = std.testing.allocator;
    const budgets = [_]usize{ 1, 3, 255, 256, 341, 342, 1023, 1024, 1025, 2000 };
    const long_dirty_arr = "CON?".* ++ @as([1500]u8, @splat('x')) ++ ".pdf".*;
    const long_dirty: []const u8 = &long_dirty_arr;

    for (budgets) |b| {
        for ([_]rasp.LengthUnit{ .utf8_bytes, .utf16_code_units, .code_points }) |u| {
            try checkAllInvariants(alloc, long_dirty, .{
                .platform = .portable,
                .max_len = b,
                .length_unit = u,
            });
            try checkAllInvariants(alloc, "..", .{
                .platform = .posix,
                .max_len = b,
                .length_unit = u,
                .fallback = "x",
            });
        }
    }

    // Truncating fallback "CONSOLE" to max_len = 3 produces reserved "CON" -> must fail with BudgetTooSmall
    try std.testing.expectError(error.BudgetTooSmall, rasp.sanitize(alloc, "", .{
        .platform = .portable,
        .max_len = 3,
        .fallback = "CONSOLE",
    }));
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

    const big = try rasp.sanitize(alloc, &("a?".* ++ @as([1200]u8, @splat('b'))), .{
        .platform = .portable,
        .max_len = 1200,
    });
    alloc.free(big);
}

test "allocation failure resilience (OOM injection)" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocFailureCase, .{});
}

test "regression: maxInt(usize) budget arithmetic safety" {
    const alloc = std.testing.allocator;
    const opts: rasp.SanitizeOptions = .{
        .platform = .portable,
        .replacement = "____",
        .max_len = std.math.maxInt(usize),
        .length_unit = .utf8_bytes,
    };
    const res = try rasp.sanitize(alloc, "a?b?c.txt", opts);
    defer alloc.free(res);
    try std.testing.expectEqualStrings("a____b____c.txt", res);

    var buf: [32]u8 = undefined;
    const into = try rasp.sanitizeInto(&buf, "a?b?c.txt", opts);
    try std.testing.expectEqualStrings(res, into);

    // Many spaces before dot in reserved-name scanner must never overflow pending_spaces
    var spaces: [256]u8 = @splat(' ');
    spaces[0] = 'C';
    spaces[1] = 'O';
    spaces[2] = 'N';
    spaces[252] = '.';
    spaces[253] = 't';
    spaces[254] = 'x';
    spaces[255] = 't';
    const res_sp = try rasp.sanitize(alloc, &spaces, .{
        .platform = .portable,
        .max_len = std.math.maxInt(usize),
    });
    defer alloc.free(res_sp);
    try std.testing.expect(std.mem.startsWith(u8, res_sp, "_CON"));
    try std.testing.expect(rasp.isValid(res_sp, .{ .platform = .portable, .max_len = std.math.maxInt(usize) }));
}
