const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("rasp", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_step = b.step("test", "Run all unit, corpus, invariant, and native filesystem tests");

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);

    const test_files = [_][]const u8{
        "test/corpus.zig",
        "test/invariants.zig",
        "test/native_fs.zig",
    };

    for (test_files) |tf| {
        const t = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(tf),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "rasp", .module = mod },
                },
            }),
        });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }

    const fuzz_exe = b.addExecutable(.{
        .name = "rasp-fuzz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/fuzz_runner.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "rasp", .module = mod },
            },
        }),
    });
    const run_fuzz = b.addRunArtifact(fuzz_exe);
    run_fuzz.addPassthruArgs();
    const fuzz_step = b.step("fuzz", "Run reproducible seeded randomized qualification campaign");
    fuzz_step.dependOn(&run_fuzz.step);

    const bench_exe = b.addExecutable(.{
        .name = "rasp-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "rasp", .module = mod },
            },
        }),
    });
    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.addPassthruArgs();
    const bench_step = b.step("bench", "Run native Zig performance benchmarks");
    bench_step.dependOn(&run_bench.step);

    const examples_step = b.step("examples", "Build and run documentation examples");
    const example_files = [_]struct { name: []const u8, path: []const u8 }{
        .{ .name = "example-basic", .path = "examples/basic.zig" },
        .{ .name = "example-buffer", .path = "examples/buffer.zig" },
    };
    for (example_files) |ex| {
        const ex_exe = b.addExecutable(.{
            .name = ex.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(ex.path),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "rasp", .module = mod },
                },
            }),
        });
        examples_step.dependOn(&b.addRunArtifact(ex_exe).step);
    }

    // Meaningful cross-compilation consumer instantiating all public APIs for hosted targets.
    const cross_exe = b.addExecutable(.{
        .name = "rasp-cross-consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/cross_consumer.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "rasp", .module = mod },
            },
        }),
    });
    const cross_step = b.step("cross-consumer", "Compile hosted consumer exercising all public APIs");
    cross_step.dependOn(&b.addInstallArtifact(cross_exe, .{}).step);

    // Freestanding WebAssembly consumer using FixedBufferAllocator.
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    });
    const wasm_rasp = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
    });
    const wasm_exe = b.addExecutable(.{
        .name = "rasp-wasm-consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/wasm_consumer.zig"),
            .target = wasm_target,
            .optimize = .ReleaseSmall,
            .imports = &.{
                .{ .name = "rasp", .module = wasm_rasp },
            },
        }),
    });
    wasm_exe.entry = .disabled;
    wasm_exe.rdynamic = true;
    const wasm_step = b.step("wasm-consumer", "Compile wasm32-freestanding consumer exercising all public APIs");
    wasm_step.dependOn(&b.addInstallArtifact(wasm_exe, .{}).step);
}
