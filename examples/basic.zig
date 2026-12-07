const std = @import("std");
const rasp = @import("rasp");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    const inputs = [_][]const u8{
        "Report?.pdf",
        "CON.txt",
        "COM¹.txt",
        "Invoice: December.pdf",
        "report.txt...",
        "日本語.pdf",
    };

    var stdout_buf: [1024]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(init.io, &stdout_buf);

    for (inputs) |raw| {
        if (try rasp.validate(raw, .{ .platform = .portable })) |diag| {
            const clean = try rasp.sanitize(allocator, raw, .{ .platform = .portable });
            defer allocator.free(clean);
            try stdout_w.interface.print("{s} -> {s} ({s})\n", .{ raw, clean, diag.message() });
        } else {
            try stdout_w.interface.print("{s} -> valid\n", .{raw});
        }
    }
    try stdout_w.interface.flush();
}
