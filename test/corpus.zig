const std = @import("std");
const rasp = @import("rasp");

test "windows forbidden ASCII characters and control chars across platforms" {
    const alloc = std.testing.allocator;
    const win_forbidden = [_][]const u8{
        "a<b.txt",
        "a>b.txt",
        "a:b.txt",
        "a\"b.txt",
        "a|b.txt",
        "a?b.txt",
        "a*b.txt",
    };

    for (win_forbidden) |name| {
        // Portable & Windows reject with .forbidden_char at offset 1
        for ([_]rasp.Platform{ .portable, .windows }) |plat| {
            const diag = (try rasp.validate(name, .{ .platform = plat })).?;
            try std.testing.expectEqual(rasp.IssueKind.forbidden_char, diag.kind);
            try std.testing.expectEqual(@as(usize, 1), diag.offset);
            try std.testing.expectEqual(@as(usize, 1), diag.len);

            const clean = try rasp.sanitize(alloc, name, .{ .platform = plat });
            defer alloc.free(clean);
            try std.testing.expectEqualStrings("a_b.txt", clean);
            try std.testing.expect(rasp.isValid(clean, .{ .platform = plat }));
        }

        // POSIX accepts all 7 of these
        try std.testing.expect(rasp.isValid(name, .{ .platform = .posix }));
        const posix_clean = try rasp.sanitize(alloc, name, .{ .platform = .posix });
        defer alloc.free(posix_clean);
        try std.testing.expectEqualStrings(name, posix_clean);
    }

    // macOS rejects ':' only among those 7
    const mac_diag = (try rasp.validate("a:b.txt", .{ .platform = .macos })).?;
    try std.testing.expectEqual(rasp.IssueKind.forbidden_char, mac_diag.kind);
    try std.testing.expectEqual(@as(usize, 1), mac_diag.offset);
    try std.testing.expect(rasp.isValid("a?b.txt", .{ .platform = .macos }));
    try std.testing.expect(rasp.isValid("a*b.txt", .{ .platform = .macos }));
    try std.testing.expect(rasp.isValid("a\\b.txt", .{ .platform = .macos }));

    // Control characters 0x00..0x1F
    var ctrl: [3]u8 = .{ 'a', 0, 'b' };
    for (0..32) |b| {
        ctrl[1] = @intCast(b);
        try std.testing.expect(!rasp.isValid(&ctrl, .{ .platform = .portable }));
        try std.testing.expect(!rasp.isValid(&ctrl, .{ .platform = .windows }));
        if (b == 0) {
            try std.testing.expect(!rasp.isValid(&ctrl, .{ .platform = .posix }));
            try std.testing.expect(!rasp.isValid(&ctrl, .{ .platform = .macos }));
        } else {
            try std.testing.expect(rasp.isValid(&ctrl, .{ .platform = .posix }));
            try std.testing.expect(rasp.isValid(&ctrl, .{ .platform = .macos }));
        }
    }

    // DEL (0x7F) and Unicode C1 controls (U+0080..U+009F): disallowed on portable, allowed on Windows/POSIX/macOS
    try std.testing.expect(!rasp.isValid("a\x7fb", .{ .platform = .portable }));
    try std.testing.expect(rasp.isValid("a\x7fb", .{ .platform = .windows }));
    try std.testing.expect(rasp.isValid("a\x7fb", .{ .platform = .posix }));
    try std.testing.expect(rasp.isValid("a\x7fb", .{ .platform = .macos }));

    // U+0085 (NEXT LINE, UTF-8: 0xC2 0x85)
    try std.testing.expect(!rasp.isValid("a\xc2\x85b", .{ .platform = .portable }));
    try std.testing.expect(rasp.isValid("a\xc2\x85b", .{ .platform = .windows }));
    try std.testing.expect(rasp.isValid("a\xc2\x85b", .{ .platform = .posix }));
}

test "path separators are detected and never silently stripped to basename" {
    const alloc = std.testing.allocator;

    const d1 = (try rasp.validate("dir/file.txt", .{ .platform = .posix })).?;
    try std.testing.expectEqual(rasp.IssueKind.path_separator, d1.kind);
    try std.testing.expectEqual(@as(usize, 3), d1.offset);

    const d2 = (try rasp.validate("dir\\file.txt", .{ .platform = .windows })).?;
    try std.testing.expectEqual(rasp.IssueKind.path_separator, d2.kind);
    try std.testing.expectEqual(@as(usize, 3), d2.offset);

    // Backslash is valid on POSIX and macOS
    try std.testing.expect(rasp.isValid("dir\\file.txt", .{ .platform = .posix }));
    try std.testing.expect(rasp.isValid("dir\\file.txt", .{ .platform = .macos }));

    // Sanitization replaces separators rather than discarding directory components
    const s1 = try rasp.sanitize(alloc, "../../etc/passwd", .{ .platform = .portable });
    defer alloc.free(s1);
    try std.testing.expectEqualStrings(".._.._etc_passwd", s1);

    const s2 = try rasp.sanitize(alloc, "C:\\Users\\Alice\\report.pdf", .{ .platform = .portable });
    defer alloc.free(s2);
    try std.testing.expectEqualStrings("C__Users_Alice_report.pdf", s2);
}

test "windows reserved device names, superscripts, extensions, and near-matches" {
    const alloc = std.testing.allocator;

    const reserved = [_][]const u8{
        "CON",        "con",      "Con",        "PRN",     "AUX",     "NUL",
        "COM1",       "COM2",     "COM3",       "COM4",    "COM5",    "COM6",
        "COM7",       "COM8",     "COM9",       "com5",    "LPT1",    "LPT2",
        "LPT3",       "LPT4",     "LPT5",       "LPT6",    "LPT7",    "LPT8",
        "LPT9",       "lpt9",
        "COM¹",
        "COM²",
        "COM³",
        "com¹",
        "LPT¹",
        "LPT²",
        "LPT³",
        "lpt³",
        "CONIN$",     "conin$",   "CONOUT$",    "ConOut$", "CON.txt", "con.PDF",
        "NUL.tar.gz",
        "COM¹.txt",
        "LPT².docx",
        "AUX.",       "CON .txt", "NUL   .log",
    };

    for (reserved) |name| {
        try std.testing.expect(rasp.isReservedName(name, .windows));
        try std.testing.expect(rasp.isReservedName(name, .portable));
        try std.testing.expect(!rasp.isReservedName(name, .posix));
        try std.testing.expect(!rasp.isReservedName(name, .macos));

        const diag = (try rasp.validate(name, .{ .platform = .portable })).?;
        try std.testing.expectEqual(rasp.IssueKind.reserved_name, diag.kind);
        try std.testing.expectEqual(@as(usize, 0), diag.offset);

        const clean = try rasp.sanitize(alloc, name, .{ .platform = .portable });
        defer alloc.free(clean);
        try std.testing.expect(rasp.isValid(clean, .{ .platform = .portable }));
        try std.testing.expect(!rasp.isReservedName(clean, .portable));
        try std.testing.expect(std.mem.startsWith(u8, clean, "_"));

        // Must be preserved on POSIX and macOS
        try std.testing.expect(rasp.isValid(name, .{ .platform = .posix }));
        try std.testing.expect(rasp.isValid(name, .{ .platform = .macos }));
    }

    // Valid near-matches that MUST NOT be rejected
    const near_matches = [_][]const u8{
        "CON1",    "CON0",   "COM0",           "LPT0",  "COM10",     "LPT10",
        "CONSOLE", "NULL",   "NUL2",           "PRN_1", "AUXILIARY", "_CON",
        ".CON",    "my.CON", "CON-notes.docx", " COM1", "CONIN",     "CONOUT",
    };

    for (near_matches) |name| {
        try std.testing.expect(!rasp.isReservedName(name, .windows));
        try std.testing.expect(rasp.isValid(name, .{ .platform = .portable }));
        const clean = try rasp.sanitize(alloc, name, .{ .platform = .portable });
        defer alloc.free(clean);
        try std.testing.expectEqualStrings(name, clean);
    }
}

test "trailing spaces, trailing periods, dotfiles, and special directory components" {
    const alloc = std.testing.allocator;

    // Special directory components rejected everywhere
    for ([_]rasp.Platform{ .portable, .windows, .posix, .macos }) |plat| {
        for ([_][]const u8{ ".", ".." }) |sp| {
            const d = (try rasp.validate(sp, .{ .platform = plat })).?;
            try std.testing.expectEqual(rasp.IssueKind.special_directory, d.kind);

            const clean = try rasp.sanitize(alloc, sp, .{ .platform = plat });
            defer alloc.free(clean);
            try std.testing.expectEqualStrings("unnamed", clean);
        }
    }

    // Dotfiles are valid everywhere and preserved unchanged
    for ([_][]const u8{ ".env", ".gitignore", ".hidden.tar.gz", "..hidden" }) |dotfile| {
        for ([_]rasp.Platform{ .portable, .windows, .posix, .macos }) |plat| {
            try std.testing.expect(rasp.isValid(dotfile, .{ .platform = plat }));
            const clean = try rasp.sanitize(alloc, dotfile, .{ .platform = plat });
            defer alloc.free(clean);
            try std.testing.expectEqualStrings(dotfile, clean);
        }
    }

    // Trailing periods & spaces: rejected on Windows/portable, valid on POSIX/macOS
    for ([_][]const u8{ "filename.", "filename ", "report.txt...", "notes. . " }) |tname| {
        const d = (try rasp.validate(tname, .{ .platform = .portable })).?;
        try std.testing.expectEqual(rasp.IssueKind.invalid_trailing_char, d.kind);
        try std.testing.expect(rasp.isValid(tname, .{ .platform = .posix }));
        try std.testing.expect(rasp.isValid(tname, .{ .platform = .macos }));
    }

    const r1 = try rasp.sanitize(alloc, "report.txt...", .{ .platform = .portable });
    defer alloc.free(r1);
    try std.testing.expectEqualStrings("report.txt", r1);

    const r2 = try rasp.sanitize(alloc, "...", .{ .platform = .portable });
    defer alloc.free(r2);
    try std.testing.expectEqualStrings("unnamed", r2);

    // "..." is valid on POSIX and macOS
    try std.testing.expect(rasp.isValid("...", .{ .platform = .posix }));
    try std.testing.expect(rasp.isValid("...", .{ .platform = .macos }));
}

test "unicode scripts, combining marks, emoji, and malformed UTF-8" {
    const alloc = std.testing.allocator;

    const valid_unicode = [_][]const u8{
        "日本語.pdf",
        "தமிழ்.txt",
        "Résumé.docx",
        "报告.xlsx",
        "مرحبا.txt",
        "Привет.txt",
        "📁 notes.txt",
        "cafe\xcc\x81.txt", // combining acute accent: preserved without auto-NFC
    };

    for (valid_unicode) |name| {
        for ([_]rasp.Platform{ .portable, .windows, .posix, .macos }) |plat| {
            try std.testing.expect(rasp.isValid(name, .{ .platform = plat }));
            const clean = try rasp.sanitize(alloc, name, .{ .platform = plat });
            defer alloc.free(clean);
            try std.testing.expectEqualStrings(name, clean);
        }
    }

    // Malformed UTF-8 sequences
    const bad_utf8 = [_][]const u8{
        "\x80.txt", // lone continuation byte
        "\xc0\xaf.txt", // overlong '/'
        "\xed\xa0\x80.txt", // UTF-16 surrogate U+D800 encoded in UTF-8
        "\xe2\x82", // truncated 3-byte sequence
        "\xf0\x9f\x93", // truncated 4-byte emoji
        "abc\xffdef.txt", // invalid byte 0xFF
    };

    for (bad_utf8) |bad| {
        for ([_]rasp.Platform{ .portable, .windows, .posix, .macos }) |plat| {
            const d = (try rasp.validate(bad, .{ .platform = plat })).?;
            try std.testing.expectEqual(rasp.IssueKind.invalid_utf8, d.kind);

            const clean = try rasp.sanitize(alloc, bad, .{ .platform = plat });
            defer alloc.free(clean);
            try std.testing.expect(std.unicode.utf8ValidateSlice(clean));
            try std.testing.expect(rasp.isValid(clean, .{ .platform = plat }));
        }
    }
}

test "length budgets, UTF-8 vs UTF-16 units, and extension-preserving truncation" {
    const alloc = std.testing.allocator;

    // 100 CJK characters ("日" = 3 UTF-8 bytes, 1 UTF-16 code unit):
    // 300 UTF-8 bytes (> 255 on portable/posix/macos), 100 UTF-16 units (<= 255 on windows)
    const cjk_100 = try alloc.alloc(u8, 300);
    defer alloc.free(cjk_100);
    for (0..100) |idx| {
        @memcpy(cjk_100[idx * 3 .. idx * 3 + 3], "日");
    }

    try std.testing.expect(rasp.isValid(cjk_100, .{ .platform = .windows }));
    const d_port = (try rasp.validate(cjk_100, .{ .platform = .portable })).?;
    try std.testing.expectEqual(rasp.IssueKind.too_long, d_port.kind);
    try std.testing.expectEqual(@as(usize, 300), d_port.actual_len);
    try std.testing.expectEqual(@as(usize, 255), d_port.max_len);

    // Truncating 300-byte CJK under portable (255 UTF-8 bytes) yields 85 chars = 255 bytes
    const cjk_trunc = try rasp.sanitize(alloc, cjk_100, .{ .platform = .portable });
    defer alloc.free(cjk_trunc);
    try std.testing.expectEqual(@as(usize, 255), cjk_trunc.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(cjk_trunc));

    // 128 supplementary emoji ("📁" = 4 UTF-8 bytes, 2 UTF-16 code units):
    // 256 UTF-16 code units (> 255 on windows!)
    const emoji_128 = try alloc.alloc(u8, 128 * 4);
    defer alloc.free(emoji_128);
    for (0..128) |idx| {
        @memcpy(emoji_128[idx * 4 .. idx * 4 + 4], "📁");
    }
    const d_win = (try rasp.validate(emoji_128, .{ .platform = .windows })).?;
    try std.testing.expectEqual(rasp.IssueKind.too_long, d_win.kind);
    try std.testing.expectEqual(@as(usize, 256), d_win.actual_len);
    try std.testing.expectEqual(@as(usize, 255), d_win.max_len);

    // Sanitizing 128 emoji on windows -> 127 emoji = 254 UTF-16 code units (no split surrogate)
    const emoji_win = try rasp.sanitize(alloc, emoji_128, .{ .platform = .windows });
    defer alloc.free(emoji_win);
    try std.testing.expectEqual(@as(usize, 127 * 4), emoji_win.len);
    try std.testing.expectEqual(@as(usize, 254), try rasp.measureLength(emoji_win, .utf16_code_units));
    try std.testing.expect(rasp.isValid(emoji_win, .{ .platform = .windows }));

    // Extension-preserving truncation
    const t1 = try rasp.sanitize(alloc, "very-long-document-name.pdf", .{
        .platform = .portable,
        .max_len = 12,
        .preserve_extension = true,
    });
    defer alloc.free(t1);
    try std.testing.expectEqualStrings("very-lon.pdf", t1);

    // Extension longer than or equal to max_len falls back to end truncation
    const t2 = try rasp.sanitize(alloc, "a.verylongextension", .{
        .platform = .portable,
        .max_len = 6,
        .preserve_extension = true,
    });
    defer alloc.free(t2);
    try std.testing.expectEqualStrings("a.very", t2);

    // Multibyte boundary with extension preservation: "日本語テスト.pdf" (18 + 4 = 22 bytes), max_len = 12
    // ext = ".pdf" (4 bytes), stem budget = 8 bytes -> 2 CJK chars (6 bytes) + ".pdf" = 10 bytes
    const t3 = try rasp.sanitize(alloc, "日本語テスト.pdf", .{
        .platform = .portable,
        .max_len = 12,
        .preserve_extension = true,
    });
    defer alloc.free(t3);
    try std.testing.expectEqualStrings("日本.pdf", t3);

    // Reserved name introduced by truncation: "CON___" with max_len = 3 -> "_CO"
    const t4 = try rasp.sanitize(alloc, "CON___", .{
        .platform = .portable,
        .max_len = 3,
    });
    defer alloc.free(t4);
    try std.testing.expectEqualStrings("_CO", t4);
    try std.testing.expect(rasp.isValid(t4, .{ .platform = .portable, .max_len = 3 }));

    // Collapse replacements & empty replacement
    const c1 = try rasp.sanitize(alloc, "a???///b.txt", .{
        .platform = .portable,
        .collapse_replacements = true,
    });
    defer alloc.free(c1);
    try std.testing.expectEqualStrings("a_b.txt", c1);

    const c2 = try rasp.sanitize(alloc, "a?b:c.txt", .{
        .platform = .portable,
        .replacement = "",
    });
    defer alloc.free(c2);
    try std.testing.expectEqualStrings("abc.txt", c2);
}

test "configuration errors and empty-result errors" {
    const alloc = std.testing.allocator;

    try std.testing.expectError(error.InvalidMaxLength, rasp.validate("a.txt", .{ .max_len = 0 }));
    try std.testing.expectError(error.InvalidMaxLength, rasp.sanitize(alloc, "a.txt", .{ .max_len = 0 }));
    try std.testing.expectError(error.InvalidReplacement, rasp.sanitize(alloc, "a?b", .{ .replacement = "/" }));
    try std.testing.expectError(error.InvalidReplacement, rasp.sanitize(alloc, "a?b", .{ .replacement = "\xff" }));
    try std.testing.expectError(error.InvalidReservedPrefix, rasp.sanitize(alloc, "CON", .{ .reserved_prefix = "" }));
    try std.testing.expectError(error.InvalidReservedPrefix, rasp.sanitize(alloc, "CON", .{ .reserved_prefix = ".." }));
    try std.testing.expectError(error.InvalidReservedPrefix, rasp.sanitize(alloc, "CON", .{ .reserved_prefix = "?" }));
    try std.testing.expectError(error.InvalidFallback, rasp.sanitize(alloc, "", .{ .fallback = "" }));
    try std.testing.expectError(error.InvalidFallback, rasp.sanitize(alloc, "", .{ .fallback = "CON" }));
    try std.testing.expectError(error.InvalidFallback, rasp.sanitize(alloc, "", .{ .fallback = "a/b" }));
    try std.testing.expectError(error.EmptyResult, rasp.sanitize(alloc, "...", .{ .fallback = null }));
    try std.testing.expectError(error.EmptyResult, rasp.sanitize(alloc, "", .{ .fallback = null }));
}
