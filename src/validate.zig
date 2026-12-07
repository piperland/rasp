const std = @import("std");
const policy = @import("policy.zig");

pub const Platform = policy.Platform;
pub const LengthUnit = policy.LengthUnit;

/// Configuration errors returned when caller-supplied options are invalid.
pub const ConfigError = error{
    /// `max_len` was set to 0.
    InvalidMaxLength,
    /// `replacement` contains invalid UTF-8 or a character forbidden by the selected platform.
    InvalidReplacement,
    /// `reserved_prefix` is empty, invalid UTF-8, forbidden by the platform, or only spaces/dots.
    InvalidReservedPrefix,
    /// `fallback` is empty, invalid UTF-8, contains forbidden characters, is a special directory
    /// component, is a reserved device name, or has invalid trailing characters.
    InvalidFallback,
};

/// Category of filename validation failure.
pub const IssueKind = enum {
    /// Filename is empty (`""`).
    empty,
    /// Filename contains malformed UTF-8 bytes.
    invalid_utf8,
    /// Filename contains a path separator (`/` on all platforms; `\` on Windows/portable).
    path_separator,
    /// Filename contains a forbidden character (NUL, control char, Windows/macOS/portable reserved char).
    forbidden_char,
    /// Filename is a special directory entry (`.` or `..`).
    special_directory,
    /// Filename matches a platform reserved device name (e.g. `CON`, `NUL.txt`, `COM¹`).
    reserved_name,
    /// Filename ends with a disallowed trailing character (space or period on Windows/portable).
    invalid_trailing_char,
    /// Filename exceeds the configured maximum length in the active `LengthUnit`.
    too_long,
};

/// Structured diagnostic describing why a filename failed validation.
/// All byte offsets and lengths reference the original input slice.
pub const Diagnostic = struct {
    kind: IssueKind,
    /// Byte offset in the original input where the issue begins.
    offset: usize = 0,
    /// Byte length of the offending slice in the original input.
    len: usize = 0,
    /// Measured length in the active `LengthUnit` (populated for `.too_long`).
    actual_len: usize = 0,
    /// Configured maximum length in the active `LengthUnit` (populated for `.too_long`).
    max_len: usize = 0,

    /// Human-readable static description of the validation failure category.
    pub fn message(self: Diagnostic) []const u8 {
        return switch (self.kind) {
            .empty => "filename is empty",
            .invalid_utf8 => "filename contains invalid UTF-8",
            .path_separator => "filename contains a path separator",
            .forbidden_char => "filename contains a forbidden character",
            .special_directory => "filename is a special directory component",
            .reserved_name => "filename is a reserved device name",
            .invalid_trailing_char => "filename ends with a disallowed space or period",
            .too_long => "filename exceeds maximum length",
        };
    }
};

/// Options controlling filename validation.
pub const ValidateOptions = struct {
    /// Target platform policy. Defaults to `.portable`.
    platform: Platform = .portable,
    /// Maximum allowed length in `length_unit` (or platform default if `null`).
    /// `null` uses the platform default (255). Must be >= 1 when specified.
    max_len: ?usize = null,
    /// Length accounting unit. `null` uses the platform default
    /// (`.utf16_code_units` for `.windows`; `.utf8_bytes` for `.posix`, `.macos`, `.portable`).
    length_unit: ?LengthUnit = null,
};

/// Validates a single filename component against `options`.
///
/// Returns:
/// - `null` if `input` is valid under the selected policy and length budget.
/// - A `Diagnostic` describing the first detected violation if `input` is invalid.
/// - `error.InvalidMaxLength` if `options.max_len` is `0`.
///
/// Performs zero heap allocations and never touches the filesystem.
pub fn validate(input: []const u8, options: ValidateOptions) ConfigError!?Diagnostic {
    const max_len = options.max_len orelse options.platform.defaultMaxLen();
    if (max_len == 0) return error.InvalidMaxLength;
    const unit = options.length_unit orelse options.platform.defaultLengthUnit();

    if (input.len == 0) {
        return .{ .kind = .empty, .offset = 0, .len = 0 };
    }

    var i: usize = 0;
    var measured_len: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b < 0x80) {
            if (policy.isPathSeparator(b, options.platform)) {
                return .{ .kind = .path_separator, .offset = i, .len = 1 };
            }
            if (policy.isForbiddenCodepoint(b, options.platform)) {
                return .{ .kind = .forbidden_char, .offset = i, .len = 1 };
            }
            measured_len += 1;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch {
            return .{ .kind = .invalid_utf8, .offset = i, .len = 1 };
        };
        if (i + seq_len > input.len) {
            return .{ .kind = .invalid_utf8, .offset = i, .len = input.len - i };
        }
        const cp = std.unicode.utf8Decode(input[i .. i + seq_len]) catch {
            return .{ .kind = .invalid_utf8, .offset = i, .len = 1 };
        };

        if (policy.isPathSeparator(cp, options.platform)) {
            return .{ .kind = .path_separator, .offset = i, .len = seq_len };
        }
        if (policy.isForbiddenCodepoint(cp, options.platform)) {
            return .{ .kind = .forbidden_char, .offset = i, .len = seq_len };
        }

        measured_len += policy.codepointUnitLen(cp, seq_len, unit);
        i += seq_len;
    }

    if (std.mem.eql(u8, input, ".") or std.mem.eql(u8, input, "..")) {
        return .{ .kind = .special_directory, .offset = 0, .len = input.len };
    }

    if (policy.reservedStemLen(input, options.platform)) |stem_len| {
        return .{ .kind = .reserved_name, .offset = 0, .len = stem_len };
    }

    if (policy.trailingInvalidOffset(input, options.platform)) |trail_start| {
        return .{
            .kind = .invalid_trailing_char,
            .offset = trail_start,
            .len = input.len - trail_start,
        };
    }

    if (measured_len > max_len) {
        return .{
            .kind = .too_long,
            .offset = 0,
            .len = input.len,
            .actual_len = measured_len,
            .max_len = max_len,
        };
    }

    return null;
}

/// Returns `true` if `input` is a valid filename under `options`, or `false` otherwise
/// (including if `options` is invalid).
pub fn isValid(input: []const u8, options: ValidateOptions) bool {
    const diag = validate(input, options) catch return false;
    return diag == null;
}
