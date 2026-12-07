# Rasp

Cross-platform filename validation and sanitization for Zig.

Rasp validates and sanitizes individual filename components according to explicitly selected platform policies (`portable`, `windows`, `posix`, `macos`), preserving legitimate Unicode filenames wherever permitted. Zero runtime dependencies.

## Installation

Add Rasp to `build.zig.zon` (qualified on Zig `0.17.1`):

```sh
zig fetch --save https://github.com/piperland/rasp/archive/refs/tags/v0.1.0.tar.gz
```

Then wire the `rasp` module in `build.zig`:

```zig
const rasp_dep = b.dependency("rasp", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("rasp", rasp_dep.module("rasp"));
```

## Quick example

```zig
const std = @import("std");
const rasp = @import("rasp");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    const clean = try rasp.sanitize(
        allocator,
        "Report?.pdf",
        .{ .platform = .portable },
    );
    defer allocator.free(clean);
    // clean == "Report_.pdf"

    // Zero-allocation caller-buffer API:
    var buf: [255]u8 = undefined;
    const fast = try rasp.sanitizeInto(&buf, "COM¹.txt", .{ .platform = .portable });
    // fast == "_COM¹.txt"
}
```

## Platform policies

Policies are selected explicitly regardless of the host OS where your program executes. A Linux server can sanitize filenames intended for Windows clients via `.platform = .windows` or `.platform = .portable`. Use `rasp.Platform.native()` to select the compile-time target OS.

| Policy | Path separators | Forbidden characters | Trailing space / `.` | Reserved device names | Default length budget |
|---|---|---|---|---|---|
| `.portable` | `/` `\` | `< > : " \| ? *`, `0x00..0x1F`, `0x7F`, C1 `U+0080..U+009F` | Disallowed | Windows set | 255 UTF-8 bytes (implies <= 255 UTF-16 units) |
| `.windows` | `/` `\` | `< > : " \| ? *`, `0x00..0x1F` | Disallowed | `CON`, `PRN`, `AUX`, `NUL`, `COM1..9`, `LPT1..9`, `COM¹..³`, `LPT¹..³`, `CONIN$`, `CONOUT$` | 255 UTF-16 code units |
| `.posix` | `/` | `0x00` (NUL) | Allowed | None | 255 UTF-8 bytes |
| `.macos` | `/` | `0x00` (NUL), `:` (Finder/HFS+ API separator) | Allowed | None | 255 UTF-8 bytes |

All policies reject empty strings (`""`), special directory components (`.` and `..`), and malformed UTF-8. See [docs/SEMANTICS.md](docs/SEMANTICS.md) for the exact classification of OS requirements, filesystem constraints, and conservative portability decisions, and [docs/QUALIFICATION.md](docs/QUALIFICATION.md) for research and test evidence.

## Validation and sanitization examples

| Input | `.portable` output | `.posix` output |
|---|---|---|
| `Report?.pdf` | `Report_.pdf` | `Report?.pdf` |
| `CON.txt` | `_CON.txt` | `CON.txt` |
| `COM¹.txt` | `_COM¹.txt` | `COM¹.txt` |
| `Invoice: December.pdf` | `Invoice_ December.pdf` | `Invoice: December.pdf` |
| `report.txt...` | `report.txt` | `report.txt...` |
| `日本語.pdf` | `日本語.pdf` | `日本語.pdf` |
| `../../etc/passwd` | `.._.._etc_passwd` | `.._.._etc_passwd` |

Valid filenames are preserved byte-for-byte under default options. Path-like inputs have separators replaced rather than silently taking a basename.

## Public API

- `rasp.isValid(input, options) bool` — fast zero-allocation validity check.
- `rasp.validate(input, options) ConfigError!?Diagnostic` — returns `null` if valid or a `Diagnostic` with `kind`, `offset`, `len`, `actual_len`, `max_len`, and `message()` pointing into the original `input`.
- `rasp.sanitize(allocator, input, options) SanitizeError![]u8` — returns a caller-owned heap slice (at most one allocation for the exact final output length).
- `rasp.sanitizeInto(out, input, options) SanitizeIntoError![]u8` — zero-allocation sanitization into a caller-provided buffer using O(1) stack space; produces byte-for-byte identical results to `sanitize`, succeeds whenever `out.len >= final_len` across all supported budgets, and returns `error.BufferTooSmall` only when `out.len < final_len`. `out` must not overlap `input` or any slice in `options`.
- `rasp.isReservedName(input, platform) bool` — checks whether `input` matches a reserved device name under `platform`.
- `rasp.measureLength(input, unit) error{InvalidUtf8}!usize` — measures length in `.utf8_bytes`, `.utf16_code_units`, or `.code_points`.

### Key options

- `ValidateOptions`: `.platform`, `.max_len`, `.length_unit`.
- `SanitizeOptions`: `.platform`, `.replacement` (default `"_"`), `.collapse_replacements` (default `false`), `.reserved_prefix` (default `"_"`), `.fallback` (default `"unnamed"`, or `null` to return `error.EmptyResult`), `.max_len`, `.length_unit`, `.preserve_extension` (default `true`).

Invalid configurations fail fast with `ConfigError` (`InvalidMaxLength`, `InvalidReplacement`, `InvalidReservedPrefix`, `InvalidFallback`). Custom `max_len` or `length_unit` overrides can relax default filesystem component limits and are the caller's responsibility. If an expanded sanitized filename would exceed `std.math.maxInt(usize)` bytes (for example, on 32-bit targets with large replacements and custom budgets), both `sanitize` and `sanitizeInto` return `error.OutputTooLarge` without allocating.

## Unicode and length semantics

- **Encoding contract**: Rasp requires valid UTF-8 across all policies (a library-level contract even on `.posix`). Malformed UTF-8 bytes are reported as `.invalid_utf8` by `validate` and replaced during `sanitize`.
- **No silent normalization**: Legitimate Unicode text (CJK, Tamil, Arabic, Cyrillic, accented Latin, combining marks, emoji) is preserved without ASCII transliteration or automatic NFC/NFD normalization.
- **Code-point-safe truncation**: Truncation never splits a UTF-8 sequence or UTF-16 surrogate pair. Truncation is code-point-safe, not grapheme-cluster-safe.
- **Extension preservation**: When `preserve_extension` is `true`, the final extension (after the last `.` with a non-empty stem) is preserved during truncation whenever it leaves at least one unit for the stem, with no hidden extension-size ceiling. Dotfiles (`.env`, `.gitignore`) are treated as stem-only.
- **Post-transform revalidation**: Every successful sanitized output is revalidated under the active policy and length budget; sanitization is idempotent and deterministic.

## Limitations and safety boundaries

Rasp performs purely lexical validation and sanitization on single filename components. It does **not** guarantee that:

- A filename is writable on a particular mounted filesystem (e.g., eCryptfs 143-byte limits, FAT32, SMB shares, or full-path `MAX_PATH` limits), especially if the caller overrides `max_len` or `length_unit`.
- A filename is unique — two distinct inputs (such as `Report?.pdf` and `Report*.pdf`) can sanitize to the same output; callers must handle collision prevention independently.
- A file operation remains inside an authorized directory or is free from symlink traversal — Rasp is not a complete path-traversal defense.
- Two names will not collide under case folding or Unicode normalization (NFC vs NFD).

## License

MIT. See [LICENSE](LICENSE).
