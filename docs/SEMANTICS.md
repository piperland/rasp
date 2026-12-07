# Rasp Semantic Specification

This document specifies every validation and sanitization rule enforced by Rasp `v0.1.0`, distinguishing operating-system requirements, filesystem constraints, conservative portability decisions, and configurable application policies.

## 1. Classification of Rules

| Rule | `.posix` | `.macos` | `.windows` | `.portable` | Rule basis |
|---|---|---|---|---|---|
| Empty filename (`""`) | Rejected | Rejected | Rejected | Rejected | OS requirement (all platforms) |
| Special directory names (`.` / `..`) | Rejected | Rejected | Rejected | Rejected | OS requirement (POSIX IEEE 1003.1 §4.13, Win32 MS-FSCC 2.1.5.1) |
| Valid UTF-8 encoding | Required | Required | Required | Required | OS/FS requirement on APFS & Win32 UTF-16; library-level contract on `.posix` |
| Forward slash (`/`) | Path separator | Path separator | Path separator | Path separator | OS requirement (all platforms) |
| Backslash (`\`) | Allowed | Allowed | Path separator | Path separator | OS requirement on Windows; portability on `.portable` |
| NUL (`0x00`) | Forbidden | Forbidden | Forbidden | Forbidden | OS requirement (all platforms) |
| Colon (`:`) | Allowed | Forbidden | Forbidden | Forbidden | OS/API requirement on Windows (drive/ADS) and macOS (Finder/HFS+ separator) |
| `< > " \| ? *` | Allowed | Allowed | Forbidden | Forbidden | OS requirement (Win32) |
| ASCII C0 controls (`0x01..0x1F`) | Allowed | Allowed | Forbidden | Forbidden | OS requirement (Win32) |
| ASCII DEL (`0x7F`) and C1 controls (`U+0080..U+009F`) | Allowed | Allowed | Allowed | Forbidden | Conservative portability decision |
| Trailing ASCII space (`' '`) or period (`'.'`) | Allowed | Allowed | Disallowed | Disallowed | OS/shell requirement (Win32) |
| Leading period (dotfiles, e.g. `.env`) | Allowed | Allowed | Allowed | Allowed | Allowed on all modern OSes |
| Reserved device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1..9`, `LPT1..9`, `COM¹..³`, `LPT¹..³`, `CONIN$`, `CONOUT$`) | Allowed | Allowed | Disallowed | Disallowed | OS requirement (Win32 device namespace) |
| Default component length limit | 255 UTF-8 bytes | 255 UTF-8 bytes | 255 UTF-16 code units | 255 UTF-8 bytes | Filesystem constraint (ext4/XFS/Btrfs/APFS vs NTFS/exFAT/HFS+) |

## 2. Length Accounting

For any valid UTF-8 string, every scalar value satisfies `utf16_code_units <= utf8_bytes`:
- `U+0000..U+007F`: 1 UTF-8 byte, 1 UTF-16 unit
- `U+0080..U+07FF`: 2 UTF-8 bytes, 1 UTF-16 unit
- `U+0800..U+FFFF`: 3 UTF-8 bytes, 1 UTF-16 unit
- `U+10000..U+10FFFF`: 4 UTF-8 bytes, 2 UTF-16 units (surrogate pair)

Therefore, enforcing `255` UTF-8 bytes on `.portable` simultaneously guarantees `<= 255` UTF-16 code units.

## 3. Validation Precedence

`validate(input, options)` checks in deterministic order:
1. Configuration (`max_len == 0` -> `error.InvalidMaxLength`).
2. Empty string -> `.empty`.
3. Single-pass left-to-right scan: first `.invalid_utf8`, `.path_separator`, or `.forbidden_char` with exact byte `offset` and `len`.
4. Special directory (`.` or `..`) -> `.special_directory`.
5. Reserved device name (`.windows` / `.portable`) -> `.reserved_name`.
6. Trailing space or period (`.windows` / `.portable`) -> `.invalid_trailing_char`.
7. Length limit (`actual_len > max_len`) -> `.too_long`.

## 4. Sanitization Pipeline & Guarantees

1. **Preservation fast path**: If `validate(input, ...)` returns `null`, `input` is copied unchanged.
2. **Effective end trim**: On `.windows`/`.portable`, trailing spaces/periods (and vanishing invalid chars when `replacement` is empty or space/dot-only) are trimmed before extension detection.
3. **Extension detection**: When `preserve_extension == true`, the final `.` with a non-empty stem is preserved if the sanitized extension length is `< max_len` and the stem can emit at least one character within `max_len - ext_len`.
4. **Character & UTF-8 replacement**: Invalid UTF-8 bytes, path separators, and forbidden characters are replaced by `replacement` (optionally collapsed via `collapse_replacements`).
5. **Bounded fixpoint post-pass**: Strips any newly exposed trailing spaces/periods, substitutes `fallback` (or returns `error.EmptyResult` if `fallback == null`) for empty / `.` / `..`, prepends `reserved_prefix` to reserved device names, and re-truncates on UTF-8 code-point boundaries if needed.
6. **Mandatory revalidation**: Every successful output passes `validate(out, ...) == null`. Impossible budgets return `error.BudgetTooSmall`.

## 5. Qualification Invariants

- **Valid output**: `validate(sanitize(x)) == null` for all successful calls.
- **Preservation**: `isValid(x) => sanitize(x) == x`.
- **Idempotence**: `sanitize(sanitize(x)) == sanitize(x)`.
- **Determinism**: Identical inputs and options always produce identical outputs.
- **API consistency**: `sanitize` and `sanitizeInto` produce byte-for-byte identical results and matching errors.
- **Unicode integrity**: Output is always valid UTF-8; truncation is code-point-safe (not grapheme-cluster-safe).
