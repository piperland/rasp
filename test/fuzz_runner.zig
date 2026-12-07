const std = @import("std");
const rasp = @import("rasp");

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    var iterations: usize = 1_000_000;
    var seed: u64 = 0x52415350_20260001;

    var args_iter = try std.process.Args.Iterator.initAllocator(init.minimal.args, alloc);
    defer args_iter.deinit();
    _ = args_iter.skip(); // program name
    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "--iterations")) {
            if (args_iter.next()) |val| {
                iterations = try std.fmt.parseInt(usize, val, 10);
            }
        } else if (std.mem.eql(u8, arg, "--seed")) {
            if (args_iter.next()) |val| {
                seed = try std.fmt.parseInt(u64, val, 0);
            }
        }
    }

    var prng = std.Random.DefaultPrng.init(seed);
    const rand = prng.random();

    const platforms = [_]rasp.Platform{ .portable, .windows, .posix, .macos };
    const units = [_]?rasp.LengthUnit{ null, .utf8_bytes, .utf16_code_units, .code_points };
    const replacements = [_][]const u8{ "_", "", "-", "xx" };
    const prefixes = [_][]const u8{ "_", "f_", "x" };
    const fallbacks = [_]?[]const u8{ "unnamed", "_", "f", null };

    const reserved_tokens = [_][]const u8{
        "CON",    "con",     "PRN", "AUX", "NUL", "COM1", "COM9",
        "LPT1",   "LPT9",
        "COM¹",
        "COM²",
        "COM³",
        "LPT¹",
        "LPT²",
        "LPT³",
        "CONIN$", "CONOUT$", ".",   "..",  "...", "   ",
    };
    const unicode_tokens = [_][]const u8{
        "日",
        "本",
        "語",
        "த",
        "மி",
        "ழ்",
        "é",
        "e\xcc\x81",
        "📁",
        "🚀",
        "م",
        "П",
        "\xc2\x85",
        "\x7f",
    };
    const bad_utf8_tokens = [_][]const u8{
        "\x80", "\xc0\xaf", "\xed\xa0\x80", "\xe2\x82", "\xf0\x9f\x93", "\xff", "\xfe", "\x00",
    };
    const ext_tokens = [_][]const u8{
        ".txt", ".pdf", ".tar.gz", ".verylongextensionname", ".", "...", ". ", ".?",
    };

    var input_buf: [512]u8 = undefined;
    var out_buf: [1536]u8 = undefined;
    var ok_count: usize = 0;
    var err_count: usize = 0;

    for (0..iterations) |iter| {
        // Generate diverse adversarial inputs across 5 targeted categories
        const mode = iter % 5;
        var len: usize = 0;
        switch (mode) {
            0 => {
                // Arbitrary random bytes (0..64 bytes)
                len = rand.uintLessThan(usize, 65);
                rand.bytes(input_buf[0..len]);
            },
            1 => {
                // Reserved names + spaces + extensions + trailing junk
                const tok = reserved_tokens[rand.uintLessThan(usize, reserved_tokens.len)];
                @memcpy(input_buf[0..tok.len], tok);
                len = tok.len;
                const extra = rand.uintLessThan(usize, 4);
                for (0..extra) |_| {
                    const ext = ext_tokens[rand.uintLessThan(usize, ext_tokens.len)];
                    if (len + ext.len <= input_buf.len) {
                        @memcpy(input_buf[len .. len + ext.len], ext);
                        len += ext.len;
                    }
                }
            },
            2 => {
                // Unicode & UTF-16 surrogate pair boundary stress (up to 400 bytes)
                const count = rand.uintLessThan(usize, 80);
                for (0..count) |_| {
                    const tok = unicode_tokens[rand.uintLessThan(usize, unicode_tokens.len)];
                    if (len + tok.len <= 400) {
                        @memcpy(input_buf[len .. len + tok.len], tok);
                        len += tok.len;
                    }
                }
                if (rand.boolean()) {
                    const ext = ext_tokens[rand.uintLessThan(usize, ext_tokens.len)];
                    if (len + ext.len <= input_buf.len) {
                        @memcpy(input_buf[len .. len + ext.len], ext);
                        len += ext.len;
                    }
                }
            },
            3 => {
                // Malformed UTF-8 mixed with valid ASCII & forbidden chars
                const count = rand.uintLessThan(usize, 32);
                for (0..count) |_| {
                    const pick = rand.uintLessThan(usize, 3);
                    if (pick == 0) {
                        const tok = bad_utf8_tokens[rand.uintLessThan(usize, bad_utf8_tokens.len)];
                        if (len + tok.len <= input_buf.len) {
                            @memcpy(input_buf[len .. len + tok.len], tok);
                            len += tok.len;
                        }
                    } else if (pick == 1) {
                        const specials = "<>:\"/\\|?*. \t\r\n";
                        if (len < input_buf.len) {
                            input_buf[len] = specials[rand.uintLessThan(usize, specials.len)];
                            len += 1;
                        }
                    } else {
                        if (len < input_buf.len) {
                            input_buf[len] = 'a' + @as(u8, @intCast(rand.uintLessThan(usize, 26)));
                            len += 1;
                        }
                    }
                }
            },
            4 => {
                // Long ASCII + extension boundary
                len = rand.uintLessThan(usize, 320);
                for (0..len) |k| {
                    input_buf[k] = 'a' + @as(u8, @intCast(rand.uintLessThan(usize, 26)));
                }
                const ext = ext_tokens[rand.uintLessThan(usize, ext_tokens.len)];
                if (len + ext.len <= input_buf.len) {
                    @memcpy(input_buf[len .. len + ext.len], ext);
                    len += ext.len;
                }
            },
            else => unreachable,
        }

        const input = input_buf[0..len];
        const plat = platforms[rand.uintLessThan(usize, platforms.len)];
        const unit = units[rand.uintLessThan(usize, units.len)];
        const max_len: ?usize = switch (rand.uintLessThan(usize, 6)) {
            0 => null,
            1 => 1,
            2 => 3,
            3 => 8,
            4 => 32,
            5 => 255,
            else => unreachable,
        };
        const opts: rasp.SanitizeOptions = .{
            .platform = plat,
            .replacement = replacements[rand.uintLessThan(usize, replacements.len)],
            .collapse_replacements = rand.boolean(),
            .reserved_prefix = prefixes[rand.uintLessThan(usize, prefixes.len)],
            .fallback = fallbacks[rand.uintLessThan(usize, fallbacks.len)],
            .max_len = max_len,
            .length_unit = unit,
            .preserve_extension = rand.boolean(),
        };
        const val_opts: rasp.ValidateOptions = .{
            .platform = plat,
            .max_len = max_len,
            .length_unit = unit,
        };

        const was_valid = rasp.isValid(input, val_opts);

        const res_into = rasp.sanitizeInto(&out_buf, input, opts) catch |err| {
            // Verify allocating API returns the exact same error
            if (rasp.sanitize(alloc, input, opts)) |unexpected| {
                alloc.free(unexpected);
                std.debug.print("FAIL iter={d}: sanitizeInto errored ({s}) but sanitize succeeded\n", .{ iter, @errorName(err) });
                return error.InvariantViolation;
            } else |alloc_err| {
                if (alloc_err != err) {
                    std.debug.print("FAIL iter={d}: error mismatch into={s} alloc={s}\n", .{ iter, @errorName(err), @errorName(alloc_err) });
                    return error.InvariantViolation;
                }
            }
            err_count += 1;
            continue;
        };

        ok_count += 1;

        // 1. Valid output
        if ((try rasp.validate(res_into, val_opts)) != null) {
            std.debug.print("FAIL iter={d}: sanitized output failed validation\n", .{iter});
            return error.InvariantViolation;
        }

        // 2. Unicode integrity
        if (!std.unicode.utf8ValidateSlice(res_into)) {
            std.debug.print("FAIL iter={d}: invalid UTF-8 output\n", .{iter});
            return error.InvariantViolation;
        }

        // 3. Preservation
        if (was_valid and !std.mem.eql(u8, input, res_into)) {
            std.debug.print("FAIL iter={d}: valid input was modified\n", .{iter});
            return error.InvariantViolation;
        }

        // 4. Idempotence
        var idem_buf: [1536]u8 = undefined;
        const second = try rasp.sanitizeInto(&idem_buf, res_into, opts);
        if (!std.mem.eql(u8, res_into, second)) {
            std.debug.print("FAIL iter={d}: not idempotent\n", .{iter});
            return error.InvariantViolation;
        }

        // 5. Allocating API parity + exact buffer boundary check (sampled every 16th iter for speed)
        if ((iter & 15) == 0) {
            const alloc_res = try rasp.sanitize(alloc, input, opts);
            defer alloc.free(alloc_res);
            if (!std.mem.eql(u8, res_into, alloc_res)) {
                std.debug.print("FAIL iter={d}: sanitize vs sanitizeInto mismatch\n", .{iter});
                return error.InvariantViolation;
            }
            if (res_into.len > 0) {
                if (rasp.sanitizeInto(idem_buf[0 .. res_into.len - 1], input, opts)) |_| {
                    std.debug.print("FAIL iter={d}: short buffer did not return BufferTooSmall\n", .{iter});
                    return error.InvariantViolation;
                } else |berr| {
                    if (berr != error.BufferTooSmall) {
                        std.debug.print("FAIL iter={d}: expected BufferTooSmall, got {s}\n", .{ iter, @errorName(berr) });
                        return error.InvariantViolation;
                    }
                }
            }
        }
    }

    var stdout_buf: [512]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(init.io, &stdout_buf);
    try stdout_w.interface.print(
        "rasp-fuzz PASS: iterations={d} seed=0x{x} ok={d} expected_errors={d}\n",
        .{ iterations, seed, ok_count, err_count },
    );
    try stdout_w.interface.flush();
}
