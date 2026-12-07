const std = @import("std");
const rasp = @import("rasp");

/// Meaningful external consumer workload exercising all 6 public Rasp APIs
/// across hosted OS cross-compilation targets.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    if (!rasp.isValid("日本語.pdf", .{ .platform = .portable })) return error.ValidCheckFailed;
    if (!rasp.isReservedName("COM¹.txt", .windows)) return error.ReservedCheckFailed;

    const diag = (try rasp.validate("CON.txt", .{ .platform = .portable })) orelse return error.MissingDiag;
    if (diag.kind != .reserved_name) return error.WrongDiag;

    const u16_len = try rasp.measureLength("📁.txt", .utf16_code_units);
    if (u16_len != 6) return error.LengthCheckFailed;

    const allocated = try rasp.sanitize(allocator, "Report?.pdf", .{ .platform = .portable });
    defer allocator.free(allocated);
    if (!std.mem.eql(u8, allocated, "Report_.pdf")) return error.AllocSanitizeFailed;

    var buf: [64]u8 = undefined;
    const into = try rasp.sanitizeInto(&buf, "Invoice: December.pdf", .{ .platform = .portable });
    if (!std.mem.eql(u8, into, "Invoice_ December.pdf")) return error.IntoSanitizeFailed;
}
