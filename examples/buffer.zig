const std = @import("std");
const rasp = @import("rasp");

pub fn main(init: std.process.Init) !void {
    var buf: [255]u8 = undefined;
    const clean = try rasp.sanitizeInto(&buf, "Invoice: Q4?.pdf", .{
        .platform = .portable,
        .collapse_replacements = true,
    });

    var stdout_buf: [256]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(init.io, &stdout_buf);
    try stdout_w.interface.print("Sanitized (zero-alloc): {s}\n", .{clean});
    try stdout_w.interface.flush();
}
