# Changelog

All notable changes to Rasp are documented in this file.

## [0.1.0] - Unreleased

### Added
- Explicit platform policies: `.portable`, `.windows`, `.posix`, `.macos`, and `Platform.native()`.
- Zero-allocation validation APIs (`isValid`, `validate`) with structured `Diagnostic` offsets and lengths.
- Deterministic allocating (`sanitize`) and zero-allocation caller-buffer (`sanitizeInto`) sanitization APIs with full output parity.
- Windows reserved device name detection (`CON`, `PRN`, `AUX`, `NUL`, `COM1`..`COM9`, `LPT1`..`LPT9`, ISO-8859-1 superscripts `COM¹`..`COM³` and `LPT¹`..`LPT³`, `CONIN$`, `CONOUT$`), including extensions and trailing spaces before extensions.
- Configurable length budgets across `.utf8_bytes`, `.utf16_code_units`, and `.code_points` with UTF-8 code-point-safe, extension-preserving truncation.
- Curated test corpus, invariant/OOM-injection suite, isolated native filesystem probes, reproducible 1M-iteration randomized qualification runner, and ReleaseFast benchmarks.
