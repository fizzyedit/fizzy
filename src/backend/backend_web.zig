//! Wasm-target stubs for `backend.zig`'s public surface. Mirrors the native API so
//! `fizzy.backend.X` keeps type-checking on web — call sites that would do something
//! native-only (window decorations, native menus, OS file dialogs) compile to no-ops
//! or browser equivalents (file picker + download).

const std = @import("std");
const dvui = @import("dvui");
const builtin = @import("builtin");
const core = @import("core");
const layout_file = @import("layout_file.zig");
const fizzy = @import("../fizzy.zig");

const WebFileIo = if (builtin.target.cpu.arch == .wasm32)
    @import("../editor/WebFileIo.zig")
else
    struct {};

// The shape of native `platform.dialogs.DialogFileFilter`.
pub const DialogFileFilter = extern struct {
    name: [*:0]const u8,
    pattern: [*:0]const u8,
};

pub const custom_titlebar = false;
pub const titlebar_hit_tested = false;
pub const TitleBarButton = enum { minimize, maximize, close };

/// The web backend allocates nothing on the app's behalf — no native dialogs, no native menu.
/// Accepted and ignored so the startup path is the same on every target.
pub fn setAllocator(_: std.mem.Allocator) void {}

pub const DialogMode = enum { save, open };

pub const DialogDirs = struct {
    ctx: *anyopaque,
    initial: *const fn (ctx: *anyopaque, mode: DialogMode) ?[]const u8,
    remember: *const fn (ctx: *anyopaque, mode: DialogMode, dir: []const u8) void,
};

/// The browser's file picker starts wherever the browser decides; there is no directory to
/// suggest and none to remember. Accepted and ignored so the startup path is the same on every
/// target.
pub fn setDialogDirs(_: DialogDirs) void {}

pub fn resetTitleBarHints() void {}

pub fn setTitleBarStrip(_: f32, _: i32) void {}

pub fn pushTitleBarInteractiveRect(_: dvui.Rect.Physical) void {}

pub fn setTitleBarCaptionButtonRect(_: TitleBarButton, _: dvui.Rect.Physical) void {}

pub fn performTitleBarButton(_: *dvui.Window, _: TitleBarButton) void {}

pub fn frameInsets(_: *dvui.Window) dvui.Rect {
    return .{};
}

pub fn blurBehind(_: *dvui.Window, _: ?f32) bool {
    return false;
}

pub fn getHoveredTitleBarButton() ?TitleBarButton {
    return null;
}

pub fn isMaximized(_: *dvui.Window) bool {
    return true;
}

pub fn coversDesktop(_: *dvui.Window) bool {
    return true;
}

pub fn enteringSpace(_: *dvui.Window) bool {
    return false;
}

pub fn spaceFullness(_: *dvui.Window) ?f32 {
    return null;
}

pub fn setWindowStyle(_: *dvui.Window) void {}

/// Symmetric with the native API: a browser tab cannot take focus for itself, and the OAuth
/// popup already returns to the page that opened it.
pub fn raiseWindow() void {}

/// The page's `keydown` check (`web/fizzy.js`): it writes `KeyboardEvent.key` here, then asks
/// `FizzyWebKeyBound` whether the app binds it — see `Keybinds.webKeyBound`.
export fn FizzyWebKeyBuffer() [*]u8 {
    return &fizzy.Editor.Keybinds.web_key_buf;
}

export fn FizzyWebKeyBound(key_len: usize, mods: u32) bool {
    return fizzy.Editor.Keybinds.webKeyBound(key_len, mods);
}

/// The page's own functions. Only a wasm build has a page; the integration tests compile this
/// backend natively.
const page = if (builtin.target.cpu.arch == .wasm32) struct {
    extern "fizzy" fn fizzy_web_toggle_fullscreen() void;
    extern "fizzy" fn fizzy_web_fullscreen_supported() bool;
} else struct {
    fn fizzy_web_toggle_fullscreen() void {}
    fn fizzy_web_fullscreen_supported() bool {
        return true;
    }
};

/// The page's Fullscreen API (`web/fizzy.js`), which also takes the keyboard lock so the
/// shortcuts a browser keeps for itself (⌘W, ⌘T, Ctrl+Tab) reach the app while full screen.
/// Runs a frame after the key press or click that asked for it, which is inside the browser's
/// user-activation window.
pub fn toggleFullscreen() void {
    page.fizzy_web_toggle_fullscreen();
}

/// False where the browser has no Fullscreen API for a page (Safari on iPhone), so the command
/// that asks for it can stand down instead of doing nothing.
pub const fullscreenSupported = page.fizzy_web_fullscreen_supported;

/// Symmetric with the native API: no window state to restore on web.
pub fn restoreWindowState(_: *dvui.Window) void {}

/// Symmetric with the native API: the web canvas is always visible.
pub fn showWindow(_: *dvui.Window) void {}
pub fn showWindowUndrawn(_: *dvui.Window) void {}
pub fn revealWindow(_: *dvui.Window) void {}

/// Symmetric with the native API: no window geometry to persist on web.
pub fn saveWindowGeometry(_: *dvui.Window) void {}

/// `layout.zon` lives in `localStorage` on the web, through `core.fs` — the same file code as
/// the desktop (`layout_file.zig`).
pub const SavedRegion = layout_file.SavedRegion;
pub const SavedShows = layout_file.SavedShows;
pub const saveRegions = layout_file.saveRegions;
pub const loadRegions = layout_file.loadRegions;
pub const freeRegions = layout_file.freeRegions;
pub const saveTree = layout_file.saveTree;
pub const loadTree = layout_file.loadTree;
pub const resetShape = layout_file.resetShape;

/// Symmetric with the native API: no AppKit pump on web.
pub fn macosLaunchComplete() void {}

/// Symmetric with the native API: a page has one canvas, so a float never leaves it.
pub const viewports = @import("viewports_none");

pub const WindowGlassLook = viewports.WindowGlassLook;

pub fn windowMaterialBase(_: *dvui.Window, _: dvui.Color, _: f32, _: WindowGlassLook) ?dvui.Color {
    return null;
}

pub fn titlebarStripHeight(_: *dvui.Window) f32 {
    return 0;
}

pub fn setTitlebarColor(_: *dvui.Window, _: dvui.Color) void {}

pub fn setAppMetadata(_: [*:0]const u8, _: [*:0]const u8, _: [*:0]const u8) void {}

pub fn setupMacOSMenuBar() void {}
pub fn teardownMacOSMenuBar() void {}

// Browser trackpad pinch arrives as a `wheel` event with `ctrlKey=true` (synthesized by every
// modern browser). The bootstrap JS in `web/fizzy.js` intercepts those events in the
// capture phase, prevents the browser's default page-zoom, and forwards the magnification
// delta into the wasm export below. Same accumulator pattern as the macOS native trackpad
// monitor — the canvas widget drains via `takeTrackpadPinchRatio` once per frame.
var pending_pinch_ratio: f32 = 1.0;

/// Called from `web/fizzy.js` via `app.instance.exports.FizzyWebTrackpadMagnification`
/// for every pinch wheel event. `delta` is a small relative magnification (positive = zoom in)
/// derived from `-ev.deltaY` scaled to match macOS NSEvent magnification magnitudes.
export fn FizzyWebTrackpadMagnification(delta: f32) void {
    if (delta == 0.0) return;
    pending_pinch_ratio *= (1.0 + delta);
}

/// Called by the page (through the worker) on load, resize and rotation: whether the primary
/// pointer is a finger with no hover, and the screen in CSS px. `core.platform.formFactor()`
/// is the answer; the page never sniffs the user agent. `override` is the visit's `?form=`
/// (`form_factor.overrideFromCode`; -1 for none). Returns the form factor chosen, as its
/// `FormFactor` number, for the page's console readout.
export fn FizzyWebSetFormFactor(coarse: bool, w_css: f32, h_css: f32, override: i32) u8 {
    const platform = fizzy.core.platform;
    platform.cached_form_factor = platform.form_factor.classify(coarse, w_css, h_css);
    platform.cached_form_override = platform.form_factor.overrideFromCode(override);
    return @backingInt(platform.formFactor());
}

/// Called by the page (through the worker) when the on-screen keyboard opens, moves or closes:
/// how far it covers the bottom of the page, in points. The canvas is not resized for it.
export fn FizzyWebSetKeyboardInset(bottom: f32) void {
    fizzy.core.platform.keyboard_inset = bottom;
}

/// Called by the page (through the worker) at start, resize and rotation with
/// `Date.getTimezoneOffset()`; an out-of-range value leaves `core.platform.utcOffset()` as it was.
export fn FizzyWebSetUtcOffset(js_minutes: i32) void {
    const platform = fizzy.core.platform;
    platform.cached_utc_offset_s = platform.utc_offset.fromJsMinutes(js_minutes) orelse return;
}

/// Symmetric with the native API: the page reports its offset itself (`FizzyWebSetUtcOffset`).
pub fn pollUtcOffset() void {}

/// Symmetric with the native API: the page reports its keyboard itself
/// (`FizzyWebSetKeyboardInset`), so nothing is polled.
pub fn pollSoftKeyboard(_: *dvui.Window) void {}

/// Symmetric with the native API: the page's hidden field is the keyboard's, and it follows the
/// field's text itself (`field_edit`), so nothing is reset.
pub fn pollImeReset(_: *dvui.Window) void {}

/// Symmetric with the native API: nothing to install on web because the JS bootstrap wires
/// the wheel listener at page load.
pub fn installTrackpadGestureMonitor() void {}

/// Symmetric with the native API.
pub fn isFullscreenChromeHidden(win: *dvui.Window) bool {
    return isMaximized(win);
}

/// Drain and reset the accumulated trackpad pinch ratio. Matches the native API so the canvas
/// widget can call it unconditionally without per-platform branching.
pub fn takeTrackpadPinchRatio() f32 {
    const prev = pending_pinch_ratio;
    pending_pinch_ratio = 1.0;
    return prev;
}

/// Mirrors the native signature: a tag into `menu_model.flat_commands`. No native menu bar
/// on web, so nothing is ever pending.
pub const NativeMenuAction = struct { index: usize, from_key: bool };
pub fn pollPendingNativeMenuAction() ?NativeMenuAction {
    return null;
}

pub fn pollPendingGenericNativeMenuAction() ?usize {
    return null;
}

/// No app menu on web, so there is never a pending About click.
pub fn pollPendingAbout() bool {
    return false;
}

/// No native Recent Folders submenu on web — the dvui menu handles the list directly.
pub fn pollPendingRecentFolder() ?usize {
    return null;
}

/// Chords live entirely in the keymap on web; there are no native menu items to stamp.
pub fn setNativeMenuShortcut(_: usize, _: ?[]const u8, _: c_ulong) void {}

pub fn setDynamicNativeMenuShortcut(_: usize, _: ?[]const u8, _: c_ulong) void {}

pub const modifier_command: c_ulong = 0;
pub const modifier_shift: c_ulong = 0;
pub const modifier_option: c_ulong = 0;
pub const modifier_control: c_ulong = 0;

/// Web's dialog callbacks run synchronously within the frame already (`WebSaveAs.callAfter`), so
/// there's nothing to drain here. Kept symmetric with the native backend's deferred-dispatch
/// queue (see `backend_native.pollPendingDialogResult`) so `Editor.tick` can call it
/// unconditionally.
pub const PendingDialogResult = struct {
    callback: *const fn (?[][:0]const u8) void,
    files: ?[][:0]const u8,
};
pub fn pollPendingDialogResult() ?PendingDialogResult {
    return null;
}

/// Symmetric with the native API: no native menu bar on web (the in-app dvui bar draws
/// `host.menus`/`host.menu_sections` directly, same as non-macOS native).
pub fn rebuildDynamicNativeMenus() void {}

/// The dvui menu re-reads the recents list every frame, so there is no retained
/// native submenu to rebuild here (see `backend_native.rebuildNativeRecentFolders`).
pub fn rebuildNativeRecentFolders() void {}

pub fn showSaveFileDialog(
    cb: *const fn (?[][:0]const u8) void,
    filters: []const DialogFileFilter,
    default_filename: []const u8,
    default_folder: ?[]const u8,
) void {
    if (comptime builtin.target.cpu.arch == .wasm32) {
        WebFileIo.showSaveFileDialog(cb, filters, default_filename, default_folder);
    }
}

pub fn showOpenFileDialog(
    cb: *const fn (?[][:0]const u8) void,
    filters: []const DialogFileFilter,
    default_filename: []const u8,
    default_folder: ?[]const u8,
) void {
    if (comptime builtin.target.cpu.arch == .wasm32) {
        WebFileIo.showOpenFileDialog(cb, filters, default_filename, default_folder);
    }
}

pub fn showOpenFolderDialog(
    _: *const fn (?[][:0]const u8) void,
    _: ?[]const u8,
) void {
    if (comptime builtin.target.cpu.arch == .wasm32) {
        const Dialogs = @import("../editor/dialogs/Dialogs.zig");
        Dialogs.WebFolderUnavailable.request();
    }
}

pub fn installFileOpenEventHandling(_: *dvui.Window) void {}

/// Called from `Editor.tick` on wasm to consume file-picker uploads.
pub fn pollWebFileIo(editor: *anyopaque) void {
    if (comptime builtin.target.cpu.arch == .wasm32) {
        WebFileIo.pollOpenPicker(@ptrCast(@alignCast(editor)));
    }
}
