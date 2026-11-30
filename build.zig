//! napi-zig build script.
//!
//! As a dependency, this file is also the public build API: import it from
//! your `build.zig` and call `addAddon` to build a `.node` file plus its
//! TypeScript declarations.
//!
//!     const napi = @import("napi");
//!
//!     pub fn build(b: *std.Build) void {
//!         const addon = napi.addAddon(b, .{
//!             .name = "my-addon",
//!             .root_source_file = b.path("src/lib.zig"),
//!             .target = b.standardTargetOptions(.{}),
//!             .optimize = b.standardOptimizeOption(.{}),
//!             .napi = b.dependency("napi", .{}),
//!         });
//!         addon.install(b);
//!     }

const std = @import("std");

pub const default_napi_version = 8;

pub const AddonOptions = struct {
    /// Output is `<name>.node`.
    name: []const u8,
    root_source_file: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    /// The napi-zig package: `b.dependency("napi", .{})`.
    napi: *std.Build.Dependency,
    /// Extra modules importable from the addon. For `.d.ts` generation they
    /// are also compiled for the host, so they must not pin a target.
    imports: []const std.Build.Module.Import = &.{},
    /// File name of the generated TypeScript declarations; null disables
    /// generation (required if the addon cannot be compiled for the host).
    dts: ?[]const u8 = "index.d.ts",
    /// Node-API version the addon declares to Node.js.
    napi_version: i32 = default_napi_version,
    /// How the addon finds the Node-API functions of the process that loads it.
    host_binding: HostBinding = .import,
    /// Defaults to true everywhere except Windows. Threads created by an
    /// addon must be libc threads to coexist with Node.js.
    link_libc: ?bool = null,
    /// Defaults to stripping debug info in fast and small release modes.
    strip: ?bool = null,
};

pub const HostBinding = enum {
    /// Import the functions by name; the OS loader binds them. On Windows
    /// this ties the addon to a host executable named `node.exe`.
    import,
    /// Look the functions up in the running process when the addon is
    /// loaded. Works with any host executable name (Electron, renamed or
    /// embedded Node.js) and needs no import library - the equivalent of
    /// node-gyp's Windows delay-load hook, on every platform.
    dynamic,
};

pub const Addon = struct {
    name: []const u8,
    /// The shared library compile step.
    lib: *std.Build.Step.Compile,
    /// The addon's root module, e.g. to add more imports.
    module: *std.Build.Module,
    /// The `napi` module the addon imports.
    napi_module: *std.Build.Module,
    /// `<name>.node`
    node_file: std.Build.LazyPath,
    node_file_name: []const u8,
    /// Generated declarations, if enabled.
    dts_file: ?std.Build.LazyPath,
    dts_file_name: ?[]const u8,

    /// Installs `<name>.node` (and the `.d.ts`) into the root of the install
    /// prefix (`zig-out/`) as part of the default install step.
    pub fn install(addon: *const Addon, b: *std.Build) void {
        addon.installTo(b, b.getInstallStep(), .prefix);
    }

    /// Installs the outputs into `dir` when `step` runs.
    pub fn installTo(addon: *const Addon, b: *std.Build, step: *std.Build.Step, dir: std.Build.InstallDir) void {
        step.dependOn(&b.addInstallFileWithDir(addon.node_file, dir, addon.node_file_name).step);
        if (addon.dts_file) |dts| {
            step.dependOn(&b.addInstallFileWithDir(dts, dir, addon.dts_file_name.?).step);
        }
    }
};

/// Builds a Node.js addon from a Zig root file.
pub fn addAddon(b: *std.Build, options: AddonOptions) *Addon {
    return addAddonFrom(b, options.napi.builder, options);
}

fn addAddonFrom(b: *std.Build, napi_builder: *std.Build, options: AddonOptions) *Addon {
    const os = options.target.result.os.tag;

    const dynamic_host = options.host_binding == .dynamic and !options.target.result.cpu.arch.isWasm();
    const napi_module = createNapiModule(b, napi_builder, .{
        .typegen = false,
        .napi_version = options.napi_version,
        .dynamic_host = dynamic_host,
    });
    const module = b.createModule(.{
        .root_source_file = options.root_source_file,
        .target = options.target,
        .optimize = options.optimize,
        // (dlsym, used for dynamic binding, also comes from libc.)
        .link_libc = if (dynamic_host and os != .windows) true else options.link_libc orelse (os != .windows),
        .strip = options.strip orelse (options.optimize == .fast or options.optimize == .small),
        .imports = options.imports,
    });
    module.addImport("napi", napi_module);

    const is_wasm = options.target.result.cpu.arch.isWasm();
    const lib = if (is_wasm) wasm: {
        // Experimental: a WebAssembly module for emnapi-style runtimes. The
        // host supplies `napi_*` as imports and needs `malloc`/`free`.
        const exe = b.addExecutable(.{ .name = options.name, .root_module = module });
        exe.entry = .disabled;
        exe.rdynamic = true;
        exe.wasi_exec_model = .reactor;
        // Callbacks are called through the function table.
        exe.export_table = true;
        module.export_symbol_names = &.{ "malloc", "free" };
        break :wasm exe;
    } else b.addLibrary(.{
        .linkage = .dynamic,
        .name = options.name,
        .root_module = module,
    });
    // `napi_*` symbols live in the host process (node) and are bound when
    // the addon is loaded: ELF allows them to stay undefined, Mach-O needs
    // `-undefined dynamic_lookup`, and Windows needs an import library.
    lib.linker_allow_shlib_undefined = true;
    if (os == .windows and !dynamic_host) {
        module.addObjectFile(nodeImportLibrary(b, napi_builder, options.target));
    }

    const node_file_name = b.fmt("{s}.{s}", .{ options.name, if (is_wasm) "wasm" else "node" });
    const addon = b.allocator.create(Addon) catch @panic("OOM");
    addon.* = .{
        .name = options.name,
        .lib = lib,
        .module = module,
        .napi_module = napi_module,
        // Node.js picks the loader by extension, so give the library its
        // `.node` name already inside the cache.
        .node_file = b.addWriteFiles().addCopyFile(lib.getEmittedBin(), node_file_name),
        .node_file_name = node_file_name,
        .dts_file = null,
        .dts_file_name = options.dts,
    };

    if (options.dts) |dts_name| {
        // The same root file, compiled for the host with `napi` in typegen
        // mode: reflection only, nothing is exported or linked against node.
        const host = b.graph.host;
        const typegen_napi = createNapiModule(b, napi_builder, .{ .typegen = true, .napi_version = options.napi_version });
        const host_addon = b.createModule(.{
            .root_source_file = options.root_source_file,
            .imports = options.imports,
        });
        host_addon.addImport("napi", typegen_napi);
        const typegen_exe = b.addExecutable(.{
            .name = b.fmt("{s}-typegen", .{options.name}),
            .root_module = b.createModule(.{
                .root_source_file = napi_builder.path("src/typegen_main.zig"),
                .target = host,
                .optimize = .debug,
                .imports = &.{
                    .{ .name = "napi", .module = typegen_napi },
                    .{ .name = "addon", .module = host_addon },
                },
            }),
        });
        const run = b.addRunArtifact(typegen_exe);
        addon.dts_file = run.addOutputFileArg(dts_name);
        run.addFileArg(options.root_source_file);
    }

    return addon;
}

const NapiModuleOptions = struct { typegen: bool, napi_version: i32, dynamic_host: bool = false };

fn createNapiModule(b: *std.Build, napi_builder: *std.Build, options: NapiModuleOptions) *std.Build.Module {
    const build_options = b.addOptions();
    build_options.addOption(bool, "typegen", options.typegen);
    build_options.addOption(i32, "napi_version", options.napi_version);
    build_options.addOption(bool, "dynamic_host", options.dynamic_host);
    const module = b.createModule(.{ .root_source_file = napi_builder.path("src/napi.zig") });
    module.addOptions("napi_build_options", build_options);
    return module;
}

/// Generates the import library that binds `napi_*` to `node.exe`, from the
/// vendored module definition file.
fn nodeImportLibrary(b: *std.Build, napi_builder: *std.Build, target: std.Build.ResolvedTarget) std.Build.LazyPath {
    const machine = switch (target.result.cpu.arch) {
        .x86_64 => "i386:x86-64",
        .x86 => "i386",
        .aarch64 => "arm64",
        .arm, .thumb => "arm",
        else => @panic("napi-zig: unsupported Windows architecture"),
    };
    const dlltool = b.addSystemCommand(&.{ b.graph.zig_exe, "dlltool", "-m", machine, "-D", "node.exe", "-d" });
    dlltool.addFileArg(napi_builder.path("vendor/node-api-headers/def/node.def"));
    dlltool.addArg("-l");
    return dlltool.addOutputFileArg("node.lib");
}

// ---------------------------------------------------------------------------
// The napi-zig repository's own build
// ---------------------------------------------------------------------------

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Exposed for consumers that only want the bindings without `addAddon`.
    const build_options = b.addOptions();
    build_options.addOption(bool, "typegen", false);
    build_options.addOption(i32, "napi_version", default_napi_version);
    build_options.addOption(bool, "dynamic_host", false);
    const napi_module = b.addModule("napi", .{
        .root_source_file = b.path("src/napi.zig"),
        .target = target,
        .optimize = optimize,
    });
    napi_module.addOptions("napi_build_options", build_options);

    // Everything below is for developing napi-zig itself. When the package
    // is fetched as a dependency it ships without examples, tests and
    // benchmarks (see `.paths` in build.zig.zon), so stop here.
    if (b.pkg_hash.len != 0) return;

    // Unit tests (pure Zig: naming, typegen, cloning; no node required).
    const unit_tests = b.addTest(.{ .root_module = napi_module });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const unit_step = b.step("test-unit", "Run the Zig unit tests");
    unit_step.dependOn(&run_unit_tests.step);

    // The vendored module definition file, to check `src/c.zig` against.
    napi_module.addAnonymousImport("node_def", .{ .root_source_file = b.path("vendor/node-api-headers/def/node.def") });

    // Diagnostics: these addons must fail to compile, naming the export.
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
            .file = "unexported_class.zig",
            .expected = "napi: function 'make': return type 'unexported_class.Hidden': 'unexported_class.Hidden' is a struct with methods, " ++
                "so it would be a class, but it is not a pub declaration of the addon root file." ++ hint,
        },
    };
    for (compile_error_cases) |case| {
        const bad = addAddonFrom(b, b, .{
            .name = std.fs.path.stem(case.file),
            .root_source_file = b.path(b.fmt("test/compile_errors/{s}", .{case.file})),
            .target = target,
            .optimize = optimize,
            .napi = undefined,
            .dts = null,
        });
        bad.lib.expect_errors = .{ .contains = case.expected };
        unit_step.dependOn(&bad.lib.step);
    }

    // The example addon, built in-tree.
    const example = addAddonFrom(b, b, .{
        .name = "basic",
        .root_source_file = b.path("examples/basic/src/lib.zig"),
        .target = target,
        .optimize = optimize,
        .napi = undefined,
    });
    const example_dir: std.Build.InstallDir = .{ .custom = "example" };
    const example_step = b.step("example", "Build the example addon into zig-out/example");
    example.installTo(b, example_step, example_dir);
    b.getInstallStep().dependOn(example_step);

    // End-to-end tests: load the example addon in Node.js.
    const node_tests = b.addSystemCommand(&.{"node"});
    node_tests.addFileArg(b.path("examples/basic/test/run.mjs"));
    node_tests.addFileArg(example.node_file);
    node_tests.addFileArg(example.dts_file.?);
    node_tests.has_side_effects = true;
    const node_step = b.step("test-node", "Run the Node.js end-to-end tests against the example addon");
    node_step.dependOn(&node_tests.step);

    // The same suite against the example built with dynamic host binding.
    const dynamic_example = addAddonFrom(b, b, .{
        .name = "basic",
        .root_source_file = b.path("examples/basic/src/lib.zig"),
        .target = target,
        .optimize = optimize,
        .napi = undefined,
        .host_binding = .dynamic,
    });
    const dynamic_step = b.step("example-dynamic", "Build the example addon with dynamic host binding into zig-out/example-dynamic");
    dynamic_example.installTo(b, dynamic_step, .{ .custom = "example-dynamic" });
    const dynamic_tests = b.addSystemCommand(&.{"node"});
    dynamic_tests.addFileArg(b.path("examples/basic/test/run.mjs"));
    dynamic_tests.addFileArg(dynamic_example.node_file);
    dynamic_tests.addFileArg(dynamic_example.dts_file.?);
    dynamic_tests.has_side_effects = true;
    const node_dynamic_step = b.step("test-node-dynamic", "Run the Node.js tests against the dynamically bound example");
    node_dynamic_step.dependOn(&dynamic_tests.step);

    // Experimental WebAssembly build of a thread-free fixture, run through
    // emnapi when its runtime is installed (see test/wasm/README.md).
    const wasm_fixture = addAddonFrom(b, b, .{
        .name = "fixture",
        .root_source_file = b.path("test/wasm/lib.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi }),
        .optimize = .small,
        .napi = undefined,
    });
    const wasm_step = b.step("wasm", "Build the WebAssembly fixture into zig-out/wasm");
    wasm_fixture.installTo(b, wasm_step, .{ .custom = "wasm" });
    const wasm_tests = b.addSystemCommand(&.{"node"});
    wasm_tests.addFileArg(b.path("test/wasm/run.mjs"));
    wasm_tests.addFileArg(wasm_fixture.node_file);
    wasm_tests.has_side_effects = true;
    const wasm_test_step = b.step("test-wasm", "Run the WebAssembly fixture under emnapi (skips if emnapi is not installed)");
    wasm_test_step.dependOn(&wasm_tests.step);

    // Benchmarks: napi-zig vs hand-written C against Node-API vs plain JS
    // (and napi-rs, if `cargo build --release` was run in bench/rs).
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
    if (target.result.os.tag == .windows) bench_c_module.addObjectFile(nodeImportLibrary(b, b, target));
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

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(unit_step);
    test_step.dependOn(node_step);
    test_step.dependOn(node_dynamic_step);
    test_step.dependOn(wasm_test_step);
}
