//! Fizzy's own use of its window: the platform pieces any app gets (the backend package's
//! `platform` — dialogs, files from the OS, gestures, chrome, geometry, the window monitor,
//! the menu bar) with
//! fizzy's policy over them — where dialogs start, where geometry is kept (`layout.zon`), how high
//! the titlebar strip is, what its menus hold and when their items are enabled. The web build has
//! the same surface in `backend_web.zig`.
const fizzy = @import("../fizzy.zig");

const std = @import("std");
const builtin = @import("builtin");
const dvui = @import("dvui");
const layout_file = @import("layout_file.zig");
const singleton = @import("app").single_instance;
const Constants = @import("../editor/Constants.zig");
const KeybindSettings = @import("../editor/KeybindSettings.zig");
const menu_model = @import("../editor/menu_model.zig");
const AppInfo = @import("app").AppInfo;

/// The window and platform pieces any app on these backends gets (the backend package's
/// `platform`): dialogs, files from the OS, gestures, the window's chrome and state,
/// Windows' title bar. What
/// follows them here is fizzy's own use of them.
const platform = @import("platform");

pub const setAllocator = platform.dialogs.setAllocator;
pub const DialogDirs = platform.dialogs.DialogDirs;
pub const DialogMode = platform.dialogs.DialogMode;
pub const setDialogDirs = platform.dialogs.setDialogDirs;
pub const DialogFileFilter = platform.dialogs.DialogFileFilter;
pub const showSaveFileDialog = platform.dialogs.showSaveFileDialog;
pub const showOpenFileDialog = platform.dialogs.showOpenFileDialog;
pub const showOpenFolderDialog = platform.dialogs.showOpenFolderDialog;
pub const pollPendingDialogResult = platform.dialogs.pollPendingDialogResult;
fn alloc() std.mem.Allocator {
    return platform.dialogs.allocator();
}

pub const installTrackpadGestureMonitor = platform.gestures.installTrackpadGestureMonitor;
pub const takeTrackpadPinchRatio = platform.gestures.takeTrackpadPinchRatio;

pub const isMaximized = platform.window.isMaximized;
pub const coversDesktop = platform.window.coversDesktop;
pub const enteringSpace = platform.window.enteringSpace;
pub const spaceFullness = platform.window.spaceFullness;
pub const isFullscreenChromeHidden = platform.window.isFullscreenChromeHidden;
pub const setWindowStyle = platform.window.setStyle;
pub const setTitlebarColor = platform.window.setBackground;
pub const raiseWindow = platform.window.raise;
pub const toggleFullscreen = platform.window.toggleFullscreen;

/// Every desktop window can; only a browser page may not (`backend_web.zig`).
pub fn fullscreenSupported() bool {
    return true;
}

/// Whether fizzy draws its own title bar here (Windows, Linux): widgets in its strip register
/// as interactive so the strip's drag does not take their clicks.
pub const custom_titlebar = platform.titlebar.active;
/// Whether the OS asks fizzy's title-bar hints where a press goes (`custom_titlebar`, and macOS).
pub const titlebar_hit_tested = platform.titlebar.hit_tested;
pub const TitleBarButton = platform.titlebar.TitleBarButton;
pub const resetTitleBarHints = platform.titlebar.resetTitleBarHints;
pub const setTitleBarStrip = platform.titlebar.setTitleBarStrip;
pub fn pushTitleBarInteractiveRect(r: dvui.Rect.Physical) void {
    platform.titlebar.pushTitleBarInteractiveRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h });
}
pub fn setTitleBarCaptionButtonRect(button: TitleBarButton, r: dvui.Rect.Physical) void {
    platform.titlebar.setTitleBarCaptionButtonRect(button, .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h });
}
pub const getHoveredTitleBarButton = platform.titlebar.getHoveredTitleBarButton;
pub const performTitleBarButton = platform.window.performTitleBarButton;

/// Linux: before the window is made, the app draws its own decorations and a drop shadow in
/// `insets` round the frame (`platform.linux_titlebar.useClientDecorations`). A no-op elsewhere.
pub const useClientDecorations = platform.linux_titlebar.useClientDecorations;
pub const ClientDecorationInsets = platform.linux_titlebar.Insets;

/// The margin round the window's frame for its shadow, in effect now (natural units: x left,
/// y top, w right, h bottom); zero but on Linux while the window floats.
pub fn frameInsets(win: *dvui.Window) dvui.Rect {
    const in = platform.linux_titlebar.frameInsets(win.backend.impl.window);
    return .{ .x = in.left, .y = in.top, .w = in.right, .h = in.bottom };
}
/// Passes a focused field's request (`core.platform.requestImeReset`) to the on-screen keyboard,
/// once a frame on the UI thread, and clears it. Only Android's keyboard is told
/// (`SDLBackend.imeReset`); dvui's stock backend has no keyboard to tell.
pub fn pollImeReset(win: *dvui.Window) void {
    const core_platform = fizzy.core.platform;
    if (!core_platform.ime_reset) return;
    core_platform.ime_reset = false;
    if (comptime !@import("native_backend").fizzy) return;
    win.backend.impl.imeReset(core_platform.ime_reset_buf[0..core_platform.ime_reset_len]);
}

/// Writes `core.platform.soft_keyboard` from the backend, once a frame on the UI thread, and logs
/// a change when the backend logs events. Stays false with dvui's stock backend, which cannot say.
/// On Android it also writes `core.platform.keyboard_inset`, how far the keyboard covers the
/// window in points (the window keeps its size under it), and `core.platform.safe_insets`, the
/// display cutout while full screen, each logged the same way.
pub fn pollSoftKeyboard(win: *dvui.Window) void {
    if (comptime !@import("native_backend").fizzy) return;
    const shown = win.backend.impl.screenKeyboardShown();
    if (shown != fizzy.core.platform.soft_keyboard and win.backend.impl.log_events) {
        std.log.debug("soft_keyboard {}", .{shown});
    }
    fizzy.core.platform.soft_keyboard = shown;
    if (comptime builtin.target.abi.isAndroid()) {
        const inset = win.backend.impl.keyboardInset();
        if (inset != fizzy.core.platform.keyboard_inset and win.backend.impl.log_events) {
            std.log.debug("keyboard_inset {d}", .{inset});
        }
        fizzy.core.platform.keyboard_inset = inset;
        const s = win.backend.impl.safeInsets();
        const safe: fizzy.core.platform.SafeInsets = .{ .top = s.top, .left = s.left, .right = s.right, .bottom = s.bottom };
        if (!std.meta.eql(safe, fizzy.core.platform.safe_insets) and win.backend.impl.log_events) {
            std.log.debug("safe_insets {any}", .{safe});
        }
        fizzy.core.platform.safe_insets = safe;
    }
}

/// Writes `core.platform.cached_utc_offset_s` from SDL's local time, at most once a minute, so a
/// DST change or a moved laptop shows without a restart (SDL has no time-changed event).
pub fn pollUtcOffset() void {
    const c = @import("backend").c;
    const S = struct {
        var last: ?c.SDL_Time = null;
    };
    var now: c.SDL_Time = undefined;
    if (!c.SDL_GetCurrentTime(&now)) return;
    if (S.last) |last| if (@abs(now - last) < 60 * std.time.ns_per_s) return;
    S.last = now;
    var dt: c.SDL_DateTime = undefined;
    if (!c.SDL_TimeToDateTime(now, &dt, true)) return;
    fizzy.core.platform.cached_utc_offset_s = dt.utc_offset;
}

/// Linux: the desktop's blur behind the window's frame this frame — inside its shadow's margin,
/// its corners rounded by `radius` points — or none (null). Whether the compositor blurs behind
/// windows at all (`platform.linux_titlebar.blurBehind`); false elsewhere.
pub fn blurBehind(win: *dvui.Window, radius: ?f32) bool {
    return platform.linux_titlebar.blurBehind(win.backend.impl.window, radius);
}
const getWin32Hwnd = platform.win32_titlebar.getWin32Hwnd;

/// Files the OS asks fizzy to open while it runs go to the single-instance queue, which opens
/// them on the next frame (`platform.open_events`).
pub fn installFileOpenEventHandling(win: *dvui.Window) void {
    platform.open_events.install(win, singleton.queuePath);
}

// AppKit geometry types for NSView frame/bounds (same layout as Foundation).
pub const SavedRegion = layout_file.SavedRegion;
pub const SavedShows = layout_file.SavedShows;
pub const saveRegions = layout_file.saveRegions;
pub const loadRegions = layout_file.loadRegions;
pub const freeRegions = layout_file.freeRegions;
pub const saveTree = layout_file.saveTree;
pub const loadTree = layout_file.loadTree;
pub const resetShape = layout_file.resetShape;
const loadWindowFile = layout_file.loadWindowFile;
const writeWindowFile = layout_file.writeWindowFile;

/// Reveal the window after chrome + geometry are settled (it is created hidden): maximized when it
/// was left that way (Windows).
pub fn showWindow(win: *dvui.Window) void {
    platform.window.show(win, platform.geometry.restoredMaximized());
}

/// Show the window unseen, to draw its first frame before it is seen (`revealWindow`).
pub fn showWindowUndrawn(win: *dvui.Window) void {
    platform.window.showUndrawn(win, platform.geometry.restoredMaximized());
}

/// Its first frame is on screen: let it be seen.
pub const revealWindow = platform.window.reveal;

/// Style the window (macOS: frame == content first), put it back where it was left
/// (`platform.geometry`, kept in fizzy's `layout.zon`), and follow it through Spaces, zooms and
/// live resizes (`platform.macos_monitor`). Called from `AppInit` while the window is still hidden:
/// the frame is restored on top of the chrome, so the chrome's own resizing cannot move it.
pub fn restoreWindowState(win: *dvui.Window) void {
    platform.window.attach(win);
    if (comptime builtin.target.os.tag == .macos) setWindowStyle(win);
    if (win.backend.impl.init_opts_save) |opts| if (opts.pref_path) |dir| {
        layout_store_dir = dir;
        platform.geometry.setStore(.{ .load = layoutStoreLoad, .save = layoutStoreSave });
    };
    platform.geometry.restore(win);
    platform.macos_monitor.install(win, false);
}

/// Keep where the window is for the next launch. Call at shutdown (AppDeinit).
pub fn saveWindowGeometry(win: *dvui.Window) void {
    platform.geometry.save(win);
}

/// Called at the end of AppInit: the monitor may drive frames through window animations now.
pub const macosLaunchComplete = platform.macos_monitor.launchComplete;

/// A window's Liquid Glass this frame (`windowGlass`, `viewports.windowGlass`).
pub const WindowGlassLook = platform.window.WindowGlassLook;

/// The main window's colour over what it is made of this frame, where the backend dresses its
/// material (macOS, fizzy's own backend: `SDLBackend.dressWindows`): handed the window's colour and
/// its opacity as drawn, the colour the frame draws under everything (`SDLBackend.materialBase`) —
/// clear on Liquid Glass, whose colour is the glass's. On dvui's own SDL3 backend, which dresses
/// nothing (`platform.window.setBackground` installs the glass or vibrancy there): the glass's look
/// this frame (`look`), and clear where it has it. Null where the app draws its own base
/// (`Editor.windowBase`).
pub fn windowMaterialBase(win: *dvui.Window, fill: dvui.Color, opacity: f32, look: WindowGlassLook) ?dvui.Color {
    if (comptime builtin.target.os.tag != .macos) return null;
    if (comptime !@hasDecl(dvui.backend, "setWindowLook")) {
        if (platform.window.liquidGlassLook(win.backend.impl.window, look.native())) {
            return dvui.Color{ .r = 0, .g = 0, .b = 0, .a = 0 };
        }
        return null;
    }
    dvui.backend.setWindowLook(fill, opacity);
    return dvui.backend.materialBase(win.backend.impl.effectiveMaterial(), fill);
}

/// OS windows besides the main one, each showing a part of the one frame — a float popped out
/// (`plans/POPOUT_WINDOWS_PLAN.md`): the backend package's, for any dvui app on it. On dvui's own
/// SDL3 backend (`-Dnative-backend=sdl3`) there are none, as on the web, and floats stay in.
/// Chosen by the backend the build linked, not by looking for the declaration: a `viewports` the
/// backend stops exporting fails the build here instead of quietly keeping every float in.
pub const viewports = if (@import("native_backend").fizzy) @import("backend").viewports else @import("viewports_none");

/// Fizzy keeps the window's geometry in `layout.zon`, beside its regions — one file for where the
/// window and everything in it were left, and the file it has always kept the frame in.
var layout_store_dir: []const u8 = "";

fn layoutStoreLoad(_: ?*anyopaque) ?platform.geometry.Geometry {
    const gpa = std.heap.page_allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const f = loadWindowFile(gpa, arena.allocator(), layout_store_dir);
    if (f.w < 1 or f.h < 1) return null;
    return .{ .x = f.x, .y = f.y, .w = f.w, .h = f.h, .state = if (f.maximized) .maximized else .normal };
}

fn layoutStoreSave(_: ?*anyopaque, g: platform.geometry.Geometry) void {
    // Read-modify-write: the regions and tree on disk stay as they are.
    const gpa = std.heap.page_allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var f = loadWindowFile(gpa, arena.allocator(), layout_store_dir);
    f.x = g.x;
    f.y = g.y;
    f.w = g.w;
    f.h = g.h;
    f.maximized = g.state == .maximized;
    writeWindowFile(layout_store_dir, f);
}

/// Height of the top strip that keeps editor content clear of the traffic lights: collapsed in a
/// fullscreen Space, back early as the window leaves one so the traffic lights never overlap a
/// pane mid-transition; a zoom without a Space keeps the full strip. Fizzy's titlebar heights
/// over the window's state (`platform.macos_monitor.titlebarState`).
pub fn titlebarStripHeight(win: *dvui.Window) f32 {
    return platform.macos_monitor.titlebarStrip(
        win.backend.impl.window,
        Constants.titlebar_height,
        Constants.titlebar_top_buffer,
    );
}

// ---- The native menu bar: fizzy's menus (`menu_model`) on the platform's (`platform.menu`) ----

pub const modifier_command = platform.menu.modifier_command;
pub const modifier_shift = platform.menu.modifier_shift;
pub const modifier_option = platform.menu.modifier_option;
pub const modifier_control = platform.menu.modifier_control;

/// A native menu item the user activated: its index among `menu_model`'s commands. `from_key`
/// means a ⌘-key equivalent, not a click: AppKit runs the menu action *and* passes the keystroke
/// on to SDL, so the key event is still on its way to whatever widget has focus — a command that
/// would otherwise synthesize one (paste into a text field) must not.
pub const NativeMenuAction = struct {
    index: usize,
    from_key: bool,
};

/// `menu_model.menu_bar` as the platform's menus: the same tree `Menu.zig` draws. Each command's
/// tag is its depth-first index among command items, which resolves back to a command id.
/// Recent Folders is a list the app fills as recents change; open actions and plugin sections
/// are the in-app bar's (natively a plugin's items come in as extras, `rebuildDynamicNativeMenus`).
const native_menus: []const platform.menu.Menu = blk: {
    @setEvalBranchQuota(20_000);
    var menus: [menu_model.menu_bar.len]platform.menu.Menu = undefined;
    var tag: u32 = 0;
    for (&menu_model.menu_bar, 0..) |*sub, i| {
        var entries: [sub.items.len]platform.menu.Entry = undefined;
        var n: usize = 0;
        for (sub.items) |item| switch (item) {
            .separator => {
                entries[n] = .separator;
                n += 1;
            },
            .command => |cmd| {
                entries[n] = .{
                    .command = .{ .title = cmd.title.resolveStatic(), .tag = tag, .symbol = cmd.sf_symbol },
                };
                n += 1;
                tag += 1;
            },
            .recent_folders => {
                entries[n] = .{ .list = .{ .title = "Recent Folders" } };
                n += 1;
            },
            .open_actions, .plugin_section, .submenu => {},
        };
        const done = entries[0..n].*;
        menus[i] = .{
            .id = sub.id,
            .aliases = sub.aliases,
            .title = sub.title,
            .entries = &done,
            .help = sub == menu_model.help,
        };
    }
    const done = menus;
    break :blk &done;
};

/// Build the macOS menu bar from `menu_model`. Once; safe to call again.
pub fn setupMacOSMenuBar() void {
    if (builtin.target.os.tag != .macos) return;
    platform.menu.install(native_menus, .{
        .enabled = menuEnabled,
        .title = menuTitle,
        .input_blocked = menuInputBlocked,
    }, AppInfo.about_title_z);
    // Plugin items already registered (built-in static plugins register in `postInit`, before
    // this), the recents, and the chords: the items are built with none, and the keymap may
    // have stamped them before they existed.
    rebuildDynamicNativeMenus();
    rebuildNativeRecentFolders();
    fizzy.Editor.Keybinds.syncNativeMenuShortcuts(fizzy.editor());
}

/// Let go of the menu bar before the editor its hooks read is freed. No-op off macOS.
pub fn teardownMacOSMenuBar() void {
    if (builtin.target.os.tag != .macos) return;
    platform.menu.deinit();
}

/// True while keys must not act at all: capturing a chord in the Keyboard Shortcuts settings.
fn menuInputBlocked(_: ?*anyopaque) bool {
    return KeybindSettings.isRecording();
}

/// Whether a menu item can be chosen now — the same greying the in-app bar (`Menu.zig`) does.
/// Everything it reads is plain `Host`/`Editor` state, safe outside a frame.
fn menuEnabled(_: ?*anyopaque, ref: platform.menu.Ref) bool {
    if (KeybindSettings.isRecording()) return false;
    switch (ref.section) {
        .bar => {
            const item = menu_model.byTag(ref.tag) orelse return true;
            // Copy/Paste stay enabled even when the active document can't do them: a disabled
            // NSMenuItem does not perform its key equivalent, and on macOS that is the only way
            // the chord reaches the app at all, including focused widgets that handle it.
            if (item.native_always_enabled) return true;
            // A `visible` item that isn't is shown greyed rather than removed: rebuilding the
            // retained NSMenu on every state change isn't worth it for the same information.
            if (item.visible) |f| if (!f(fizzy.editor())) return false;
            const enabled = item.enabled orelse return fizzy.editor().app.host.commandEnabled(item.id);
            return enabled(fizzy.editor());
        },
        // A plugin's item is its command's, on both bars; no command is always enabled.
        .extra => {
            const items = fizzy.editor().app.host.native_menu_items.items;
            if (ref.tag >= items.len) return true;
            const cmd = items[ref.tag].command orelse return true;
            return fizzy.editor().app.host.commandEnabled(cmd);
        },
        .list => return true,
    }
}

/// A model item's label now, for one that follows the app ("Show Explorer" / "Hide Explorer").
fn menuTitle(_: ?*anyopaque, ref: platform.menu.Ref) ?[*:0]const u8 {
    if (ref.section != .bar) return null;
    const item = menu_model.byTag(ref.tag) orelse return null;
    return switch (item.title) {
        .static => null,
        .dynamic => |f| f(fizzy.editor()).ptr,
    };
}

/// Rebuild every plugin-contributed native menu and item from the host's registry: on every
/// plugin load, unload and hide-toggle. Each item's tag is its index in `host.native_menu_items`.
pub fn rebuildDynamicNativeMenus() void {
    if (builtin.target.os.tag != .macos) return;
    const host = &fizzy.editor().app.host;
    var menus: std.ArrayList(platform.menu.ExtraMenu) = .empty;
    defer menus.deinit(alloc());
    var items: std.ArrayList(platform.menu.ExtraItem) = .empty;
    defer items.deinit(alloc());
    for (host.menus.items) |mc| {
        if (mc.hidden) continue;
        menus.append(alloc(), .{ .id = mc.id, .title = mc.title }) catch {};
    }
    for (host.native_menu_items.items, 0..) |ni, i| {
        if (ni.hidden) continue;
        items.append(alloc(), .{
            .menu_id = ni.parent_menu_id,
            .title = ni.title,
            .symbol = ni.sf_symbol,
            .tag = @intCast(i),
        }) catch {};
    }
    platform.menu.setExtras(menus.items, items.items);
    // The items are built with no key equivalent; this is what puts the keymap's chords on them.
    fizzy.Editor.Keybinds.syncNativeMenuShortcuts(fizzy.editor());
}

/// How many folders the Recent Folders list was last filled with: a choice's position in it,
/// newest first, back to an index into the recents.
var native_recent_count: usize = 0;

/// Fill the Recent Folders submenu from the recents, newest first. AppKit menus are retained
/// state, so this has to run whenever the list changes.
pub fn rebuildNativeRecentFolders() void {
    if (comptime builtin.target.os.tag != .macos) return;
    const folders = fizzy.editor().app.recents.folders.items;
    const titles = alloc().alloc([]const u8, folders.len) catch return;
    defer alloc().free(titles);
    for (folders, 0..) |f, i| titles[folders.len - 1 - i] = f.path;
    native_recent_count = folders.len;
    platform.menu.setList(0, titles);
}

/// Returns and clears a pending Recent Folders choice, as an index into the recents.
pub fn pollPendingRecentFolder() ?usize {
    const a = platform.menu.pollActivation(.list) orelse return null;
    if (a.ref.tag >= native_recent_count) return null;
    return native_recent_count - 1 - a.ref.tag;
}

/// Returns and clears a pending app-menu About click.
pub const pollPendingAbout = platform.menu.pollAbout;

/// Returns and clears a pending native menu action (macOS menu bar). Call once per frame.
pub fn pollPendingNativeMenuAction() ?NativeMenuAction {
    const a = platform.menu.pollActivation(.bar) orelse return null;
    if (a.ref.tag >= menu_model.flat_commands.len) return null;
    return .{ .index = a.ref.tag, .from_key = a.from_key };
}

/// Returns and clears a pending plugin menu item, as its index in `host.native_menu_items`.
pub fn pollPendingGenericNativeMenuAction() ?usize {
    const a = platform.menu.pollActivation(.extra) orelse return null;
    return a.ref.tag;
}

/// Point a menu item at a different chord (`key` lowercase, as AppKit expects; null clears it,
/// right for a chord AppKit can't express).
pub fn setNativeMenuShortcut(tag: usize, key: ?[]const u8, modifier_mask: c_ulong) void {
    platform.menu.setKeyEquivalent(.{ .section = .bar, .tag = @intCast(tag) }, key, modifier_mask);
}

/// `setNativeMenuShortcut` for a plugin's item, keyed by its index in `host.native_menu_items`.
pub fn setDynamicNativeMenuShortcut(index: usize, key: ?[]const u8, modifier_mask: c_ulong) void {
    platform.menu.setKeyEquivalent(.{ .section = .extra, .tag = @intCast(index) }, key, modifier_mask);
}

pub const setAppMetadata = platform.setAppMetadata;
