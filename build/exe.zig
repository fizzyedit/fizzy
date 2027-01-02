const std = @import("std");
// dvui's build API via the SDK package, which owns the repo's only dvui pin.
const dvui = @import("fizzy_sdk").dvui;
// Vendored Velopack glue — see build/velopack.zig header (never `@import("velopack_zig")`).
const velopack = @import("velopack.zig");
const plugin = @import("fizzy_sdk").plugin;
const core_mod = @import("fizzy_sdk").core_module;
const common = @import("common.zig");
const plugins = @import("plugins.zig");
const sdk = @import("sdk.zig");
// Fizzy's native backend, a package of its own (`backend/`): its build helpers wire it under dvui.
const fizzy_backend = @import("fizzy_backend");

const workbench_plugin = plugins.workbench;
const text_plugin = plugins.text;
const markdown_plugin = plugins.markdown;
const image_plugin = plugins.image;
const SdlSystemPaths = common.SdlSystemPaths;

/// Install stripped exe + built-in plugin dylibs for `vpk pack --packDir`.
pub fn addVelopackPackDirInstall(
    b: *std.Build,
    exe: *std.Build.Step.Compile,
    fizzy: FizzyExecutable,
    pack_input_subdir: []const u8,
    pack_plugins_subdir: []const u8,
    after_step: *std.Build.Step,
) *std.Build.Step {
    const pack_exe_install_dir: std.Build.InstallDir = .{ .custom = pack_input_subdir };
    const pack_plugins_install_dir: std.Build.InstallDir = .{ .custom = pack_plugins_subdir };

    const install_pack_exe = b.addInstallArtifact(exe, .{
        .dest_dir = .{ .override = pack_exe_install_dir },
    });
    install_pack_exe.step.dependOn(after_step);

    var tail: *std.Build.Step = &install_pack_exe.step;

    for (fizzy.dylibs) |dylib| {
        const install_dylib = plugin.installBuiltinPlugin(b, dylib.compile, dylib.id, pack_plugins_install_dir);
        install_dylib.step.dependOn(tail);
        tail = &install_dylib.step;
    }

    return tail;
}

pub const Dylib = struct {
    /// The plugin's id, which names its folder under `plugins/`.
    id: []const u8,
    compile: *std.Build.Step.Compile,
};

pub const FizzyExecutable = struct {
    /// The desktop executable, or Android's static libmain.a for an SDL JNI library.
    exe: *std.Build.Step.Compile,
    /// The built-in plugins built as dynamic libraries: workbench first, then the others in the
    /// order they are linked. Native-only; empty on wasm targets and when plugins are link-only.
    dylibs: []const Dylib = &.{},
    /// Fizzy's own native backend module (the backend package's `SDLBackend`) the executable
    /// draws with; null for dvui's `sdl3` backend.
    backend: ?*std.Build.Module = null,
};

/// What the native executable draws with.
pub const NativeBackend = enum {
    /// Fizzy's own backend (the `backend/` package): SDL3 for the window and events, an
    /// SDL_GPU renderer of its own, custom fragment programs.
    fizzy,
    /// dvui's SDL3 backend: SDL_Renderer, fixed shaders.
    sdl3,
};

/// Fizzy's own everywhere: on Windows its D3D12 swapchain composites the transparent window
/// through DirectComposition (fizzyedit/SDL) over the Acrylic backdrop, and its custom programs
/// (the liquid glass) run there as they do on Metal and Vulkan. `-Dnative-backend=sdl3` still
/// builds dvui's.
pub fn defaultNativeBackend(target: std.Build.ResolvedTarget) NativeBackend {
    _ = target;
    return .fizzy;
}

/// dvui as the executable links it, and the backend under it.
pub const NativeDvui = struct {
    dep: *std.Build.Dependency,
    dvui: *std.Build.Module,
    backend: *std.Build.Module,
};

/// dvui on the native backend asked for: fizzy's (`fizzyNativeDvui`), or dvui's own SDL3 backend.
/// The executable's, and a dvui app's of its own (`fizzy.addDvui`, in `build.zig`).
pub fn nativeDvui(
    b: *std.Build,
    native_backend: NativeBackend,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    accesskit: dvui.AccesskitOptions,
    sdl_paths: ?SdlSystemPaths,
) NativeDvui {
    return switch (native_backend) {
        .fizzy => fizzyNativeDvui(b, target, optimize, accesskit, sdl_paths),
        .sdl3 => blk: {
            const dep = if (sdl_paths) |p|
                sdk.dvuiDependency(b, .{
                    .target = target,
                    .optimize = optimize,
                    .backend = .sdl3,
                    .accesskit = accesskit,
                    .system_include_path = p.include,
                    .system_framework_path = p.framework,
                    .library_path = p.lib,
                })
            else
                sdk.dvuiDependency(
                    b,
                    .{ .target = target, .optimize = optimize, .backend = .sdl3, .accesskit = accesskit },
                );
            break :blk .{ .dep = dep, .dvui = dep.module("dvui_sdl3"), .backend = dep.module("sdl3") };
        },
    };
}

/// dvui in its `custom` mode with fizzy's backend linked under it — as `build/web.zig` does for
/// the web. Every option is the one dvui's own `sdl3` mode sets, so dvui's shape, and with it
/// the plugin ABI fingerprint, is the same either way.
fn fizzyNativeDvui(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    accesskit: dvui.AccesskitOptions,
    sdl_paths: ?SdlSystemPaths,
) NativeDvui {
    const dep = sdk.dvuiDependency(b, .{
        .target = target,
        .optimize = optimize,
        .backend = .custom,
        .android_include_path = if (target.result.abi.isAndroid()) sdl_paths.?.include else @as(?std.Build.LazyPath, null),
        .accesskit = accesskit,
        .libc = true,
        .freetype = true,
        .@"tiny-file-dialogs" = true,
        .@"stb-image" = true,
        .@"tree-sitter" = true,
    });
    const dvui_mod = dep.module("dvui");
    if (target.result.abi.isAndroid()) {
        const include = sdl_paths.?.include;
        const triple = include.path(b, b.fmt("{s}-linux-android", .{@tagName(target.result.cpu.arch)}));
        dvui_mod.addSystemIncludePath(include);
        dvui_mod.addSystemIncludePath(triple);
        dvui_mod.pic = true;
        // These C libraries are enabled by the same options above; Zig has no Android libc headers.
        const freetype = dep.builder.lazyDependency("freetype", .{ .target = target, .optimize = optimize });
        const tree_sitter = dep.builder.lazyDependency("tree_sitter", .{ .target = target, .optimize = optimize });
        if (freetype) |ft| {
            ft.artifact("freetype").root_module.addSystemIncludePath(include);
            ft.artifact("freetype").root_module.addSystemIncludePath(triple);
            ft.artifact("freetype").root_module.pic = true;
        }
        if (tree_sitter) |ts| {
            ts.artifact("tree-sitter").root_module.addSystemIncludePath(include);
            ts.artifact("tree-sitter").root_module.addSystemIncludePath(triple);
            ts.artifact("tree-sitter").root_module.pic = true;
        }
    }

    const backend = fizzy_backend.backendModule(
        backendDependency(b),
        dvui_mod,
        backendOptions(target, optimize, sdl_paths),
    );
    // The app's own crash module: its `sigaction` speaks bionic's layout on Android.
    backend.addImport("crash", sdk.crashModule(b, target, optimize));
    return .{ .dep = dep, .dvui = dvui_mod, .backend = backend };
}

/// The backend package (`backend/`), as a dependency of this build.
pub fn backendDependency(b: *std.Build) *std.Build.Dependency {
    return b.dependency("fizzy_backend", .{});
}

pub fn backendOptions(
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    sdl_paths: ?SdlSystemPaths,
) fizzy_backend.Options {
    return .{
        .target = target,
        .optimize = optimize,
        .sdk = if (sdl_paths) |p| .{
            .include = p.include,
            .framework = p.framework,
            .lib = p.lib,
        } else null,
    };
}

/// Window and platform pieces for apps on either SDL3 backend (the backend package's
/// `platform`). Fizzy's own backend imports it as well.
pub fn platformModule(
    b: *std.Build,
    native: NativeDvui,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    sdl_paths: ?SdlSystemPaths,
) *std.Build.Module {
    return fizzy_backend.platformModule(
        backendDependency(b),
        native.dvui,
        native.backend,
        backendOptions(target, optimize, sdl_paths),
    );
}

/// What every native executable of one target links and builds its plugins against: dvui on the
/// native backend, `core`, the SDK and `icons`. Made once, so the plain executable and the
/// packaged one share it.
pub const NativeFramework = struct {
    native: NativeDvui,
    core: *std.Build.Module,
    sdk: *std.Build.Module,
    icons: ?*std.Build.Module,
    /// The glass look the backend dresses OS windows with; the dylibs' `core` takes it too.
    glass_look: *std.Build.Module,
};

pub fn nativeFramework(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    accesskit: dvui.AccesskitOptions,
    native_backend: NativeBackend,
    sdl_paths: ?SdlSystemPaths,
) NativeFramework {
    const native = nativeDvui(b, native_backend, target, optimize, accesskit, sdl_paths);
    const glass_look = fizzy_backend.glassLookModule(backendDependency(b));
    // Its in-app glass, the backend's (`glassModule`): `core` over the same dvui takes the same
    // one.
    const glass = fizzy_backend.glassModule(backendDependency(b), native.dvui);

    // Shared `core` module (gfx/math/fs/generated atlas/platform/paths/dvui hub +
    // generic widgets). Import set is shared with the plugin SDK path — see sdk/core_module.zig.
    const core_module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("core/core.zig"),
    });
    const icons = core_mod.addImports(
        b,
        core_module,
        native.dvui,
        b.dependency("fizzy_sdk", .{}).builder,
        target,
        optimize,
        glass_look,
        glass,
    );
    const proxy_bridge_host_mod = sdk.addProxyBridgeModule(b, target, optimize, native.dep, native.dvui);
    return .{
        .native = native,
        .core = core_module,
        .sdk = sdk.wireSdkModule(b, target, optimize, native.dvui, proxy_bridge_host_mod, core_module, null),
        .icons = icons,
        .glass_look = glass_look,
    };
}

pub fn addFizzyExecutableForTarget(
    b: *std.Build,
    /// Null on the configure pass that fetches Velopack (`app.readConfig`).
    vz: ?velopack.Dep,
    resolved_target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    framework: NativeFramework,
    native_backend: NativeBackend,
    build_opts: *std.Build.Step.Options,
    workbench_opts: *std.Build.Step.Options,
    assets_module: *std.Build.Module,
    /// `pub const png`: the window's icon (`app.Branding.png`).
    app_icon_module: *std.Build.Module,
    /// The resource script embedded on Windows (`app.Branding.rc`).
    windows_rc: std.Build.LazyPath,
    sdl_paths: ?SdlSystemPaths,
    velopack_enabled: bool,
    /// The application's short name (see app/AppInfo.zig) — the executable's name. Passed in
    /// rather than hardcoded so an app built on fizzy as a library names its own binary.
    app_name: []const u8,
    /// Consumer-owned layout file. When set, Editor calls `app_layout.layout(ctx, *Layout)`
    /// instead of fizzy's own shape. `ctx` is `context()` if the file exports it, else
    /// `Host.layout_ctx`. The file imports `dvui`, `app`, `core`, and `fizzy_sdk` — not
    /// `fizzy` / `Editor` — so the module graph does not cycle.
    app_layout: ?std.Build.LazyPath,
    /// Consumer-owned `layout.zon` a profile without one starts from
    /// (`src/backend/layout_file.zig`).
    app_layout_start: ?std.Build.LazyPath,
    /// Every plugin the application links, in registration order: fizzy's own
    /// (`fizzy.plugins`, built here) and the application's, each a static module from a plugin
    /// package (`plugin_dep.module("plugin")`). Listed in the generated `bundled_plugins` module
    /// under its plugin id.
    app_plugins: []const sdk.BundledPlugin,
    /// False for a link-only app (`-Ddynamic-plugins=false`): no plugin dylib is built.
    dynamic_plugins: bool,
) !FizzyExecutable {
    const native = framework.native;
    const dvui_mod = native.dvui;

    const dvui_proxy_dep = sdk.dvuiDependency(b, .{
        .target = resolved_target,
        .optimize = optimize,
        .backend = .proxy,
        .accesskit = .off,
        .android_include_path = if (resolved_target.result.abi.isAndroid()) sdl_paths.?.include else @as(?std.Build.LazyPath, null),
    });
    const dvui_proxy_mod = dvui_proxy_dep.module("dvui_proxy");
    const proxy_bridge_plugin_mod = dvui_proxy_dep.module("proxy_bridge");

    const mod = b.createModule(.{ // private: one per target, and 0.17 refuses a second public "App"
        .target = resolved_target,
        .optimize = optimize,
        // Resolve against fizzy's build root so outside apps can consume the package.
        .root_source_file = b.path("src/Entry.zig"),
    });
    const exe = if (resolved_target.result.abi.isAndroid()) blk: {
        mod.pic = true;
        mod.addImport("android_sdl_main", @import("android.zig").sdlMainModule(b, resolved_target, optimize));
        const lib = b.addLibrary(.{ .linkage = .static, .name = "main", .root_module = mod });
        lib.bundle_ubsan_rt = true;
        lib.bundle_compiler_rt = true;
        break :blk lib;
    } else b.addExecutable(.{ .name = app_name, .root_module = mod });
    exe.root_module.strip = false;
    // The id a crash report names this exact binary by (`app/crash/image.zig`); see
    // `sdk/plugin_sdk.zig`'s `create`.
    if (resolved_target.result.ofmt == .elf) exe.build_id = .fast;

    exe.root_module.addImport("assets", assets_module);
    exe.root_module.addImport("app_icon", app_icon_module);
    exe.root_module.addImport("build_opts", sdk.buildOptsModule(build_opts));

    if (optimize != .debug) {
        switch (resolved_target.result.os.tag) {
            .windows => {
                exe.subsystem = .windows;
                // MSVC's libcmt links `WinMainCRTStartup` (needs `WinMain`) for /SUBSYSTEM:WINDOWS.
                // Fizzy exposes `main`, so force the C `main` entry which works for either
                // subsystem.
                if (resolved_target.result.abi == .msvc) {
                    exe.entry = .{ .symbol_name = "mainCRTStartup" };
                }
            },
            else => exe.subsystem = .posix,
        }
    }

    exe.root_module.addImport("dvui", dvui_mod);
    exe.root_module.addImport("backend", native.backend);
    exe.root_module.addImport("platform", platformModule(b, native, resolved_target, optimize, sdl_paths));
    // On dvui's own SDL3 backend (`-Dnative-backend=sdl3`), which has no viewports.
    exe.root_module.addImport("viewports_none", fizzy_backend.viewportsNoneModule(backendDependency(b), dvui_mod));
    // Which of the two the executable links (`backend_native.viewports`).
    const native_backend_opts = b.addOptions();
    native_backend_opts.addOption(bool, "fizzy", native_backend == .fizzy);
    exe.root_module.addImport("native_backend", native_backend_opts.createModule());

    const core_module = framework.core;
    const icons_module = framework.icons;
    exe.root_module.addImport("core", core_module);
    if (icons_module) |icons| exe.root_module.addImport("icons", icons);

    const core_proxy_module = b.createModule(.{
        .target = resolved_target,
        .optimize = optimize,
        .root_source_file = b.path("core/core.zig"),
    });
    _ = core_mod.addImports(
        b,
        core_proxy_module,
        dvui_proxy_mod,
        b.dependency("fizzy_sdk", .{}).builder,
        resolved_target,
        optimize,
        framework.glass_look,
        null,
    );

    // `macos_fsevents` is load-bearing for `FolderWatcher`: it watches a whole project folder,
    // and the kqueue fallback needs a file descriptor per directory *and* per file — exactly the
    // shape that exhausts the fd limit on a real repo. FSEvents covers the subtree with one
    // stream. The option only exists when nightwatch is built for macOS, hence the split.
    const nightwatch_dep = if (resolved_target.result.os.tag == .macos)
        b.lazyDependency("nightwatch", .{ .target = resolved_target, .optimize = optimize, .macos_fsevents = true })
    else
        b.lazyDependency("nightwatch", .{ .target = resolved_target, .optimize = optimize });
    if (nightwatch_dep) |dep| {
        exe.root_module.addImport("nightwatch", dep.module("nightwatch"));
    }

    const sdk_module = framework.sdk;
    exe.root_module.addImport("fizzy_sdk", sdk_module);
    const sdk_proxy_module = sdk.wireSdkModule(
        b,
        resolved_target,
        optimize,
        dvui_proxy_mod,
        proxy_bridge_plugin_mod,
        core_proxy_module,
        null,
    );
    // What this application links, as build data: a generated module whose `modules` tuple
    // names every statically linked plugin, so the runtime registers, probes and falls back
    // to whatever is listed here and never a plugin by name. An app built on fizzy lists its
    // own (`buildApp`), fizzy's among them or not.
    const linked = plugins.link(b, .{
        .target = resolved_target,
        .optimize = optimize,
        .dvui = dvui_mod,
        .core = core_module,
        .sdk = sdk_module,
        .icons = icons_module,
        .backend = native.backend,
        .workbench_opts = workbench_opts,
        .consumer = exe.root_module,
        .markdown = resolved_target.result.cpu.arch != .wasm32 and !resolved_target.result.abi.isAndroid(),
    }, app_plugins);
    const markdown_module = linked.markdown;
    const bundled = sdk.bundledPluginsModule(b, resolved_target, optimize, linked.plugins);
    exe.root_module.addImport("bundled_plugins", bundled);

    const singleton_app_dep = b.dependency("dvui_singleton_app", .{
        .target = resolved_target,
        .optimize = optimize,
    });
    exe.root_module.addImport("singleton_app", singleton_app_dep.module("singleton_app"));

    // The `app` framework module: the plugin store and what it needs. Fizzy is its first
    // consumer, not its owner — see `app/root.zig`.
    const app_module = sdk.wireAppModule(
        b,
        resolved_target,
        optimize,
        dvui_mod,
        core_module,
        sdk_module,
        icons_module,
        markdown_module,
        if (nightwatch_dep) |dep| dep.module("nightwatch") else null,
        build_opts,
        singleton_app_dep.module("singleton_app"),
        exe.root_module,
    );
    app_module.addImport("bundled_plugins", bundled);

    sdk.wireAppLayout(
        b,
        resolved_target,
        optimize,
        app_layout,
        dvui_mod,
        app_module,
        core_module,
        sdk_module,
        exe.root_module,
    );
    if (app_layout_start) |path| {
        exe.root_module.addAnonymousImport("app_layout_start", .{ .root_source_file = path });
    }

    var dylibs: std.ArrayList(Dylib) = .empty;
    const workbench_dylib: ?*std.Build.Step.Compile = if (dynamic_plugins and
        resolved_target.result.cpu.arch != .wasm32)
    blk: {
        break :blk workbench_plugin.addDylib(b, resolved_target, optimize, .{
            .dvui = dvui_proxy_mod,
            .core = core_proxy_module,
            .sdk = sdk_proxy_module,
            .proxy_bridge = proxy_bridge_plugin_mod,
            .icons = icons_module,
            .backend = null,
        }, workbench_opts);
    } else null;

    const text_dylib: ?*std.Build.Step.Compile = if (dynamic_plugins and resolved_target.result.cpu.arch != .wasm32 and
        plugins.linksFizzys(app_plugins, "text"))
    blk: {
        break :blk text_plugin.addDylib(b, resolved_target, optimize, .{
            .dvui = dvui_proxy_mod,
            .core = core_proxy_module,
            .sdk = sdk_proxy_module,
            .proxy_bridge = proxy_bridge_plugin_mod,
            .icons = icons_module,
        });
    } else null;

    const markdown_dylib: ?*std.Build.Step.Compile = if (dynamic_plugins and !resolved_target.result.abi.isAndroid() and
        resolved_target.result.cpu.arch != .wasm32 and
        plugins.linksFizzys(app_plugins, "markdown"))
    blk: {
        break :blk markdown_plugin.addDylib(b, resolved_target, optimize, .{
            .dvui = dvui_proxy_mod,
            .core = core_proxy_module,
            .sdk = sdk_proxy_module,
            .proxy_bridge = proxy_bridge_plugin_mod,
        });
    } else null;

    const image_dylib: ?*std.Build.Step.Compile = if (dynamic_plugins and resolved_target.result.cpu.arch != .wasm32 and
        plugins.linksFizzys(app_plugins, "image"))
    blk: {
        break :blk image_plugin.addDylib(b, resolved_target, optimize, .{
            .dvui = dvui_proxy_mod,
            .core = core_proxy_module,
            .sdk = sdk_proxy_module,
            .icons = icons_module,
            .proxy_bridge = proxy_bridge_plugin_mod,
        });
    } else null;

    inline for (.{
        .{ "workbench", workbench_dylib },
        .{ "text", text_dylib },
        .{ "markdown", markdown_dylib },
        .{ "image", image_dylib },
    }) |entry| if (entry[1]) |compile| try dylibs.append(b.allocator, .{ .id = entry[0], .compile = compile });

    if (resolved_target.result.os.tag == .macos) {
        if (sdl_paths) |p| {
            // Non-"native" macOS targets (`-Dtarget=aarch64-macos` on Apple Silicon, etc.) need the
            // same SDK layout for Obj-C sources as for SDL; zig-objc paths do not always reach .m
            // compiles (e.g. Security.framework → <libDER/DERItem.h>).
            exe.root_module.addSystemIncludePath(p.include);
            if (p.framework) |path| exe.root_module.addSystemFrameworkPath(path);
            if (p.lib) |path| exe.root_module.addLibraryPath(path);
        }
        // zig-objc from the backend package's pin, and the platform's Objective-C, which calls back
        // into the platform's Zig and so is linked here, where the executable reaches it.
        if (fizzy_backend.objcModule(
            backendDependency(b),
            backendOptions(resolved_target, optimize, sdl_paths),
        )) |objc| {
            exe.root_module.addImport("objc", objc);
        }
        fizzy_backend.addPlatformObjC(
            backendDependency(b),
            exe.root_module,
            backendOptions(resolved_target, optimize, sdl_paths),
        );
    } else if (resolved_target.result.os.tag == .windows) {
        if (fizzy_backend.win32Module(backendDependency(b))) |win32| {
            exe.root_module.addImport("win32", win32);
            // The updater (`app/update`) calls into Windows too, from the `app` module.
            app_module.addImport("win32", win32);
        }
        exe.root_module.linkSystemLibrary("comctl32", .{});
        // MSVC's C runtime names the POSIX calls `_getcwd`, `_chdir`, …; `oldnames.lib` supplies
        // the plain names, which dvui's tinyfiledialogs and fizzy's own startup use. Zig 0.16
        // linked it for every *-windows-msvc exe; 0.17 does not.
        if (resolved_target.result.abi == .msvc) exe.root_module.linkSystemLibrary("oldnames", .{});

        // Embed the resource script (fizzy's: assets/windows/fizzy.rc -> fizzy.ico) into the
        // exe so Explorer, Taskbar, Alt-Tab and the Velopack-generated Start Menu shortcut all
        // show the right icon without any runtime work. The .ico must be a multi-resolution
        // ICO with 16/32/48/256 px frames (see the README in assets/windows).
        exe.root_module.addWin32ResourceFile(.{ .file = windows_rc });
    }

    // Zig's bundled libc++/libcxxabi cannot compile against MSVC headers
    // (vcruntime_typeinfo.h's ::type_info vs libc++'s own, redefined bad_cast,
    // etc.). We always feed MSVC's own STL via --libc for *-windows-msvc — on a
    // cross host and on a native Windows host using .velopack-msvc alike — so
    // libc++ must be off for the msvc ABI regardless of host.
    const exe_is_windows_msvc = resolved_target.result.os.tag == .windows and
        resolved_target.result.abi == .msvc;
    exe.root_module.link_libcpp = !exe_is_windows_msvc;
    if (velopack_enabled) if (vz) |v| {
        try velopack.linkVelopack(
            b,
            v,
            exe,
            .{ .target = resolved_target, .optimize = optimize, .c_modules = &.{app_module} },
        );
    };

    return .{
        .exe = exe,
        .dylibs = dylibs.items,
        .backend = if (native_backend == .fizzy) native.backend else null,
    };
}
