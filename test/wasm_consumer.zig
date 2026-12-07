const std = @import("std");
const rasp = @import("rasp");

// 64 KiB static inputs for 32-bit arithmetic-overflow regression without allocating huge outputs.
const repeated_invalid: [65_536]u8 = @splat('?');
const large_ascii_replacement: [65_536]u8 = @splat('a');
const large_cjk_replacement: [21_846 * 3]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var buf: [21_846 * 3]u8 = undefined;
    var i: usize = 0;
    while (i < 21_846) : (i += 1) {
        buf[i * 3 + 0] = 0xE6; // '日' UTF-8
        buf[i * 3 + 1] = 0x97;
        buf[i * 3 + 2] = 0xA5;
    }
    break :blk buf;
};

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

    // 32-bit overflow-safe budget comparison: 65,536 * 65,536 == 2^32 (maxInt(u32) + 1).
    // Under .utf8_bytes with max_len = maxInt(usize), truncates cleanly without overflowing u32
    // and reports BufferTooSmall for a 64-byte output buffer (no allocation attempted).
    const utf8_opts: rasp.SanitizeOptions = .{
        .platform = .portable,
        .replacement = &large_ascii_replacement,
        .max_len = std.math.maxInt(usize),
        .length_unit = .utf8_bytes,
    };
    if (rasp.sanitizeInto(&out_buf, &repeated_invalid, utf8_opts)) |_| {
        return 12;
    } else |err| {
        if (err != error.BufferTooSmall) return 13;
    }

    // 32-bit unrepresentable output byte count: 65,536 * 65,538 bytes > maxInt(u32) while
    // UTF-16 code units (65,536 * 21,846 = 1.43B) remain within maxInt(u32).
    // Both sanitize and sanitizeInto must return error.OutputTooLarge without allocating.
    const u16_opts: rasp.SanitizeOptions = .{
        .platform = .windows,
        .replacement = &large_cjk_replacement,
        .max_len = std.math.maxInt(usize),
        .length_unit = .utf16_code_units,
    };
    if (rasp.sanitizeInto(&out_buf, &repeated_invalid, u16_opts)) |_| {
        return 14;
    } else |err| {
        if (err != error.OutputTooLarge) return 15;
    }
    if (rasp.sanitize(fba.allocator(), &repeated_invalid, u16_opts)) |_| {
        return 16;
    } else |err| {
        if (err != error.OutputTooLarge) return 17;
    }

    return 0;
}
