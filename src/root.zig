//! Rasp — Cross-platform filename validation and sanitization for Zig.
//!
//! Rasp validates and sanitizes individual filename components according to
//! explicitly selected platform policies (`.portable`, `.windows`, `.posix`, `.macos`),
//! preserving legitimate Unicode filenames wherever permitted.
//!
//! Rasp performs purely lexical checks and transformations. It does not access the
//! filesystem, resolve symlinks, guarantee uniqueness, or replace path-containment
//! checks when joining untrusted paths.

const std = @import("std");
pub const policy = @import("policy.zig");
pub const validate_mod = @import("validate.zig");
pub const sanitize_mod = @import("sanitize.zig");

pub const Platform = policy.Platform;
pub const LengthUnit = policy.LengthUnit;
pub const isReservedName = policy.isReservedName;
pub const measureLength = policy.measureLength;

pub const ConfigError = validate_mod.ConfigError;
pub const IssueKind = validate_mod.IssueKind;
pub const Diagnostic = validate_mod.Diagnostic;
pub const ValidateOptions = validate_mod.ValidateOptions;
pub const validate = validate_mod.validate;
pub const isValid = validate_mod.isValid;

pub const SanitizeError = sanitize_mod.SanitizeError;
pub const SanitizeIntoError = sanitize_mod.SanitizeIntoError;
pub const SanitizeOptions = sanitize_mod.SanitizeOptions;
pub const sanitize = sanitize_mod.sanitize;
pub const sanitizeInto = sanitize_mod.sanitizeInto;

test "smoke: basic validation and sanitization" {
    const alloc = std.testing.allocator;

    try std.testing.expect(isValid("Report.pdf", .{}));
    try std.testing.expect(isValid("日本語.pdf", .{}));
    try std.testing.expect(!isValid("Report?.pdf", .{}));
    try std.testing.expect(!isValid("CON.txt", .{}));
    try std.testing.expect(isValid("CON.txt", .{ .platform = .posix }));
    try std.testing.expect(isValid("CON.txt", .{ .platform = .macos }));
    try std.testing.expect(!isValid("foo:bar.txt", .{ .platform = .macos }));
    try std.testing.expect(isValid("foo:bar.txt", .{ .platform = .posix }));

    const r1 = try sanitize(alloc, "Report?.pdf", .{ .platform = .portable });
    defer alloc.free(r1);
    try std.testing.expectEqualStrings("Report_.pdf", r1);

    const r2 = try sanitize(alloc, "CON.txt", .{ .platform = .portable });
    defer alloc.free(r2);
    try std.testing.expectEqualStrings("_CON.txt", r2);

    const r3 = try sanitize(alloc, "COM¹.txt", .{ .platform = .portable });
    defer alloc.free(r3);
    try std.testing.expectEqualStrings("_COM¹.txt", r3);

    const r4 = try sanitize(alloc, "Invoice: December.pdf", .{ .platform = .portable });
    defer alloc.free(r4);
    try std.testing.expectEqualStrings("Invoice_ December.pdf", r4);

    const r5 = try sanitize(alloc, "report.txt...", .{ .platform = .portable });
    defer alloc.free(r5);
    try std.testing.expectEqualStrings("report.txt", r5);

    const r6 = try sanitize(alloc, "日本語.pdf", .{ .platform = .portable });
    defer alloc.free(r6);
    try std.testing.expectEqualStrings("日本語.pdf", r6);

    var buf: [64]u8 = undefined;
    const r7 = try sanitizeInto(&buf, "Report?.pdf", .{ .platform = .portable });
    try std.testing.expectEqualStrings("Report_.pdf", r7);
}
