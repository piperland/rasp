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
    /// (for example, `max_len` is smaller than any multi-unit fallback/prefix character,
    /// or truncating the fallback/prefix under `max_len` produces an invalid name).
    BudgetTooSmall,
    /// The sanitized output byte length exceeds `std.math.maxInt(usize)` and cannot be represented.
    OutputTooLarge,
    /// Allocator failed to allocate memory.
    OutOfMemory,
};

/// Errors returned by `sanitizeInto` (caller-buffer API).
pub const SanitizeIntoError = ConfigError || error{
    /// Sanitization produced an empty filename and `options.fallback` is `null`.
    EmptyResult,
    /// The configured `max_len` budget cannot fit any valid sanitized filename.
    BudgetTooSmall,
    /// The sanitized output byte length exceeds `std.math.maxInt(usize)` and cannot be represented.
    OutputTooLarge,
    /// Caller-provided output buffer is smaller than the final sanitized filename.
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
    /// Note: setting `max_len` above platform defaults can relax filesystem component limits.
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
    reserved_prefix_units: usize,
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
    const prefix_units = validatePiece(options.reserved_prefix, options.platform, unit) catch {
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
        .reserved_prefix_units = prefix_units,
        .fallback = options.fallback,
        .preserve_extension = options.preserve_extension,
    };
}

fn validatePiece(s: []const u8, platform: Platform, unit: LengthUnit) error{Invalid}!usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b < 0x80) {
            if (policy.isInvalidCodepoint(b, platform)) return error.Invalid;
            units += 1;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch return error.Invalid;
        if (seq_len > s.len - i) return error.Invalid;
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

fn trailingSpaceDotCount(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len) {
        const b = s[s.len - 1 - n];
        if (b == ' ' or b == '.') {
            n += 1;
        } else {
            break;
        }
    }
    return n;
}

const PlanError = error{
    EmptyResult,
    BudgetTooSmall,
    OutputTooLarge,
};

const SegmentPlan = struct {
    src: []const u8 = "",
    emit_bytes: usize = 0,
    emit_units: usize = 0,
};

const PlanKind = enum {
    passthrough,
    fallback,
    prefix_only,
    composed,
};

const SanitizePlan = struct {
    kind: PlanKind,
    final_bytes: usize,
    prefix_repeats: usize = 0,
    slice: []const u8 = "",
    stem: SegmentPlan = .{},
    ext: SegmentPlan = .{},
};

/// Sanitizes `input` according to `options`, returning a newly allocated slice owned by the caller.
///
/// Already-valid inputs are returned byte-for-byte unchanged.
/// Every successful result is guaranteed to pass `validate` with the same platform, `max_len`,
/// and `length_unit`. Allocates at most once for the exact final output length.
pub fn sanitize(
    allocator: std.mem.Allocator,
    input: []const u8,
    options: SanitizeOptions,
) SanitizeError![]u8 {
    const cfg = try validateOptions(options);
    const plan = try planSanitize(input, cfg);

    const out = try allocator.alloc(u8, plan.final_bytes);
    errdefer allocator.free(out);

    emitPlan(out, plan, cfg);

    // Final safety gate: never return an invalid filename as success.
    const final_diag = validate_mod.validate(out, .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    }) catch unreachable;
    if (final_diag != null) return error.BudgetTooSmall;

    return out;
}

/// Sanitizes `input` according to `options` into the caller-provided buffer `out`,
/// returning the populated subslice of `out`.
///
/// Performs zero heap allocations and uses O(1) stack space regardless of `max_len`
/// or extension size. Produces bit-for-bit identical output to `sanitize` for all
/// inputs and options, succeeding whenever `out.len >= final_len` and returning
/// `error.BufferTooSmall` only when `out.len < final_len`.
///
/// Aliasing contract: `out` must not overlap `input` or any slice in `options`
/// (`replacement`, `reserved_prefix`, `fallback`).
pub fn sanitizeInto(
    out: []u8,
    input: []const u8,
    options: SanitizeOptions,
) SanitizeIntoError![]u8 {
    const cfg = try validateOptions(options);
    const plan = try planSanitize(input, cfg);

    if (plan.final_bytes > out.len) return error.BufferTooSmall;
    const dst = out[0..plan.final_bytes];
    emitPlan(dst, plan, cfg);

    // Final safety gate: never return an invalid filename as success.
    const final_diag = validate_mod.validate(dst, .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    }) catch unreachable;
    if (final_diag != null) return error.BudgetTooSmall;

    return dst;
}

/// Pure O(1)-memory planning pass. Determines the exact final byte length and
/// emission plan without writing to any output buffer or allocating heap memory.
fn planSanitize(input: []const u8, cfg: ResolvedConfig) PlanError!SanitizePlan {
    const val_opts: validate_mod.ValidateOptions = .{
        .platform = cfg.platform,
        .max_len = cfg.max_len,
        .length_unit = cfg.unit,
    };

    // Fast path: already valid -> preserve byte-for-byte.
    const fast_diag = validate_mod.validate(input, val_opts) catch unreachable;
    if (fast_diag == null) {
        return .{
            .kind = .passthrough,
            .final_bytes = input.len,
            .slice = input,
        };
    }

    // Step 1: Trim trailing bytes that vanish on Windows/portable.
    const effective_end = computeEffectiveEnd(input, cfg);
    const trimmed_input = input[0..effective_end];

    // Step 2: Locate and measure the final extension (with no fixed byte-size ceiling).
    var ext: SegmentPlan = .{};
    var stem_src: []const u8 = trimmed_input;

    if (cfg.preserve_extension and trimmed_input.len > 0) {
        if (findCandidateDot(trimmed_input)) |dot_idx| {
            const raw_ext = trimmed_input[dot_idx..];
            const ext_m = try measureSegment(raw_ext, cfg, cfg.max_len);
            if (!ext_m.truncated and ext_m.bytes > 1 and ext_m.units < cfg.max_len) {
                const trim_sd = if (cfg.platform.forbidsTrailingSpaceOrDot()) ext_m.trailing_sd_bytes else 0;
                const ext_bytes = ext_m.bytes - trim_sd;
                const ext_units = ext_m.units - trim_sd;
                if (ext_bytes > 1 and ext_units > 1 and ext_units < cfg.max_len and
                    ext_m.first_len > 0 and ext_m.first_bytes[0] == '.')
                {
                    if (stemCanEmit(trimmed_input[0..dot_idx], cfg, cfg.max_len - ext_units)) {
                        ext = .{
                            .src = raw_ext,
                            .emit_bytes = ext_bytes,
                            .emit_units = ext_units,
                        };
                        stem_src = trimmed_input[0..dot_idx];
                    }
                }
            }
        }
    }

    // Step 3: Measure stem into remaining budget.
    const stem_budget = cfg.max_len - ext.emit_units;
    const stem_m = try measureSegment(stem_src, cfg, stem_budget);
    const stem_trim = if (ext.emit_bytes == 0 and cfg.platform.forbidsTrailingSpaceOrDot())
        stem_m.trailing_sd_bytes
    else
        0;
    var stem: SegmentPlan = .{
        .src = stem_src,
        .emit_bytes = stem_m.bytes - stem_trim,
        .emit_units = stem_m.units - stem_trim,
    };

    // Step 4: Bounded fixpoint planning pass for empty, special-dir, and reserved names.
    var prefix_repeats: usize = 0;
    var iter: usize = 0;
    while (iter < 8) : (iter += 1) {
        if (isPlanEmptyOrSpecialDir(prefix_repeats, stem, ext, cfg)) {
            const fb = cfg.fallback orelse return error.EmptyResult;
            var cut = prefixByteLenForUnits(fb, cfg.max_len, cfg.unit);
            if (cfg.platform.forbidsTrailingSpaceOrDot()) {
                while (cut > 0 and (fb[cut - 1] == ' ' or fb[cut - 1] == '.')) {
                    cut -= 1;
                }
            }
            if (cut == 0) return error.BudgetTooSmall;
            const fb_slice = fb[0..cut];
            const fb_diag = validate_mod.validate(fb_slice, val_opts) catch unreachable;
            if (fb_diag != null) return error.BudgetTooSmall;
            return .{
                .kind = .fallback,
                .final_bytes = cut,
                .slice = fb_slice,
            };
        }

        if (isPlanReserved(prefix_repeats, stem, ext, cfg)) {
            prefix_repeats += 1;
            const total_prefix_units = std.math.mul(usize, prefix_repeats, cfg.reserved_prefix_units) catch {
                return error.BudgetTooSmall;
            };

            if (total_prefix_units >= cfg.max_len) {
                if (prefix_repeats == 1) {
                    var cut = prefixByteLenForUnits(cfg.reserved_prefix, cfg.max_len, cfg.unit);
                    if (cfg.platform.forbidsTrailingSpaceOrDot()) {
                        while (cut > 0 and (cfg.reserved_prefix[cut - 1] == ' ' or cfg.reserved_prefix[cut - 1] == '.')) {
                            cut -= 1;
                        }
                    }
                    if (cut == 0) return error.BudgetTooSmall;
                    const p_slice = cfg.reserved_prefix[0..cut];
                    const p_diag = validate_mod.validate(p_slice, val_opts) catch unreachable;
                    if (p_diag != null) return error.BudgetTooSmall;
                    return .{
                        .kind = .prefix_only,
                        .final_bytes = cut,
                        .slice = p_slice,
                    };
                }
                return error.BudgetTooSmall;
            }

            const remaining = cfg.max_len - total_prefix_units;
            if (ext.emit_bytes > 0 and ext.emit_units < remaining) {
                const new_stem_m = try measureSegment(stem.src, cfg, remaining - ext.emit_units);
                stem = .{
                    .src = stem.src,
                    .emit_bytes = new_stem_m.bytes,
                    .emit_units = new_stem_m.units,
                };
            } else {
                ext = .{};
                const full_m = try measureSegment(trimmed_input, cfg, remaining);
                const full_trim = if (cfg.platform.forbidsTrailingSpaceOrDot()) full_m.trailing_sd_bytes else 0;
                stem = .{
                    .src = trimmed_input,
                    .emit_bytes = full_m.bytes - full_trim,
                    .emit_units = full_m.units - full_trim,
                };
            }
            continue;
        }

        // Check if trailing space/dot exists on composed output when stem+ext are both empty
        // (prefix itself might end in space/dot on Windows/portable if body shrank to 0).
        if (prefix_repeats > 0 and stem.emit_bytes == 0 and ext.emit_bytes == 0 and
            cfg.platform.forbidsTrailingSpaceOrDot() and
            trailingSpaceDotCount(cfg.reserved_prefix) > 0)
        {
            var cut = cfg.reserved_prefix.len;
            while (cut > 0 and (cfg.reserved_prefix[cut - 1] == ' ' or cfg.reserved_prefix[cut - 1] == '.')) {
                cut -= 1;
            }
            if (cut == 0) return error.BudgetTooSmall;
            const p_slice = cfg.reserved_prefix[0..cut];
            const p_diag = validate_mod.validate(p_slice, val_opts) catch unreachable;
            if (p_diag != null) return error.BudgetTooSmall;
            return .{
                .kind = .prefix_only,
                .final_bytes = cut,
                .slice = p_slice,
            };
        }

        const prefix_bytes = std.math.mul(usize, prefix_repeats, cfg.reserved_prefix.len) catch {
            return error.OutputTooLarge;
        };
        const body_bytes = std.math.add(usize, stem.emit_bytes, ext.emit_bytes) catch {
            return error.OutputTooLarge;
        };
        const final_bytes = std.math.add(usize, prefix_bytes, body_bytes) catch {
            return error.OutputTooLarge;
        };
        return .{
            .kind = .composed,
            .final_bytes = final_bytes,
            .prefix_repeats = prefix_repeats,
            .stem = stem,
            .ext = ext,
        };
    }

    return error.BudgetTooSmall;
}

/// Emits the exact bytes specified by `plan` into `dst` (which must have `dst.len == plan.final_bytes`).
fn emitPlan(dst: []u8, plan: SanitizePlan, cfg: ResolvedConfig) void {
    std.debug.assert(dst.len == plan.final_bytes);
    switch (plan.kind) {
        .passthrough, .fallback, .prefix_only => {
            @memcpy(dst, plan.slice);
        },
        .composed => {
            var pos: usize = 0;
            for (0..plan.prefix_repeats) |_| {
                @memcpy(dst[pos .. pos + cfg.reserved_prefix.len], cfg.reserved_prefix);
                pos += cfg.reserved_prefix.len;
            }
            if (plan.stem.emit_bytes > 0) {
                emitSegmentExact(dst[pos .. pos + plan.stem.emit_bytes], plan.stem.src, cfg);
                pos += plan.stem.emit_bytes;
            }
            if (plan.ext.emit_bytes > 0) {
                emitSegmentExact(dst[pos .. pos + plan.ext.emit_bytes], plan.ext.src, cfg);
                pos += plan.ext.emit_bytes;
            }
            std.debug.assert(pos == dst.len);
        },
    }
}

/// Emits exactly `dst.len` sanitized bytes from `src` into `dst`.
fn emitSegmentExact(dst: []u8, src: []const u8, cfg: ResolvedConfig) void {
    var i: usize = 0;
    var w: usize = 0;
    var prev_invalid = false;

    while (i < src.len and w < dst.len) {
        const dec = decodeNext(src, i);
        i = dec.next_i;

        if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
            if (cfg.collapse_replacements and prev_invalid) continue;
            prev_invalid = true;
            if (cfg.replacement.len == 0) continue;
            const take = @min(cfg.replacement.len, dst.len - w);
            @memcpy(dst[w .. w + take], cfg.replacement[0..take]);
            w += take;
        } else {
            prev_invalid = false;
            const take = @min(dec.slice.len, dst.len - w);
            @memcpy(dst[w .. w + take], dec.slice[0..take]);
            w += take;
        }
    }
    std.debug.assert(w == dst.len);
}

const SegmentMetrics = struct {
    bytes: usize = 0,
    units: usize = 0,
    truncated: bool = false,
    trailing_sd_bytes: usize = 0,
    first_bytes: [4]u8 = undefined,
    first_len: u8 = 0,
};

/// Measures a sanitized segment in O(1) memory without allocating or writing to an output buffer.
fn measureSegment(src: []const u8, cfg: ResolvedConfig, max_units: usize) error{OutputTooLarge}!SegmentMetrics {
    var i: usize = 0;
    var m: SegmentMetrics = .{};
    var prev_invalid = false;

    while (i < src.len) {
        const dec = decodeNext(src, i);
        i = dec.next_i;

        if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
            if (cfg.collapse_replacements and prev_invalid) continue;
            prev_invalid = true;
            if (cfg.replacement.len == 0) continue;
            if (cfg.replacement_units > max_units - m.units) {
                m.truncated = true;
                return m;
            }
            const next_bytes = std.math.add(usize, m.bytes, cfg.replacement.len) catch {
                return error.OutputTooLarge;
            };
            recordFirstBytes(&m, cfg.replacement);
            if (cfg.replacement_only_space_or_dot) {
                m.trailing_sd_bytes = std.math.add(usize, m.trailing_sd_bytes, cfg.replacement.len) catch {
                    return error.OutputTooLarge;
                };
            } else {
                m.trailing_sd_bytes = trailingSpaceDotCount(cfg.replacement);
            }
            m.bytes = next_bytes;
            m.units += cfg.replacement_units;
        } else {
            prev_invalid = false;
            const u = policy.codepointUnitLen(dec.cp, dec.slice.len, cfg.unit);
            if (u > max_units - m.units) {
                m.truncated = true;
                return m;
            }
            const next_bytes = std.math.add(usize, m.bytes, dec.slice.len) catch {
                return error.OutputTooLarge;
            };
            recordFirstBytes(&m, dec.slice);
            if (dec.cp == ' ' or dec.cp == '.') {
                m.trailing_sd_bytes = std.math.add(usize, m.trailing_sd_bytes, 1) catch {
                    return error.OutputTooLarge;
                };
            } else {
                m.trailing_sd_bytes = 0;
            }
            m.bytes = next_bytes;
            m.units += u;
        }
    }

    return m;
}

fn recordFirstBytes(m: *SegmentMetrics, piece: []const u8) void {
    if (m.first_len >= m.first_bytes.len) return;
    const avail = m.first_bytes.len - m.first_len;
    const take = @min(avail, piece.len);
    @memcpy(m.first_bytes[m.first_len .. m.first_len + take], piece[0..take]);
    m.first_len += @intCast(take);
}

/// Checks in O(1) memory whether the planned composed output is empty, ".", or "..".
fn isPlanEmptyOrSpecialDir(
    prefix_repeats: usize,
    stem: SegmentPlan,
    ext: SegmentPlan,
    cfg: ResolvedConfig,
) bool {
    const prefix_bytes = std.math.mul(usize, prefix_repeats, cfg.reserved_prefix.len) catch return false;
    const body_bytes = std.math.add(usize, stem.emit_bytes, ext.emit_bytes) catch return false;
    const total = std.math.add(usize, prefix_bytes, body_bytes) catch return false;

    if (total == 0) return true;
    if (total > 2) return false;

    var buf: [2]u8 = undefined;
    var pos: usize = 0;
    for (0..prefix_repeats) |_| {
        @memcpy(buf[pos .. pos + cfg.reserved_prefix.len], cfg.reserved_prefix);
        pos += cfg.reserved_prefix.len;
    }
    if (stem.emit_bytes > 0) {
        emitSegmentExact(buf[pos .. pos + stem.emit_bytes], stem.src, cfg);
        pos += stem.emit_bytes;
    }
    if (ext.emit_bytes > 0) {
        emitSegmentExact(buf[pos .. pos + ext.emit_bytes], ext.src, cfg);
        pos += ext.emit_bytes;
    }
    return std.mem.eql(u8, buf[0..total], ".") or std.mem.eql(u8, buf[0..total], "..");
}

const ReservedScanner = struct {
    stem_buf: [7]u8 = undefined,
    stem_len: usize = 0,
    pending_spaces: usize = 0,
    done: bool = false,
    too_long: bool = false,

    fn feedSlice(self: *ReservedScanner, s: []const u8) void {
        for (s) |b| {
            if (self.done or self.too_long) return;
            if (b == '.') {
                self.done = true;
                return;
            }
            if (b == ' ') {
                if (self.pending_spaces <= self.stem_buf.len) {
                    self.pending_spaces += 1;
                }
                continue;
            }
            if (self.pending_spaces > 0) {
                if (self.pending_spaces >= self.stem_buf.len - self.stem_len) {
                    self.too_long = true;
                    return;
                }
                @memset(self.stem_buf[self.stem_len .. self.stem_len + self.pending_spaces], ' ');
                self.stem_len += self.pending_spaces;
                self.pending_spaces = 0;
            }
            if (self.stem_len >= self.stem_buf.len) {
                self.too_long = true;
                return;
            }
            self.stem_buf[self.stem_len] = b;
            self.stem_len += 1;
        }
    }

    fn feedSegment(self: *ReservedScanner, seg: SegmentPlan, cfg: ResolvedConfig) void {
        if (self.done or self.too_long or seg.emit_bytes == 0) return;
        var i: usize = 0;
        var emitted: usize = 0;
        var prev_invalid = false;
        while (i < seg.src.len and emitted < seg.emit_bytes and !self.done and !self.too_long) {
            const dec = decodeNext(seg.src, i);
            i = dec.next_i;
            if (!dec.valid or policy.isInvalidCodepoint(dec.cp, cfg.platform)) {
                if (cfg.collapse_replacements and prev_invalid) continue;
                prev_invalid = true;
                if (cfg.replacement.len == 0) continue;
                const take = @min(cfg.replacement.len, seg.emit_bytes - emitted);
                self.feedSlice(cfg.replacement[0..take]);
                emitted += take;
            } else {
                prev_invalid = false;
                const take = @min(dec.slice.len, seg.emit_bytes - emitted);
                self.feedSlice(dec.slice[0..take]);
                emitted += take;
            }
        }
    }
};

/// Checks in O(1) memory whether the planned composed output matches a Windows reserved device name.
fn isPlanReserved(
    prefix_repeats: usize,
    stem: SegmentPlan,
    ext: SegmentPlan,
    cfg: ResolvedConfig,
) bool {
    if (!cfg.platform.hasReservedDeviceNames()) return false;
    var scanner: ReservedScanner = .{};
    for (0..prefix_repeats) |_| {
        scanner.feedSlice(cfg.reserved_prefix);
        if (scanner.done or scanner.too_long) break;
    }
    scanner.feedSegment(stem, cfg);
    scanner.feedSegment(ext, cfg);
    if (scanner.too_long) return false;
    return policy.isWindowsReservedStem(scanner.stem_buf[0..scanner.stem_len]);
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
            if (b < 0x80) {
                if (policy.isInvalidCodepoint(b, cfg.platform)) {
                    end -= 1;
                    continue;
                }
            } else {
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
    if (seq_len > src.len - i) {
        return .{ .valid = false, .cp = 0, .slice = src[i .. i + 1], .next_i = i + 1 };
    }
    const cp = std.unicode.utf8Decode(src[i .. i + seq_len]) catch {
        return .{ .valid = false, .cp = 0, .slice = src[i .. i + 1], .next_i = i + 1 };
    };
    return .{ .valid = true, .cp = cp, .slice = src[i .. i + seq_len], .next_i = i + seq_len };
}

/// Returns the largest byte prefix of valid UTF-8 string `s` whose length in `unit` <= `max_units`.
fn prefixByteLenForUnits(s: []const u8, max_units: usize, unit: LengthUnit) usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b < 0x80) {
            if (units >= max_units) break;
            units += 1;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch break;
        if (seq_len > s.len - i) break;
        const cp = std.unicode.utf8Decode(s[i .. i + seq_len]) catch break;
        const u = policy.codepointUnitLen(cp, seq_len, unit);
        if (u > max_units - units) break;
        units += u;
        i += seq_len;
    }
    return i;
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
