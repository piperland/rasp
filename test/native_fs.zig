const std = @import("std");
const builtin = @import("builtin");
const rasp = @import("rasp");

test "native filesystem probe: sanitized portable names are creatable on host OS" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const raw_inputs = [_][]const u8{
        "Report?.pdf",
        "CON.txt",
        "COM¹.txt",
        "Invoice: December.pdf",
        "report.txt...",
        "日本語.pdf",
        "தமிழ்.txt",
        "Résumé.docx",
        "📁 notes.txt",
        ".env",
        "...",
        "CON___",
    };

    for (raw_inputs, 0..) |raw, idx| {
        const clean = try rasp.sanitize(alloc, raw, .{ .platform = .portable });
        defer alloc.free(clean);
        try std.testing.expect(rasp.isValid(clean, .{ .platform = .portable }));

        // Prefix with index so distinct raw inputs that sanitize to the same name do not collide.
        const unique = try std.fmt.allocPrint(alloc, "{d}_{s}", .{ idx, clean });
        defer alloc.free(unique);
        try std.testing.expect(rasp.isValid(unique, .{ .platform = .portable }));

        const file = try tmp.dir.createFile(io, unique, .{});
        file.close(io);

        // Verify stat succeeds on the created file
        const st = try tmp.dir.statFile(io, unique, .{});
        try std.testing.expectEqual(std.Io.File.Kind.file, st.kind);
    }
}

test "native filesystem probe: host-specific valid and invalid boundary behavior" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const io = std.testing.io;

    // On Linux/POSIX, filenames with ':' or '?' or 'CON.txt' are valid on ext4/tmpfs
    if (builtin.os.tag == .linux) {
        const posix_names = [_][]const u8{
            "CON.txt",
            "Report?.pdf",
            "Invoice: December.pdf",
            "trailing.",
        };
        for (posix_names) |name| {
            try std.testing.expect(rasp.isValid(name, .{ .platform = .posix }));
            const f = try tmp.dir.createFile(io, name, .{});
            f.close(io);
        }
    }

    // On Windows, forbidden characters like '?' and ':' must fail CreateFile
    if (builtin.os.tag == .windows) {
        try std.testing.expectError(error.BadPathName, tmp.dir.createFile(io, "bad?.txt", .{}));
        try std.testing.expect(!rasp.isValid("bad?.txt", .{ .platform = .windows }));
    }
}
