# Rasp Qualification & Research Evidence

This document records the primary platform references, competitive analysis, Zig ecosystem audit, fixture provenance, regression inventory, and qualification results for Rasp `v0.1.0` on Zig `0.17.1`.

## 1. Primary Platform References

- **Microsoft Win32**: *Naming Files, Paths, and Namespaces* (`https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file`) — defines `< > : " / \ | ? *`, ASCII `0x00..0x1F`, trailing spaces/periods, and reserved device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`..`COM9`, `LPT1`..`LPT9`, and ISO-8859-1 superscripts `COM¹`..`COM³`, `LPT¹`..`LPT³`) bare or before `.`. Windows 8+ console device driver names (`CONIN$`, `CONOUT$`) are also handled as DOS devices. NTFS/exFAT/FAT32 enforce 255 UTF-16 code units per component.
- **POSIX**: *IEEE Std 1003.1 (Pathname Resolution)* — defines `/` as path separator, NUL (`0x00`) as forbidden, and `.` / `..` as special directory entries. Common Linux filesystems (ext4, XFS, Btrfs, tmpfs) enforce `NAME_MAX = 255` bytes.
- **macOS (APFS / HFS+ / Finder)**: Apple APFS enforces valid UTF-8 and 255 UTF-8 bytes per component without silent NFD normalization (unlike HFS+, which uses 255 UTF-16 code units and decomposes to modified NFD). At the BSD VFS layer `/` and NUL are forbidden; Finder/Cocoa/HFS+ APIs additionally forbid `:` (translating between `/` and `:`). Rasp's `.macos` policy forbids `/`, NUL, and `:` for Finder/Cocoa safety.

## 2. Competitive Ecosystem Analysis (Source-Verified)

| Library | Language | License | Key Differences from Rasp |
|---|---|---|---|
| `thombashi/pathvalidate` (3.3.1) | Python | MIT | Excludes `.` and `..` from default reserved checks; strips invalid chars by default; no extension-preserving truncation. |
| `parshap/node-sanitize-filename` | JavaScript | WTFPL / ISC | Portable-only; no validation/diagnostics API; can return `""`; destroys reserved names instead of escaping. |
| `kardeiz/sanitize-filename` (0.6.0) | Rust | MIT | `windows: bool` only (no `.macos`); depends on `regex`; no UTF-16 accounting; no extension preservation; can return `""`. |
| `spf13/pathologize` | Go | Apache-2.0 | Portable-only; replaces invalid UTF-8 with `U+FFFD`; strips invalid chars; includes obsolete DOS (`CLOCK$`, `CONFIG$`) and NTFS metadata (`$Mft`) names; no diagnostics API. |
| `lordwelch/pathvalidate` | Go | MIT | Unmaintained since Dec 2020 (0 stars). |

No source code or external test collections were copied from these libraries.

## 3. Zig Ecosystem Demand Audit

Inspected actual repository sources on GitHub:

- **`valthon/zigbase` (`src/files/naming.zig`)**: Whitelists only ASCII `[A-Za-z0-9._-]`, destroying all Unicode filenames; does not check Windows reserved device names, trailing periods, or length budgets.
- **`nullclaw/nullclaw` (`src/channels/telegram.zig`, `src/skillforge.zig`, `src/session.zig`, `src/channels/matrix.zig`, `src/channels/qq.zig`, `src/onboard.zig`)**: Duplicates multiple inconsistent ad-hoc sanitizers; `telegram.zig::sanitizeFilenameComponent` slices raw bytes before UTF-8 boundary checks, misses superscript device names and `CONIN$`/`CONOUT$`, and does not preserve extensions.
- **`shishtpal/zdown` (`src/file_ops.zig`)**: `isPathComponentSafe` rejects any substring `".."` (false positive on `v1..v2.tar.gz`), checks only leading `/` or `\` (allowing embedded `a/b`), and omits Windows rules, control chars, reserved names, length limits, and sanitization.
- **`theMackabu/ant` (commit `b2627520`)**: Verified via `README.md`, `meson.build`, and `src/jit/opt/tier.c` to be a C-based JavaScript runtime built with Meson (not a Zig project); code search found no filename sanitizer.

**Search limitation**: GitHub repository and code searches (`filename sanitize OR validate language:zig`, `sanitize_filename OR filename_sanitize language:zig`) returned no dedicated Zig filename validation/sanitization packages. Because GitHub search is non-exhaustive (and excludes private repos, Codeberg/GitLab, or differently named packages), this indicates no widely indexed GitHub competitor rather than exhaustive proof of non-existence.

## 4. Fixture Provenance & Regression Inventory

All test fixtures in `test/corpus.zig`, `test/invariants.zig`, and `test/native_fs.zig` are authored directly from the primary platform specifications in Section 1 and real-world multilingual filename patterns (ASCII, accented Latin, Japanese, Tamil, Chinese, Arabic, Cyrillic, combining marks, supplementary emoji, malformed UTF-8).

### Permanent Regressions Verified
1. **Multibyte stem probe under extension preservation** (`test/corpus.zig`): `"日本語テスト.pdf"` with `max_len = 12` previously skipped extension preservation when the stem probe used a 1-unit limit smaller than a 3-byte CJK character; fixed via `stemCanEmit` against the actual stem budget.
2. **Exact-sized caller buffers under large custom budgets** (`test/invariants.zig`): `sanitizeInto(&buf, "..", .{ .platform = .posix, .max_len = 2000, .fallback = "x" })` with `var buf: [1]u8` previously failed with `BufferTooSmall` due to writing intermediate text into `out`; eliminated via O(1)-memory streaming Plan -> Emit architecture.
3. **Hidden 1024-byte extension ceiling** (`test/invariants.zig`): 2,000-byte stem + 1,100-byte extension with `max_len = 1200` (and 1,200-byte multibyte Unicode extensions across `.utf8_bytes`, `.utf16_code_units`, `.code_points`) previously dropped extension preservation due to a fixed `[1024]u8` scratch buffer; eliminated completely.

## 5. Qualification Matrix (Zig 0.17.1)

- **Unit, corpus, invariant, OOM, and native FS tests** (`zig build test`): 15/15 test blocks PASS in `Debug`, `ReleaseSafe`, and `ReleaseFast`, including `std.testing.checkAllAllocationFailures` OOM injection across all allocation paths.
- **Expanded randomized qualification** (`zig build fuzz -Doptimize=ReleaseSafe -- --iterations 1000000 --seed 0x5241535020260002`):
  - `iterations=1000000`, `ok=982773`, `empty_errors=14353` (justified: `fallback == null`), `budget_errors=2874` (justified: tight budget `<= 64`).
  - Category distribution: `random=142858`, `reserved=142857`, `unicode=142857`, `malformed=142857`, `long_ascii=142857`, `large_ext=142857`, `shrink=142857`.
  - Budgets exercised: `null, 1, 3, 8, 32, 255, 256, 341, 342, 1023, 1024, 1025, 2000, 4096`, with long replacements, long prefixes, long fallbacks, all 3 length units, and exact / 1-byte-short / oversized / empty output buffers.
- **Native filesystem probes** (`test/native_fs.zig`): Verified unaltered sanitized filenames in isolated per-case temporary subdirectories on Linux x86_64 (`6.12.105+`). macOS and Windows native branches are compiled and included for cross-platform CI execution.
- **Cross-compilation (compilation verified; native execution on host Linux + wasm32)**:
  - Hosted consumer (`test/cross_consumer.zig`, instantiating all 6 public APIs): compiled for `x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos` (`ReleaseSafe`).
  - Freestanding WebAssembly consumer (`test/wasm_consumer.zig`, `FixedBufferAllocator`, all 6 public APIs): compiled and linked to `rasp-wasm-consumer.wasm` (`wasm32-freestanding`, `ReleaseSmall`, 9.8 KiB).

## 6. ReleaseFast Benchmark Results (Linux x86_64, 2 vCPU, 3-trial median)

| Workload | Iters | Median ns/op | Throughput (ops/s) | Heap Allocs |
|---|---:|---:|---:|---:|
| `baseline/naive-ascii-short` (ASCII-only byte loop) | 1,000,000 | 29.6 | 33,754,965 | 0 |
| `validate/invalid-short-ascii` | 1,000,000 | 22.6 | 44,267,581 | 0 |
| `validate/valid-short-ascii` | 1,000,000 | 81.3 | 12,305,301 | 0 |
| `validate/valid-unicode` | 1,000,000 | 129.7 | 7,710,744 | 0 |
| `sanitizeInto/already-valid` | 1,000,000 | 197.1 | 5,073,544 | 0 |
| `sanitizeInto/reserved-name` | 1,000,000 | 418.5 | 2,389,337 | 0 |
| `sanitizeInto/short-ascii-dirty` | 1,000,000 | 481.1 | 2,078,399 | 0 |
| `sanitize/alloc-short-ascii-dirty` | 500,000 | 433.7 | 2,305,574 | 1 |
| `sanitizeInto/long-ascii-truncate-ext` | 200,000 | 4,134.4 | 241,876 | 0 |
| `sanitizeInto/long-unicode-truncate-ext` | 200,000 | 4,927.9 | 202,926 | 0 |
| `sanitizeInto/batch-10-mixed` | 100,000 | 7,009.0 | 142,674 (~1.43M names/s) | 0 |
