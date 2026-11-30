//! Build steps for developing napi-zig itself: unit tests, compile-error
//! fixtures, the examples with their Node.js test suites, the WebAssembly
//! example and the benchmarks. None of this exists when napi-zig is used as
//! a dependency.

const std = @import("std");
const addon_api = @import("addon.zig");

const addAddonFrom = addon_api.addAddonFrom;

/// Examples built for the host and tested under Node.js, once with each
/// host binding.
const node_examples = [_][]const u8{ "basic", "class", "async", "buffer" };

pub fn addSteps(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, napi_module: *std.Build.Module) void {
    const unit_step = addUnitTests(b, target, optimize, napi_module);

    const example_step = b.step("example", "Build the examples into zig-out/examples/<name>");
    const dynamic_step = b.step("example-dynamic", "Build the examples with dynamic host binding into zig-out/examples-dynamic/<name>");
    const node_step = b.step("test-node", "Run the examples' Node.js test suites");
    const node_dynamic_step = b.step("test-node-dynamic", "Run the same suites against dynamically bound addons");
    // The same suites under the other runtimes that implement Node-API.
    // Not part of `test`: they need the runtime installed (skipped if not).
    const runtime_steps: RuntimeSteps = .{
        .bun = b.step("test-bun", "Run the examples' suites under Bun, native (both host bindings) and wasm (skips if bun is not installed)"),
        .deno = b.step("test-deno", "Run the examples' suites under Deno, native (both host bindings) and wasm (skips if deno is not installed)"),
    };
    b.getInstallStep().dependOn(example_step);

    for (node_examples) |name| {
        inline for (.{ addon_api.HostBinding.import, addon_api.HostBinding.dynamic }) |binding| {
            const example = addAddonFrom(b, b, .{
                .name = name,
                .root_source_file = b.path(b.fmt("examples/{s}/src/lib.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .napi = undefined,
                .host_binding = binding,
            });
            const dir = b.fmt("{s}/{s}", .{ if (binding == .import) "examples" else "examples-dynamic", name });
            example.installTo(b, if (binding == .import) example_step else dynamic_step, .{ .custom = dir });
            const tests = nodeTests(b, b.fmt("examples/{s}/test", .{name}), example);
            (if (binding == .import) node_step else node_dynamic_step).dependOn(&tests.step);
            // On Windows an import-bound addon names `node.exe` as the
            // library that provides Node-API, which bun.exe and deno.exe
            // are not: only dynamic host binding works there.
            if (binding == .dynamic or target.result.os.tag != .windows) {
                inline for (.{ "bun", "deno" }) |runtime| {
                    @field(runtime_steps, runtime).dependOn(&runtimeTests(b, runtime, b.fmt("examples/{s}/test", .{name}), example).step);
                }
            }
        }
    }

    // The Electron example only makes sense with dynamic binding. It is
    // built twice: normally, and finding Node-API through the module scan
    // (the fallback for embedders, which an ordinary node never needs).
    inline for (.{ addon_api.HostLookup.auto, addon_api.HostLookup.scan }) |lookup| {
        const electron = addAddonFrom(b, b, .{
            .name = "electron",
            .root_source_file = b.path("examples/electron/src/lib.zig"),
            .target = target,
            .optimize = optimize,
            .napi = undefined,
            .host_binding = .dynamic,
            .host_lookup = lookup,
        });
        const dir = if (lookup == .auto) "examples-dynamic/electron" else "examples-dynamic/electron-scan";
        electron.installTo(b, dynamic_step, .{ .custom = dir });
        node_dynamic_step.dependOn(&nodeTests(b, "examples/electron/test", electron).step);
        inline for (.{ "bun", "deno" }) |runtime| {
            @field(runtime_steps, runtime).dependOn(&runtimeTests(b, runtime, "examples/electron/test", electron).step);
        }
        if (lookup == .auto) {
            // Inside a real Electron (main, renderer and utility process).
            // Not part of `test`: it needs the `electron` package and, on
            // Linux, a display.
            const run = b.addSystemCommand(&.{"node"});
            run.addFileArg(b.path("tests/electron.mjs"));
            run.addFileArg(electron.node_file);
            run.has_side_effects = true;
            const electron_step = b.step("test-electron", "Load the Electron example in a real Electron (npm install --no-save electron)");
            electron_step.dependOn(&run.step);
        }
    }

    const wasm_test_step = addWasm(b, runtime_steps);
    addBench(b, target);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(unit_step);
    test_step.dependOn(node_step);
    test_step.dependOn(node_dynamic_step);
    test_step.dependOn(wasm_test_step);
}

/// `node tests/run.mjs <test-dir> <addon> [index.d.ts]`
fn nodeTests(b: *std.Build, test_dir: []const u8, example: *const addon_api.Addon) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{"node"});
    run.addFileArg(b.path("tests/run.mjs"));
    run.addDirectoryArg(b.path(test_dir));
    run.addFileArg(example.node_file);
    if (example.dts_file) |dts| run.addFileArg(dts);
    run.has_side_effects = true;
    return run;
}

const RuntimeSteps = struct { bun: *std.Build.Step, deno: *std.Build.Step };

/// `node tests/runtime.mjs <bun|deno> <test-dir> <addon> [index.d.ts]`
fn runtimeTests(b: *std.Build, runtime: []const u8, test_dir: []const u8, example: *const addon_api.Addon) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{"node"});
    run.addFileArg(b.path("tests/runtime.mjs"));
    run.addArg(runtime);
    run.addDirectoryArg(b.path(test_dir));
    run.addFileArg(example.node_file);
    if (example.dts_file) |dts| run.addFileArg(dts);
    run.has_side_effects = true;
    return run;
}

/// Zig unit tests plus addons that must fail to compile with a given message.
fn addUnitTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, napi_module: *std.Build.Module) *std.Build.Step {
    const unit_step = b.step("test-unit", "Run the Zig unit tests and the compile-error fixtures");

    // The vendored module definition file, to check `src/sys/sys.zig` against.
    napi_module.addAnonymousImport("node_def", .{ .root_source_file = b.path("vendor/node-api-headers/def/node.def") });
    const unit_tests = b.addTest(.{ .root_module = napi_module });
    unit_step.dependOn(&b.addRunArtifact(unit_tests).step);
    // `napi-sys` is a module of its own, with its own tests.
    const sys_tests = b.addTest(.{ .root_module = napi_module.import_table.get("napi-sys").? });
    unit_step.dependOn(&b.addRunArtifact(sys_tests).step);

    // (The build system matches the expected text against the end of an error line.)
    const hint = " Use a supported type or napi.Value, or make the declaration non-pub.";
    const compile_error_cases = [_]struct { file: []const u8, expected: []const u8 }{
        .{
            .file = "bad_param.zig",
            .expected = "napi: function 'resize': parameter 2 ('[*]const u8'): '[*]const u8' cannot be converted from a JS value." ++ hint,
        },
        .{
            .file = "bad_return.zig",
            .expected = "napi: method 'Image.pixels': return type '[*]u8': '[*]u8' cannot be converted to a JS value." ++ hint,
        },
        .{
            .file = "bad_static_getter.zig",
            .expected = "napi: static getter 'Config.default_level' must take no JS arguments",
        },
        .{
            .file = "unexported_class.zig",
            .expected = "napi: function 'make': return type 'unexported_class.Hidden': 'unexported_class.Hidden' is a struct with methods, " ++
                "so it would be a class, but it is not a pub declaration of the addon root file." ++ hint,
        },
    };
    for (compile_error_cases) |case| {
        const bad = addAddonFrom(b, b, .{
            .name = std.fs.path.stem(case.file),
            .root_source_file = b.path(b.fmt("tests/compile_errors/{s}", .{case.file})),
            .target = target,
            .optimize = optimize,
            .napi = undefined,
            .dts = null,
        });
        bad.lib.expect_errors = .{ .contains = case.expected };
        unit_step.dependOn(&bad.lib.step);
    }
    // Declarations are generated for the addon's target, not for the build
    // machine: a Windows-only root whose signatures differ between 32 and
    // 64 bits must yield the right `.d.ts` for each, from any host.
    const TargetCase = struct { arch: std.Target.Cpu.Arch, expected: []const []const u8 };
    const target_cases = [_]TargetCase{
        .{ .arch = .x86, .expected = &.{
            "export type Architecture = 'x86'",
            "export declare function currentProcess(): number",
            "export declare function closeHandle(handle: number): boolean",
        } },
        .{ .arch = .x86_64, .expected = &.{
            "export type Architecture = 'x64'",
            "export declare function currentProcess(): bigint",
            "export declare function closeHandle(handle: bigint): boolean",
        } },
    };
    for (target_cases) |case| {
        const windows_only = addAddonFrom(b, b, .{
            .name = b.fmt("typegen-target-{s}", .{@tagName(case.arch)}),
            .root_source_file = b.path("tests/typegen_target/lib.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = case.arch, .os_tag = .windows, .abi = .gnu }),
            .optimize = optimize,
            .napi = undefined,
        });
        const check = b.addCheckFile(windows_only.dts_file.?, .{ .expected_matches = case.expected });
        unit_step.dependOn(&check.step);
    }
    return unit_step;
}

/// The WebAssembly example, run through emnapi when its runtime is
/// installed (`npm install` at the repository root).
fn addWasm(b: *std.Build, runtime_steps: RuntimeSteps) *std.Build.Step {
    const wasm = addAddonFrom(b, b, .{
        .name = "wasm",
        .root_source_file = b.path("examples/wasm/src/lib.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi }),
        .optimize = .small,
        .napi = undefined,
    });
    const wasm_step = b.step("wasm", "Build the WebAssembly example into zig-out/examples/wasm");
    wasm.installTo(b, wasm_step, .{ .custom = "examples/wasm" });

    // The threaded flavour: Async and ThreadsafeFunction over wasi-threads.
    const threads = addAddonFrom(b, b, .{
        .name = "wasm-threads",
        .root_source_file = b.path("examples/wasm-threads/src/lib.zig"),
        .target = b.resolveTargetQuery(.{
            .cpu_arch = .wasm32,
            .os_tag = .wasi,
            .cpu_features_add = std.Target.wasm.featureSet(&.{ .atomics, .bulk_memory }),
        }),
        .optimize = .small,
        .napi = undefined,
    });
    threads.installTo(b, wasm_step, .{ .custom = "examples/wasm-threads" });

    const wasm_test_step = b.step("test-wasm", "Run the WebAssembly example under emnapi (skips if emnapi is not installed)");
    wasm_test_step.dependOn(&nodeTests(b, "examples/wasm/test", wasm).step);
    wasm_test_step.dependOn(&nodeTests(b, "examples/wasm-threads/test", threads).step);
    inline for (.{ "bun", "deno" }) |runtime| {
        @field(runtime_steps, runtime).dependOn(&runtimeTests(b, runtime, "examples/wasm/test", wasm).step);
        @field(runtime_steps, runtime).dependOn(&runtimeTests(b, runtime, "examples/wasm-threads/test", threads).step);
    }

    // Both modules in headless Chromium, Firefox and WebKit (whichever
    // Playwright has installed; NAPI_ZIG_BROWSERS picks). Not part of
    // `test`: it needs the `playwright` package and browser downloads.
    const browser_run = b.addSystemCommand(&.{"node"});
    browser_run.addFileArg(b.path("tests/browser/run.mjs"));
    browser_run.addFileArg(wasm.node_file);
    browser_run.addFileArg(threads.node_file);
    browser_run.has_side_effects = true;
    const browser_step = b.step("test-browser", "Run the WebAssembly examples in headless Chromium, Firefox and WebKit (needs playwright)");
    browser_step.dependOn(&browser_run.step);
    return wasm_test_step;
}

/// napi-zig vs hand-written C against Node-API vs plain JS (and napi-rs,
/// if `cargo build --release` was run in bench/rs).
fn addBench(b: *std.Build, target: std.Build.ResolvedTarget) void {
    const bench_zig = addAddonFrom(b, b, .{
        .name = "bench_zig",
        .root_source_file = b.path("bench/zig/lib.zig"),
        .target = target,
        .optimize = .fast,
        .napi = undefined,
        .dts = null,
    });
    const bench_c_module = b.createModule(.{ .target = target, .optimize = .fast, .link_libc = true, .strip = true });
    bench_c_module.addCSourceFile(.{ .file = b.path("bench/c/addon.c"), .flags = &.{"-DNAPI_VERSION=8"} });
    bench_c_module.addIncludePath(b.path("vendor/node-api-headers/include"));
    const bench_c = b.addLibrary(.{ .linkage = .dynamic, .name = "bench_c", .root_module = bench_c_module });
    bench_c.linker_allow_shlib_undefined = true;
    if (target.result.os.tag == .windows) bench_c_module.addObjectFile(addon_api.nodeImportLibrary(b, b, target));

    const bench_run = b.addSystemCommand(&.{"node"});
    bench_run.addFileArg(b.path("bench/run.mjs"));
    bench_run.addArg("--zig");
    bench_run.addFileArg(bench_zig.node_file);
    bench_run.addArg("--c");
    bench_run.addFileArg(b.addWriteFiles().addCopyFile(bench_c.getEmittedBin(), "bench_c.node"));
    bench_run.addArg("--rs-dir");
    bench_run.addDirectoryArg(b.path("bench/rs"));
    bench_run.has_side_effects = true;
    const bench_step = b.step("bench", "Run the benchmarks (build bench/rs with cargo first to include napi-rs)");
    bench_step.dependOn(&bench_run.step);
}
