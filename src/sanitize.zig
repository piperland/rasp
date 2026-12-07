const std = @import("std");
const policy = @import("policy.zig");
const validate_mod = @import("validate.zig");

pub const Platform = policy.Platform;
pub const LengthUnit = policy.LengthUnit;
pub const ConfigError = validate_mod.ConfigError;

/// Errors returned by `sanitize` (allocating API).
pub const SanitizeError = ConfigError || error{
    /// Sanitization produced an empty filename and `options.fallback` is `null`.
    EmptyResult,
    /// The configured `max_len` budget cannot fit any valid sanitized filename
    /// (for example, `max_len` is smaller than any multi-unit fallback/prefix character).
    BudgetTooSmall,
    /// Allocator failed to allocate memory.
    OutOfMemory,
};

/// Errors returned by `sanitizeInto` (caller-buffer API).
pub const SanitizeIntoError = ConfigError || error{
    /// Sanitization produced an empty filename and `options.fallback` is `null`.
    EmptyResult,
    /// The configured `max_len` budget cannot fit any valid sanitized filename.
    BudgetTooSmall,
    /// Caller-provided output buffer is smaller than the sanitized filename.
    BufferTooSmall,
};

/// Options controlling filename sanitization.
pub const SanitizeOptions = struct {
    /// Target platform policy. Defaults to `.portable`.
    platform: Platform = .portable,

    /// Replacement string for forbidden characters, path separators, and malformed UTF-8.
    /// Defaults to `"_"`. May be `""` to strip invalid characters instead of replacing.
    /// Must be valid UTF-8 and contain no characters forbidden by `platform`.
    replacement: []const u8 = "_",

    /// When `true`, consecutive invalid characters, path separators, or invalid UTF-8 bytes
    /// collapse into a single `replacement` rather than repeating it.
    collapse_replacements: bool = false,

    /// Prefix prepended to reserved device names (e.g. `CON.txt` -> `_CON.txt`).
    /// Must be non-empty, valid UTF-8, free of forbidden/separator characters, and
    /// contain at least one character other than space or period.
    reserved_prefix: []const u8 = "_",

    /// Fallback filename used when sanitization results in an empty string or special
    /// directory entry (`.` / `..`). Set to `null` to return `error.EmptyResult` instead.
    fallback: ?[]const u8 = "unnamed",

    /// Maximum output length in `length_unit` (or platform default if `null`).
    /// `null` uses the platform default (255). Must be >= 1 when specified.
    max_len: ?usize = null,

    /// Unit used to measure `max_len`. `null` uses the platform default
    /// (`.utf16_code_units` for `.windows`; `.utf8_bytes` for `.posix`, `.macos`, `.portable`).
    length_unit: ?LengthUnit = null,

    /// When `true`, truncation preserves the final extension (e.g. `.pdf`) while shortening
    /// the stem, provided the extension leaves at least one unit for the stem.
    preserve_extension: bool = true,
};

const ResolvedConfig = struct {
    platform: Platform,
    max_len: usize,
    unit: LengthUnit,
    replacement: []const u8,
    replacement_units: usize,
    replacement_only_space_or_dot: bool,
    collapse_replacements: bool,
    reserved_prefix: []const u8,
    fallback: ?[]const u8,
    preserve_extension: bool,
};

fn validateOptions(options: SanitizeOptions) ConfigError!ResolvedConfig {
    const max_len = options.max_len orelse options.platform.defaultMaxLen();
    if (max_len == 0) return error.InvalidMaxLength;
    const unit = options.length_unit orelse options.platform.defaultLengthUnit();

    // Validate replacement
    const repl_units = validatePiece(options.replacement, options.platform, unit) catch {
        return error.InvalidReplacement;
    };
    const repl_only_sd = isOnlySpaceOrDot(options.replacement);

    // Validate reserved_prefix
    if (options.reserved_prefix.len == 0 or isOnlySpaceOrDot(options.reserved_prefix)) {
        return error.InvalidReservedPrefix;
    }
    _ = validatePiece(options.reserved_prefix, options.platform, unit) catch {
        return error.InvalidReservedPrefix;
    };

    // Validate fallback (independent of max_len; if fallback is triggered and exceeds max_len,
    // it will be cleanly truncated to max_len or fail with BudgetTooSmall).
    if (options.fallback) |fb| {
        const fb_diag = validate_mod.validate(fb, .{
            .platform = options.platform,
            .max_len = std.math.maxInt(usize),
            .length_unit = unit,
        }) catch return error.InvalidFallback;
        if (fb_diag != null) return error.InvalidFallback;
    }

    return .{
        .platform = options.platform,
        .max_len = max_len,
        .unit = unit,
        .replacement = options.replacement,
        .replacement_units = repl_units,
        .replacement_only_space_or_dot = repl_only_sd,
        .collapse_replacements = options.collapse_replacements,
        .reserved_prefix = options.reserved_prefix,
        .fallback = options.fallback,
        .preserve_extension = options.preserve_extension,
    };
}

fn validatePiece(s: []const u8, platform: Platform, unit: LengthUnit) error{Invalid}!usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < s.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(s[i]) catch return error.Invalid;
        if (i + seq_len > s.len) return error.Invalid;
        const cp = std.unicode.utf8Decode(s[i .. i + seq_len]) catch return error.Invalid;
        if (policy.isInvalidCodepoint(cp, platform)) return error.Invalid;
        units += policy.codepointUnitLen(cp, seq_len, unit);
        i += seq_len;
    }
    return units;
}

fn isOnlySpaceOrDot(s: []const u8) bool {
    for (s) |b| {
        if (b != ' ' and b != '.') return false;
    }
    return true;
}

/// Sanitizes `input` according to `options`, returning a newly allocated slice owned by the caller.
///
/// Already-valid inputs are returned byte-for-byte unchanged.
/// Every successful result is guaranteed to pass `validate` with the same platform, `max_len`,
/// and `length_unit`.
pub fn sanitize(
    allocator: std.mem.Allocator,
    input: []const u8,
    options: SanitizeOptions,
) SanitizeError![]u8 {
    const cfg = try validateOptions(options);

    // Fast path: already valid -> preserve byte-for-byte.
    const fast_diag = validate_mod.validate(input, .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    }) catch unreachable;
    if (fast_diag == null) {
        return try allocator.dupe(u8, input);
    }

    // Worst-case UTF-8 byte length of a valid output for `cfg.max_len`.
    const bytes_per_unit: usize = switch (cfg.unit) {
        .utf8_bytes => 1,
        .utf16_code_units => 3, // 3-byte BMP char = 1 UTF-16 unit; 4-byte = 2 units (2 B/unit)
        .code_points => 4,
    };

    const stack_limit: usize = 1024;
    if (cfg.max_len <= stack_limit / bytes_per_unit) {
        var stack_buf: [stack_limit]u8 = undefined;
        const res = sanitizeCore(&stack_buf, input, cfg) catch |err| switch (err) {
            error.BufferTooSmall => return error.BudgetTooSmall,
            error.EmptyResult => return error.EmptyResult,
            error.BudgetTooSmall => return error.BudgetTooSmall,
        };
        return try allocator.dupe(u8, res);
    }

    // Large custom max_len path: dynamically sized buffer bounded by actual needed bytes.
    const max_possible_bytes = std.math.mul(usize, cfg.max_len, bytes_per_unit) catch std.math.maxInt(usize);
    const est_repl_factor: usize = @max(@as(usize, 1), cfg.replacement.len);
    const est_input_bytes = std.math.mul(usize, input.len, est_repl_factor) catch max_possible_bytes;
    const prefix_extra = cfg.reserved_prefix.len;
    const fb_len = if (cfg.fallback) |fb| fb.len else 0;
    const cap = @max(@min(est_input_bytes, max_possible_bytes), fb_len) +| prefix_extra +| 16;
    const alloc_cap = @min(cap, max_possible_bytes +| prefix_extra +| 16);

    const work = try allocator.alloc(u8, alloc_cap);
    defer allocator.free(work);

    const res = sanitizeCore(work, input, cfg) catch |err| switch (err) {
        error.BufferTooSmall => return error.BudgetTooSmall,
        error.EmptyResult => return error.EmptyResult,
        error.BudgetTooSmall => return error.BudgetTooSmall,
    };
    return try allocator.dupe(u8, res);
}

/// Sanitizes `input` according to `options` into the caller-provided buffer `out`,
/// returning the populated subslice of `out`.
///
/// Performs zero heap allocations. Produces bit-for-bit identical output to `sanitize`
/// for all inputs and options, returning `error.BufferTooSmall` if `out.len` is smaller
/// than the final sanitized filename.
pub fn sanitizeInto(
    out: []u8,
    input: []const u8,
    options: SanitizeOptions,
) SanitizeIntoError![]u8 {
    const cfg = try validateOptions(options);

    // Fast path: already valid -> preserve byte-for-byte.
    const fast_diag = validate_mod.validate(input, .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    }) catch unreachable;
    if (fast_diag == null) {
        if (input.len > out.len) return error.BufferTooSmall;
        @memcpy(out[0..input.len], input);
        return out[0..input.len];
    }

    const bytes_per_unit: usize = switch (cfg.unit) {
        .utf8_bytes => 1,
        .utf16_code_units => 3,
        .code_points => 4,
    };

    // For normal length budgets (including all default 255 limits), run in a stack scratch
    // buffer so intermediate operations (like prepending reserved_prefix before re-truncation)
    // never fail spuriously when `out.len` equals the exact final output length.
    const stack_limit: usize = 1024;
    if (cfg.max_len <= stack_limit / bytes_per_unit) {
        var stack_buf: [stack_limit]u8 = undefined;
        const res = sanitizeCore(&stack_buf, input, cfg) catch |err| switch (err) {
            error.BufferTooSmall => return error.BudgetTooSmall,
            error.EmptyResult => return error.EmptyResult,
            error.BudgetTooSmall => return error.BudgetTooSmall,
        };
        if (res.len > out.len) return error.BufferTooSmall;
        @memcpy(out[0..res.len], res);
        return out[0..res.len];
    }

    // Large custom max_len (> ~341 UTF-16 units / > 1024 bytes): operate directly in `out`.
    return sanitizeCore(out, input, cfg);
}

const CoreError = error{
    EmptyResult,
    BudgetTooSmall,
    BufferTooSmall,
};

/// Core deterministic sanitization algorithm writing into `work` (a caller- or stack-owned buffer).
fn sanitizeCore(work: []u8, input: []const u8, cfg: ResolvedConfig) CoreError![]u8 {
    // Step 1: Determine effective end of input by trimming trailing bytes that would be stripped
    // on Windows/portable (spaces, dots, and invalid bytes if replacement vanishes/is space-or-dot).
    const effective_end = computeEffectiveEnd(input, cfg);
    const trimmed_input = input[0..effective_end];

    // Step 2: If preserve_extension is enabled, try to locate and sanitize the final extension
    // without buffering the entire input.
    var ext_stack: [1024]u8 = undefined;
    var ext_slice: []const u8 = "";
    var ext_units: usize = 0;
    var stem_input: []const u8 = trimmed_input;

    if (cfg.preserve_extension and trimmed_input.len > 0) {
        if (findCandidateDot(trimmed_input)) |dot_idx| {
            const raw_ext = trimmed_input[dot_idx..];
            const ext_res = sanitizeSegmentLimited(&ext_stack, raw_ext, cfg, cfg.max_len);
            if (!ext_res.truncated and ext_res.bytes_written > 1 and ext_res.units < cfg.max_len) {
                var ext_len = ext_res.bytes_written;
                if (cfg.platform.forbidsTrailingSpaceOrDot()) {
                    while (ext_len > 0 and (ext_stack[ext_len - 1] == ' ' or ext_stack[ext_len - 1] == '.')) {
                        ext_len -= 1;
                    }
                }
                if (ext_len > 1 and ext_stack[0] == '.') {
                    const actual_ext_units = policy.measureLength(ext_stack[0..ext_len], cfg.unit) catch unreachable;
                    if (actual_ext_units > 1 and actual_ext_units < cfg.max_len) {
                        // Verify the stem can emit at least one code point within stem_budget
                        // without scanning the full stem twice.
                        if (stemCanEmit(trimmed_input[0..dot_idx], cfg, cfg.max_len - actual_ext_units)) {
                            ext_slice = ext_stack[0..ext_len];
                            ext_units = actual_ext_units;
                            stem_input = trimmed_input[0..dot_idx];
                        }
                    }
                }
            }
        }
    }

    // Step 3: Sanitize stem up to `max_len - ext_units`, then append `ext_slice`.
    const stem_budget = cfg.max_len - ext_units;
    const stem_res = try sanitizeSegmentInto(work, stem_input, cfg, stem_budget);
    var cur_len = stem_res.bytes_written;

    if (ext_slice.len > 0) {
        if (cur_len + ext_slice.len > work.len) return error.BufferTooSmall;
        @memcpy(work[cur_len .. cur_len + ext_slice.len], ext_slice);
        cur_len += ext_slice.len;
    }

    // Step 4: Bounded fixpoint post-pass to guarantee all platform invariants after truncation.
    var iter: usize = 0;
    while (iter < 8) : (iter += 1) {
        // 4a. Strip trailing spaces/dots on Windows/portable.
        if (cfg.platform.forbidsTrailingSpaceOrDot()) {
            while (cur_len > 0 and (work[cur_len - 1] == ' ' or work[cur_len - 1] == '.')) {
                cur_len -= 1;
            }
        }

        // 4b. Handle empty or special directory components ("." / "..").
        if (cur_len == 0 or
            std.mem.eql(u8, work[0..cur_len], ".") or
            std.mem.eql(u8, work[0..cur_len], ".."))
        {
            const fb = cfg.fallback orelse return error.EmptyResult;
            cur_len = try writeTruncated(work, fb, cfg.max_len, cfg.unit);
            if (cfg.platform.forbidsTrailingSpaceOrDot()) {
                while (cur_len > 0 and (work[cur_len - 1] == ' ' or work[cur_len - 1] == '.')) {
                    cur_len -= 1;
                }
            }
            if (cur_len == 0) return error.BudgetTooSmall;
            continue;
        }

        // 4c. Defuse reserved device names (Windows / portable).
        if (policy.isReservedName(work[0..cur_len], cfg.platform)) {
            cur_len = try prependPrefixAndFit(work, cur_len, cfg);
            continue;
        }

        // 4d. Check length compliance (could be exceeded if reserved_prefix was prepended).
        const cur_units = policy.measureLength(work[0..cur_len], cfg.unit) catch unreachable;
        if (cur_units > cfg.max_len) {
            cur_len = truncateInPlace(work[0..cur_len], cfg);
            continue;
        }

        // 4e. Final validation check.
        const diag = validate_mod.validate(work[0..cur_len], .{
            .platform = cfg.platform,
            .max_len = cfg.max_len,
            .length_unit = cfg.unit,
        }) catch unreachable;
        if (diag == null) {
            return work[0..cur_len];
        }
    }

    // Final safety gate: never return an invalid filename as success.
    const final_diag = validate_mod.validate(work[0..cur_len], .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    }) catch unreachable;
    if (final_diag != null) return error.BudgetTooSmall;
    return work[0..cur_len];
}

/// Scans backwards from `input.len` to skip trailing characters that vanish under `cfg`.
fn computeEffectiveEnd(input: []const u8, cfg: ResolvedConfig) usize {
    if (!cfg.platform.forbidsTrailingSpaceOrDot()) return input.len;
    var end = input.len;
    while (end > 0) {
        const b = input[end - 1];
        if (b == ' ' or b == '.') {
            end -= 1;
            continue;
        }
        if (cfg.replacement.len == 0 or cfg.replacement_only_space_or_dot) {
            // Check if trailing byte(s) are an invalid ASCII char or invalid UTF-8 byte.
            if (b < 0x80) {
                if (policy.isInvalidCodepoint(b, cfg.platform)) {
                    end -= 1;
                    continue;
                }
            } else {
                // Check if this is the end of a valid UTF-8 sequence.
                var start = end - 1;
                var steps: usize = 0;
                while (start > 0 and (input[start] & 0xC0) == 0x80 and steps < 3) {
                    start -= 1;
                    steps += 1;
                }
                const seq_len = std.unicode.utf8ByteSequenceLength(input[start]) catch {
                    end -= 1;
                    continue;
                };
                if (start + seq_len != end) {
                    // Malformed trailing UTF-8 byte
                    end -= 1;
                    continue;
                }
                const cp = std.unicode.utf8Decode(input[start..end]) catch {
                    end -= 1;
                    continue;
                };
                if (policy.isInvalidCodepoint(cp, cfg.platform)) {
                    end = start;
                    continue;
                }
            }
        }
        break;
    }
    return end;
}

/// Finds the last `.` in `s` that is not at index 0 and not the last byte.
fn findCandidateDot(s: []const u8) ?usize {
    if (s.len < 3) return null;
    var i = s.len - 1;
    while (i > 1) {
        i -= 1;
        if (s[i] == '.') return i;
    }
    return null;
}

const SegmentResult = struct {
    bytes_written: usize,
    units: usize,
    truncated: bool,
};

/// Sanitizes `src` into `dst` stopping if `max_units` would be exceeded (used for extension probing).
fn sanitizeSegmentLimited(
    dst: []u8,
    src: []const u8,
    cfg: ResolvedConfig,
    max_units: usize,
) SegmentResult {
    var i: usize = 0;
    var w: usize = 0;
    var units: usize = 0;
    var prev_invalid = false;

    while (i < src.len) {
        const dec = decodeNext(src, i);
        i = dec.next_i;

        if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
            if (cfg.collapse_replacements and prev_invalid) continue;
            prev_invalid = true;
            if (cfg.replacement.len == 0) continue;
            if (units + cfg.replacement_units > max_units or w + cfg.replacement.len > dst.len) {
                return .{ .bytes_written = w, .units = units, .truncated = true };
            }
            @memcpy(dst[w .. w + cfg.replacement.len], cfg.replacement);
            w += cfg.replacement.len;
            units += cfg.replacement_units;
        } else {
            prev_invalid = false;
            const u = policy.codepointUnitLen(dec.cp, dec.slice.len, cfg.unit);
            if (units + u > max_units or w + dec.slice.len > dst.len) {
                return .{ .bytes_written = w, .units = units, .truncated = true };
            }
            @memcpy(dst[w .. w + dec.slice.len], dec.slice);
            w += dec.slice.len;
            units += u;
        }
    }

    return .{ .bytes_written = w, .units = units, .truncated = false };
}

/// Sanitizes `src` into `dst` up to `max_units`, returning `error.BufferTooSmall` if `dst` runs out of space.
fn sanitizeSegmentInto(
    dst: []u8,
    src: []const u8,
    cfg: ResolvedConfig,
    max_units: usize,
) error{BufferTooSmall}!SegmentResult {
    var i: usize = 0;
    var w: usize = 0;
    var units: usize = 0;
    var prev_invalid = false;

    while (i < src.len) {
        const dec = decodeNext(src, i);
        i = dec.next_i;

        if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
            if (cfg.collapse_replacements and prev_invalid) continue;
            prev_invalid = true;
            if (cfg.replacement.len == 0) continue;
            if (units + cfg.replacement_units > max_units) {
                return .{ .bytes_written = w, .units = units, .truncated = true };
            }
            if (w + cfg.replacement.len > dst.len) return error.BufferTooSmall;
            @memcpy(dst[w .. w + cfg.replacement.len], cfg.replacement);
            w += cfg.replacement.len;
            units += cfg.replacement_units;
        } else {
            prev_invalid = false;
            const u = policy.codepointUnitLen(dec.cp, dec.slice.len, cfg.unit);
            if (units + u > max_units) {
                return .{ .bytes_written = w, .units = units, .truncated = true };
            }
            if (w + dec.slice.len > dst.len) return error.BufferTooSmall;
            @memcpy(dst[w .. w + dec.slice.len], dec.slice);
            w += dec.slice.len;
            units += u;
        }
    }

    return .{ .bytes_written = w, .units = units, .truncated = false };
}

const Decoded = struct {
    valid: bool,
    cp: u21,
    slice: []const u8,
    next_i: usize,
};

fn decodeNext(src: []const u8, i: usize) Decoded {
    const b = src[i];
    if (b < 0x80) {
        return .{ .valid = true, .cp = b, .slice = src[i .. i + 1], .next_i = i + 1 };
    }
    const seq_len = std.unicode.utf8ByteSequenceLength(b) catch {
        return .{ .valid = false, .cp = 0, .slice = src[i .. i + 1], .next_i = i + 1 };
    };
    if (i + seq_len > src.len) {
        return .{ .valid = false, .cp = 0, .slice = src[i .. i + 1], .next_i = i + 1 };
    }
    const cp = std.unicode.utf8Decode(src[i .. i + seq_len]) catch {
        return .{ .valid = false, .cp = 0, .slice = src[i .. i + 1], .next_i = i + 1 };
    };
    return .{ .valid = true, .cp = cp, .slice = src[i .. i + seq_len], .next_i = i + seq_len };
}

/// Copies `src` into `dst`, truncating at a UTF-8 code-point boundary so its length in `unit` <= `max_len`.
fn writeTruncated(dst: []u8, src: []const u8, max_len: usize, unit: LengthUnit) error{BufferTooSmall}!usize {
    const cut = prefixByteLenForUnits(src, max_len, unit);
    if (cut > dst.len) return error.BufferTooSmall;
    @memcpy(dst[0..cut], src[0..cut]);
    return cut;
}

/// Returns the largest byte prefix of valid UTF-8 string `s` whose length in `unit` <= `max_units`.
fn prefixByteLenForUnits(s: []const u8, max_units: usize, unit: LengthUnit) usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < s.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(s[i]) catch break;
        if (i + seq_len > s.len) break;
        const cp = std.unicode.utf8Decode(s[i .. i + seq_len]) catch break;
        const u = policy.codepointUnitLen(cp, seq_len, unit);
        if (units + u > max_units) break;
        units += u;
        i += seq_len;
    }
    return i;
}

/// Prepends `cfg.reserved_prefix` to `work[0..cur_len]`, truncating if needed to stay within `cfg.max_len`.
fn prependPrefixAndFit(work: []u8, cur_len: usize, cfg: ResolvedConfig) CoreError!usize {
    const prefix = cfg.reserved_prefix;
    const prefix_units = policy.measureLength(prefix, cfg.unit) catch unreachable;

    // If prefix alone is >= max_len, truncate prefix to max_len and use it.
    if (prefix_units >= cfg.max_len) {
        const cut = prefixByteLenForUnits(prefix, cfg.max_len, cfg.unit);
        if (cut == 0) return error.BudgetTooSmall;
        if (cut > work.len) return error.BufferTooSmall;
        @memcpy(work[0..cut], prefix[0..cut]);
        return cut;
    }

    // If prepending fits directly in `work` and within `cfg.max_len`, shift and insert.
    const cur_units = policy.measureLength(work[0..cur_len], cfg.unit) catch unreachable;
    if (prefix_units + cur_units <= cfg.max_len) {
        const new_len = prefix.len + cur_len;
        if (new_len > work.len) return error.BufferTooSmall;
        std.mem.copyBackwards(u8, work[prefix.len..new_len], work[0..cur_len]);
        @memcpy(work[0..prefix.len], prefix);
        return new_len;
    }

    // Otherwise we must shorten `work[0..cur_len]` to fit `cfg.max_len - prefix_units`,
    // preserving the extension if enabled and feasible.
    const remaining_budget = cfg.max_len - prefix_units;
    if (cfg.preserve_extension) {
        if (findCandidateDot(work[0..cur_len])) |dot_idx| {
            const ext = work[dot_idx..cur_len];
            const ext_units = policy.measureLength(ext, cfg.unit) catch unreachable;
            if (ext_units < remaining_budget) {
                const stem_cut = prefixByteLenForUnits(work[0..dot_idx], remaining_budget - ext_units, cfg.unit);
                const new_len = prefix.len + stem_cut + ext.len;
                if (new_len > work.len) return error.BufferTooSmall;
                // Move ext to its final position first (it may overlap only if prefix.len + stem_cut > dot_idx,
                // which can happen if prefix.len > dot_idx - stem_cut).
                if (prefix.len + stem_cut >= dot_idx) {
                    std.mem.copyBackwards(u8, work[prefix.len + stem_cut .. new_len], work[dot_idx..cur_len]);
                    std.mem.copyBackwards(u8, work[prefix.len .. prefix.len + stem_cut], work[0..stem_cut]);
                } else {
                    std.mem.copyBackwards(u8, work[prefix.len .. prefix.len + stem_cut], work[0..stem_cut]);
                    std.mem.copyForwards(u8, work[prefix.len + stem_cut .. new_len], work[dot_idx..cur_len]);
                }
                @memcpy(work[0..prefix.len], prefix);
                return new_len;
            }
        }
    }

    const keep_bytes = prefixByteLenForUnits(work[0..cur_len], remaining_budget, cfg.unit);
    const new_len = prefix.len + keep_bytes;
    if (new_len > work.len) return error.BufferTooSmall;
    std.mem.copyBackwards(u8, work[prefix.len..new_len], work[0..keep_bytes]);
    @memcpy(work[0..prefix.len], prefix);
    return new_len;
}

/// Truncates `buf` in-place to fit within `cfg.max_len`, preserving extension if feasible.
fn truncateInPlace(buf: []u8, cfg: ResolvedConfig) usize {
    if (cfg.preserve_extension) {
        if (findCandidateDot(buf)) |dot_idx| {
            const ext = buf[dot_idx..];
            const ext_units = policy.measureLength(ext, cfg.unit) catch unreachable;
            if (ext_units < cfg.max_len) {
                const stem_cut = prefixByteLenForUnits(buf[0..dot_idx], cfg.max_len - ext_units, cfg.unit);
                if (stem_cut > 0) {
                    std.mem.copyForwards(u8, buf[stem_cut .. stem_cut + ext.len], ext);
                    return stem_cut + ext.len;
                }
            }
        }
    }
    return prefixByteLenForUnits(buf, cfg.max_len, cfg.unit);
}

/// Returns true if sanitizing `src` emits at least one character within `max_units`.
fn stemCanEmit(src: []const u8, cfg: ResolvedConfig, max_units: usize) bool {
    var i: usize = 0;
    while (i < src.len) {
        const dec = decodeNext(src, i);
        i = dec.next_i;
        if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
            if (cfg.replacement.len > 0) {
                return cfg.replacement_units <= max_units;
            }
        } else {
            const u = policy.codepointUnitLen(dec.cp, dec.slice.len, cfg.unit);
            return u <= max_units;
        }
    }
    return false;
}
