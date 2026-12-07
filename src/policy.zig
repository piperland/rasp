const std = @import("std");
const builtin = @import("builtin");

/// Explicit target platform policy for filename validation and sanitization.
/// Policies are independent of the host operating system where Rasp executes.
pub const Platform = enum {
    /// Conservative cross-platform policy valid on Windows, Linux/POSIX, and macOS.
    /// Enforces the union of platform rules plus conservative portability restrictions
    /// (C1 controls U+0080..U+009F and ASCII DEL 0x7F disallowed; 255 UTF-8 byte limit).
    portable,
    /// Microsoft Win32 / NTFS filename rules.
    /// Default component length budget is 255 UTF-16 code units.
    windows,
    /// Linux / POSIX filename rules with Rasp's library-level UTF-8 contract.
    /// Default component length budget is 255 UTF-8 bytes.
    posix,
    /// Apple macOS filename rules (APFS / Finder-safe, UTF-8).
    /// Disallows `/`, NUL, and `:` (Finder/HFS+ separator).
    /// Default component length budget is 255 UTF-8 bytes.
    macos,

    /// Returns the platform policy matching the compile-time target OS.
    pub fn native() Platform {
        return switch (builtin.os.tag) {
            .windows => .windows,
            .macos => .macos,
            else => .posix,
        };
    }

    /// Default component length budget for this platform.
    pub fn defaultMaxLen(self: Platform) usize {
        _ = self;
        return 255;
    }

    /// Default length unit for this platform.
    pub fn defaultLengthUnit(self: Platform) LengthUnit {
        return switch (self) {
            .windows => .utf16_code_units,
            .portable, .posix, .macos => .utf8_bytes,
        };
    }

    /// Returns true if this platform restricts trailing spaces and periods.
    pub fn forbidsTrailingSpaceOrDot(self: Platform) bool {
        return switch (self) {
            .windows, .portable => true,
            .posix, .macos => false,
        };
    }

    /// Returns true if this platform enforces Windows reserved device names.
    pub fn hasReservedDeviceNames(self: Platform) bool {
        return switch (self) {
            .windows, .portable => true,
            .posix, .macos => false,
        };
    }
};

/// Unit used to measure filename component length against `max_len`.
pub const LengthUnit = enum {
    /// UTF-8 encoded byte length (Linux ext4/XFS/Btrfs, macOS APFS, portable).
    /// Note: for any valid UTF-8 string, UTF-16 code units <= UTF-8 bytes always holds.
    utf8_bytes,
    /// UTF-16 code units (Windows NTFS/exFAT/FAT32, macOS HFS+).
    /// BMP scalar values (U+0000..U+FFFF) count as 1 unit; supplementary scalar values
    /// (U+10000..U+10FFFF) count as 2 units (surrogate pair).
    utf16_code_units,
    /// Unicode scalar values (code points).
    code_points,
};

/// Returns true if `cp` is a path separator under `platform`.
pub fn isPathSeparator(cp: u21, platform: Platform) bool {
    return switch (platform) {
        .posix, .macos => cp == '/',
        .windows, .portable => cp == '/' or cp == '\\',
    };
}

/// Returns true if `cp` is a forbidden non-separator character under `platform`.
pub fn isForbiddenCodepoint(cp: u21, platform: Platform) bool {
    return switch (platform) {
        .posix => cp == 0x00,
        .macos => cp == 0x00 or cp == ':',
        .windows => switch (cp) {
            0x00...0x1F, '<', '>', ':', '"', '|', '?', '*' => true,
            else => false,
        },
        .portable => switch (cp) {
            0x00...0x1F, 0x7F, 0x80...0x9F, '<', '>', ':', '"', '|', '?', '*' => true,
            else => false,
        },
    };
}

/// Returns true if `cp` is either a path separator or a forbidden character under `platform`.
pub fn isInvalidCodepoint(cp: u21, platform: Platform) bool {
    return isPathSeparator(cp, platform) or isForbiddenCodepoint(cp, platform);
}

/// Returns the length contribution of a single Unicode scalar value in `unit`.
pub fn codepointUnitLen(cp: u21, utf8_byte_len: usize, unit: LengthUnit) usize {
    return switch (unit) {
        .utf8_bytes => utf8_byte_len,
        .utf16_code_units => if (cp > 0xFFFF) 2 else 1,
        .code_points => 1,
    };
}

/// Measures the length of a valid UTF-8 string in the specified `LengthUnit`.
/// Returns `error.InvalidUtf8` if `input` contains malformed UTF-8.
pub fn measureLength(input: []const u8, unit: LengthUnit) error{InvalidUtf8}!usize {
    var i: usize = 0;
    var total: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b < 0x80) {
            total += 1;
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch return error.InvalidUtf8;
        if (i + seq_len > input.len) return error.InvalidUtf8;
        const cp = std.unicode.utf8Decode(input[i .. i + seq_len]) catch return error.InvalidUtf8;
        total += codepointUnitLen(cp, seq_len, unit);
        i += seq_len;
    }
    return total;
}

/// Returns the byte length of the offending reserved stem if `input` is a reserved device name
/// under `platform`, or `null` otherwise.
///
/// Under `.windows` and `.portable`, recognizes (case-insensitively, bare or before the first `.`,
/// ignoring trailing ASCII spaces before `.`):
/// - `CON`, `PRN`, `AUX`, `NUL`
/// - `COM1`..`COM9`, `LPT1`..`LPT9`
/// - `COM¹`, `COM²`, `COM³`, `LPT¹`, `LPT²`, `LPT³` (ISO-8859-1 superscripts U+00B9, U+00B2, U+00B3)
/// - `CONIN$`, `CONOUT$` (Windows 8+ console device driver names)
pub fn reservedStemLen(input: []const u8, platform: Platform) ?usize {
    if (!platform.hasReservedDeviceNames()) return null;
    if (input.len == 0) return null;

    const raw_stem = if (std.mem.indexOfScalar(u8, input, '.')) |dot|
        input[0..dot]
    else
        input;

    var trimmed = raw_stem;
    while (trimmed.len > 0 and trimmed[trimmed.len - 1] == ' ') {
        trimmed = trimmed[0 .. trimmed.len - 1];
    }

    if (isWindowsReservedStem(trimmed)) {
        return raw_stem.len;
    }
    return null;
}

/// Returns true if `input` matches a reserved device name under `platform`.
pub fn isReservedName(input: []const u8, platform: Platform) bool {
    return reservedStemLen(input, platform) != null;
}

pub fn isWindowsReservedStem(stem: []const u8) bool {
    switch (stem.len) {
        3 => {
            return std.ascii.eqlIgnoreCase(stem, "CON") or
                std.ascii.eqlIgnoreCase(stem, "PRN") or
                std.ascii.eqlIgnoreCase(stem, "AUX") or
                std.ascii.eqlIgnoreCase(stem, "NUL");
        },
        4 => {
            if (stem[3] >= '1' and stem[3] <= '9') {
                return std.ascii.eqlIgnoreCase(stem[0..3], "COM") or
                    std.ascii.eqlIgnoreCase(stem[0..3], "LPT");
            }
            return false;
        },
        5 => {
            // UTF-8 encoding of ISO-8859-1 superscripts:
            // U+00B9 (¹) = 0xC2 0xB9
            // U+00B2 (²) = 0xC2 0xB2
            // U+00B3 (³) = 0xC2 0xB3
            if (stem[3] == 0xC2 and (stem[4] == 0xB9 or stem[4] == 0xB2 or stem[4] == 0xB3)) {
                return std.ascii.eqlIgnoreCase(stem[0..3], "COM") or
                    std.ascii.eqlIgnoreCase(stem[0..3], "LPT");
            }
            return false;
        },
        6 => {
            return std.ascii.eqlIgnoreCase(stem, "CONIN$");
        },
        7 => {
            return std.ascii.eqlIgnoreCase(stem, "CONOUT$");
        },
        else => return false,
    }
}

/// Returns the byte offset of the start of an invalid trailing space/period run if present
/// under `platform`, or `null` otherwise.
pub fn trailingInvalidOffset(input: []const u8, platform: Platform) ?usize {
    if (!platform.forbidsTrailingSpaceOrDot()) return null;
    if (input.len == 0) return null;
    const last = input[input.len - 1];
    if (last != ' ' and last != '.') return null;
    var start = input.len - 1;
    while (start > 0 and (input[start - 1] == ' ' or input[start - 1] == '.')) {
        start -= 1;
    }
    return start;
}
