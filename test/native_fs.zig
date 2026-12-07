const std = @import("std");
const builtin = @import("builtin");
const rasp = @import("rasp");

test "native filesystem probe: exact unaltered sanitized portable names are creatable on host OS" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const raw_inputs = [_][]const u8{
        "Report?.pdf",
        "CON.txt",
        "COM¹.txt",
        "CONIN$.log",
        "Invoice: December.pdf",
        "report.txt...",
        "日本語.pdf",
        "தமிழ்.txt",
        "Résumé.docx",
        "📁 notes.txt",
        ".env",
        "...",
        "CON___",
        "../../etc/passwd",
    };

    // Create each exact unaltered sanitized filename in its own isolated subdirectory
    // so collisions between distinct inputs never require altering the filename under test.
    for (raw_inputs, 0..) |raw, idx| {
        const clean = try rasp.sanitize(alloc, raw, .{ .platform = .portable });
        defer alloc.free(clean);
        try std.testing.expect(rasp.isValid(clean, .{ .platform = .portable }));

        var sub_name_buf: [16]u8 = undefined;
        const sub_name = try std.fmt.bufPrint(&sub_name_buf, "case_{d}", .{idx});
        try tmp.dir.createDir(io, sub_name, .default_dir);
        var sub_dir = try tmp.dir.openDir(io, sub_name, .{});
        defer sub_dir.close(io);

        // Test the exact sanitized filename without any prefix or modification.
        const file = try sub_dir.createFile(io, clean, .{});
        file.close(io);

        const st = try sub_dir.statFile(io, clean, .{});
        try std.testing.expectEqual(std.Io.File.Kind.file, st.kind);
    }
}

test "native filesystem probe: OS-specific behavior vs library policy" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const io = std.testing.io;

    // Linux/POSIX: ext4/tmpfs allow ':', '?', trailing '.', and Windows device names.
    // Confirms that .posix policy matches POSIX filesystem rules rather than over-applying Windows rules.
    if (builtin.os.tag == .linux) {
        const posix_names = [_][]const u8{
            "CON.txt",
            "COM¹.txt",
            "Report?.pdf",
            "Invoice: December.pdf",
            "trailing.",
        };
        for (posix_names) |name| {
            try std.testing.expect(rasp.isValid(name, .{ .platform = .posix }));
            const f = try tmp.dir.createFile(io, name, .{});
            f.close(io);
            try tmp.dir.deleteFile(io, name);
        }
    }

    // macOS: APFS/BSD permits '?' and Windows device names; ':' is accepted at the BSD VFS layer
    // (where Finder displays it as '/') but disallowed by Rasp's Finder-safe .macos policy.
    if (builtin.os.tag == .macos) {
        const mac_valid = [_][]const u8{
            "CON.txt",
            "COM¹.txt",
            "Report?.pdf",
            "trailing.",
            "日本語.pdf",
        };
        for (mac_valid) |name| {
            try std.testing.expect(rasp.isValid(name, .{ .platform = .macos }));
            const f = try tmp.dir.createFile(io, name, .{});
            f.close(io);
            try tmp.dir.deleteFile(io, name);
        }
        // Verify .macos policy rejects ':' (Finder/HFS+ API rule, not a BSD VFS prohibition)
        try std.testing.expect(!rasp.isValid("Invoice: December.pdf", .{ .platform = .macos }));
    }

    // Windows: verify documented forbidden characters fail native CreateFile (without ever
    // touching raw DOS device names like CON or NUL directly).
    if (builtin.os.tag == .windows) {
        const win_bad_chars = [_][]const u8{
            "bad?.txt",
            "bad*.txt",
            "bad<.txt",
            "bad>.txt",
            "bad|.txt",
        };
        for (win_bad_chars) |bad| {
            try std.testing.expect(!rasp.isValid(bad, .{ .platform = .windows }));
            try std.testing.expectError(error.BadPathName, tmp.dir.createFile(io, bad, .{}));
        }
    }
}
