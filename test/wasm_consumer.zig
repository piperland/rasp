const std = @import("std");
const rasp = @import("rasp");

/// Freestanding WebAssembly consumer instantiating all 6 public Rasp APIs
/// using a fixed-buffer allocator with zero OS or libc dependencies.
export fn rasp_selftest() callconv(.c) u32 {
    if (!rasp.isValid("日本語.pdf", .{ .platform = .portable })) return 1;
    if (!rasp.isReservedName("COM¹.txt", .windows)) return 2;

    const diag = (rasp.validate("CON.txt", .{ .platform = .portable }) catch return 3) orelse return 4;
    if (diag.kind != .reserved_name) return 5;

    const u16_len = rasp.measureLength("📁.txt", .utf16_code_units) catch return 6;
    if (u16_len != 6) return 7;

    var heap_mem: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&heap_mem);
    const allocated = rasp.sanitize(fba.allocator(), "Report?.pdf", .{ .platform = .portable }) catch return 8;
    if (!std.mem.eql(u8, allocated, "Report_.pdf")) return 9;

    var out_buf: [64]u8 = undefined;
    const into = rasp.sanitizeInto(&out_buf, "COM¹.txt", .{ .platform = .portable }) catch return 10;
    if (!std.mem.eql(u8, into, "_COM¹.txt")) return 11;

    return 0;
}
