//! Every demo the app ships with (`Entry.app_demos`), played through fizzy's own stage in the
//! whole editor, as `Entry` brings it up headless. A renamed anchor, a wait that never holds or a
//! document owner whose snapshot does not put it back fails here, before it fails on fizzyed.it.
//!
//! A binary of its own (`zig build test-integration`, "fizzy-demo-tests"): the whole editor
//! leaves module state behind in the plugins it links when it goes down, so a process brings it
//! up once — `tests/integration.zig` already does, for "headless: …".
const std = @import("std");
const dvui = @import("dvui");
const fizzy = @import("fizzy");
const automation = @import("app").automation;
const workbench = @import("workbench");
const sdk = fizzy.sdk;

/// The app's frame as `Entry` runs it: the demo player, the frame target, the editor.
fn headlessFrame() !dvui.App.Result {
    return fizzy.Entry.AppFrame();
}

/// The whole editor over dvui's testing backend, in a profile of its own.
const BundledApp = struct {
    t: dvui.testing,
    tmp: std.testing.TmpDir,
    root_buf: [std.fs.max_path_bytes]u8,
    entry: *fizzy.Entry,
    editor: *fizzy.Editor,

    // The app's own lifetime, whose exit leaks by design (`Editor.unloadPluginLibs`).
    const gpa = std.heap.smp_allocator;

    fn up(self: *BundledApp) !void {
        Watchdog.enter("editor up");
        self.t = try dvui.testing.init(.{ .allocator = gpa, .window_size = .{ .w = 1280, .h = 800 } });
        self.tmp = std.testing.tmpDir(.{});
        const len = try self.tmp.dir.realPath(dvui.io, self.root_buf[0 .. self.root_buf.len - 1]);
        self.root_buf[len] = 0;
        const root = self.root_buf[0..len :0];
        @import("app").profile.root = root;
        self.entry = try gpa.create(fizzy.Entry);
        // The profile as the executable's folder too: no bundled plugin is built as a dylib there,
        // so each registers the copy linked in, whatever a build left beside the checkout.
        self.entry.* = .{ .allocator = gpa, .window = self.t.window, .root_path = root };
        self.editor = try gpa.create(fizzy.Editor);
        fizzy.setInstances(self.entry, self.editor);
        self.editor.* = try fizzy.Editor.init(self.entry);
        workbench.runtime.setWorkbench(&self.editor.workbench);
        try self.editor.postInit();
        try fizzy.Entry.registerAppDemos(self.editor);
        try dvui.testing.settle(headlessFrame);
    }

    /// Quits the way `appQuit` does: after the last frame, with no window current.
    fn down(self: *BundledApp) void {
        Watchdog.enter("editor down");
        const harness_window = dvui.current_window;
        dvui.current_window = null;
        self.editor.deinit() catch {};
        dvui.current_window = harness_window;
        gpa.destroy(self.editor);
        gpa.destroy(self.entry);
        @import("app").profile.root = null;
        self.tmp.cleanup();
        self.t.deinit();
    }
};

/// Ends the test binary, naming the test and phase, after `limit_ms` in one phase: every
/// frame loop here is bounded, so what stalls is a block outside them (a join, an await, a futex)
/// that `zig build test-integration` would otherwise wait on until its runner is killed.
const Watchdog = struct {
    const limit_ms = 180_000;
    const poll_ms = 1000;

    /// Guards `phase_name` and `phase_started`: `enter` writes them on the test thread, `watch` reads
    /// them on the watchdog thread.
    var lock: std.Io.Mutex = .init;
    var phase_name: []const u8 = "setup";
    var phase_started: std.Io.Timestamp = .zero;
    /// Set by `stop` on the test thread to end `watch`; reset after the join so the next test can
    /// `start` again.
    var done: std.Io.Event = .unset;
    /// The watchdog thread: spawned by `start`, joined by `stop`, both on the test thread.
    var thread: ?std.Thread = null;

    fn start() !void {
        enter("setup");
        thread = try std.Thread.spawn(.{}, watch, .{});
    }

    fn stop() void {
        done.set(std.testing.io);
        if (thread) |t| t.join();
        thread = null;
        done.reset();
    }

    /// What the test is doing now; `name` outlives the call.
    fn enter(name: []const u8) void {
        lock.lockUncancelable(std.testing.io);
        defer lock.unlock(std.testing.io);
        phase_name = name;
        phase_started = std.Io.Clock.awake.now(std.testing.io);
    }

    fn watch() void {
        while (true) {
            done.waitTimeout(std.testing.io, .{ .duration = .{ .raw = .fromMilliseconds(poll_ms), .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => {
                    lock.lockUncancelable(std.testing.io);
                    defer lock.unlock(std.testing.io);
                    // Check elapsed time: event waits can wake spuriously, and phase changes
                    // must not buy another whole timeout interval.
                    if (phase_started.untilNow(std.testing.io, .awake).toMilliseconds() >= limit_ms) {
                        std.debug.print("\nfizzy-demo-tests: test '{s}', phase '{s}' has not ended in {d} s: something outside the bounded frame loops is blocked; aborting\n", .{ bundled_test_name, phase_name, limit_ms / 1000 });
                        std.process.abort();
                    }
                    continue;
                },
                // Nothing cancels this thread; a cancellation would mean the test is already ending.
                error.Canceled => {},
            };
            return;
        }
    }
};

/// A moment straight play reached with nothing left due at it, the app idle: what a seek to `now`
/// must land on.
const DemoMoment = struct { now: f64, cursor: usize, print: u64 };

/// The seed the seeks below are drawn with: fixed, so a failure names a moment that fails again.
const bundled_seek_seed: u64 = 0xf122_de40;
const bundled_random_seeks = 16;

test "demo: the rail's Files anchor the scripts spell out is the one fizzy publishes" {
    try std.testing.expectEqualStrings("fizzy.rail:" ++ workbench.view_files, fizzy.Entry.app_demos.anchors.files_icon);
    try std.testing.expectEqualStrings("fizzy.mobile.tab:" ++ workbench.view_files, fizzy.Entry.app_demos.anchors.files_tab);
}

const bundled_test_name = "demo: every bundled demo plays to the end through fizzy's stage, a seek lands on what playing reached, and the person's own folder is theirs again after";

test "demo: every bundled demo plays to the end through fizzy's stage, a seek lands on what playing reached, and the person's own folder is theirs again after" {
    try Watchdog.start();
    defer Watchdog.stop();
    var app: BundledApp = undefined;
    try app.up();
    defer app.down();
    const p = &app.editor.demo.player;
    const gpa = std.testing.allocator;

    // What the person had before the demos: a folder opened from a zip's bytes, as the web's
    // `?open=/site.zip` opens the site. There is no file to open it from again.
    const site = try openZipFromBytes(app.editor, "site.zip", &.{.{ "README.md", "# The site\n" }});
    defer gpa.free(site);
    const docs_before = app.editor.app.open_files.count();
    const active_before = try gpa.dupe(u8, activePath(app.editor));
    defer gpa.free(active_before);
    try std.testing.expectEqualStrings("site.zip", active_before);
    var moments: std.ArrayList(DemoMoment) = .empty;
    defer moments.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(bundled_seek_seed);
    const random = prng.random();

    for (fizzy.Entry.app_demos.entries) |e| {
        Watchdog.enter(e.name);
        try app.editor.demo.play(e.name);

        // A role in an anchor's name is the place of that kind in the layout as it is.
        for (0..5) |_| _ = try dvui.testing.step(headlessFrame);
        const stage = app.editor.demo.player.stage;
        var buf: [192]u8 = undefined;
        try std.testing.expectEqualStrings("region:Main", automation.Input.resolve(stage, fizzy.Entry.app_demos.anchors.documents, &buf));
        try std.testing.expectEqualStrings("region:Sidebar", automation.Input.resolve(stage, "region:role:explorer", &buf));
        try std.testing.expect(automation.Input.tagData(stage, fizzy.Entry.app_demos.anchors.documents) != null);

        // Straight through, on the testing backend's clock (100 ms a step), keeping every moment
        // a seek could be asked to reproduce.
        moments.clearRetainingCapacity();
        var steady: Steady = .{};
        defer steady.deinit(gpa);
        var frames: usize = 0;
        var checked_snapshot_memory = false;
        while (p.state != .ended and frames < 20_000) : (frames += 1) {
            _ = try dvui.testing.step(headlessFrame);
            try steady.frame(gpa, app.editor, e.name);
            if (p.state != .playing or p.seq.cursor == 0) continue;
            if (p.seq.nextAt() <= p.seq.now or !p.stage.idle()) continue;
            // Not mid-drag: a seek there lands with the button held, and one on from it lets go
            // first and replays from the keyframe (`Player.letGo`), which replays a drag cut short
            // no better than it did — a moment the player takes no snapshot at either.
            if (p.input.held.count() > 0) continue;
            if (!checked_snapshot_memory) {
                // The app uses smp_allocator for its lifetime; snapshots must also release every
                // arrangement buffer when captured with an allocator that checks for leaks.
                // The swap is sound only while capture and release keep nothing in editor state
                // past the block; a cache there would outlive this allocator.
                const app_gpa = app.editor.app.gpa;
                app.editor.app.gpa = gpa;
                defer app.editor.app.gpa = app_gpa;
                if (stage.capture()) |snap| {
                    stage.release(snap);
                    checked_snapshot_memory = true;
                }
            }
            try moments.append(gpa, .{ .now = p.seq.now, .cursor = p.seq.cursor, .print = p.stage.fingerprint().? });
        }
        errdefer std.debug.print("demo '{s}': {t} after {d} frames at {d:.0} of {d} ms\n", .{ e.name, p.state, frames, p.seq.now, p.duration() });
        try std.testing.expectEqual(automation.Player.State.ended, p.state);
        try std.testing.expect(p.seq.done());
        try std.testing.expect(checked_snapshot_memory);
        try std.testing.expectEqual(@as(u32, 0), p.timeouts);
        try std.testing.expectEqual(@as(u32, 0), p.mismatches);
        try std.testing.expect(moments.items.len > bundled_random_seeks);
        try steady.landed(e.name);

        // Seeks to random moments, and the first of each chapter, in an order that goes back and
        // forth: from snapshots, from the keyframe, and forward on the tape's own state.
        const tape = p.tape().?;
        // A button aimed at an anchor, never a coordinate (docs/AUTOMATION.md).
        if (tape.firstButtonOffAnchor()) |i| {
            std.log.err("demo '{s}': op {d} presses or releases off an anchor; aim at one (docs/AUTOMATION.md)", .{ tape.name, i });
            return error.ButtonOffAnchor;
        }
        var picks: std.ArrayList(usize) = .empty;
        defer picks.deinit(gpa);
        for (0..bundled_random_seeks) |_| try picks.append(gpa, random.uintLessThan(usize, moments.items.len));
        for (tape.chapters) |c| {
            for (moments.items, 0..) |m, i| if (m.now >= @as(f64, @floatFromInt(c.at))) {
                try picks.insert(gpa, random.uintAtMost(usize, picks.items.len), i);
                break;
            };
        }
        if (std.mem.eql(u8, e.name, "tour")) {
            var explorer_prng: std.Random.DefaultPrng = .init(0x6);
            const explorer_random = explorer_prng.random();
            var explorer_picks: [bundled_random_seeks]usize = undefined;
            for (&explorer_picks) |*pick| pick.* = explorer_random.uintLessThan(usize, moments.items.len);
            try picks.insertSlice(gpa, 0, &explorer_picks);
        }
        var wrong: usize = 0;
        for (picks.items) |i| {
            const want = moments.items[i];
            const from_now = p.seq.now;
            p.seek(want.now);
            var steps: usize = 0;
            while ((p.state == .seeking or !p.stage.idle()) and steps < 400) : (steps += 1) {
                _ = try dvui.testing.step(headlessFrame);
            }
            // A seek back lands from a snapshot whenever its scene has one before the moment,
            // whatever the window was arranged as since: a snapshot holds the layout too. (A
            // snapshot is still refused when a document it held has closed since; no bundled demo
            // closes one mid-scene, and one that does wants a keyframe after the close.)
            if (want.now < from_now and p.seek_stats.restored == null) {
                const kf = tape.keyframeBefore(want.now);
                for (p.snapshots.items) |snap| if (snap.scene == kf and snap.at <= want.now) {
                    std.debug.print("demo '{s}': a seek back from {d:.0} to {d:.0} ms replayed from the keyframe past a snapshot at {d:.0}\n", .{ e.name, from_now, want.now, snap.at });
                    return error.SeekPastSnapshot;
                };
            }
            const got = p.stage.fingerprint().?;
            if (p.state == .paused and p.seq.cursor == want.cursor and got == want.print) continue;
            wrong += 1;
            std.debug.print("demo '{s}': a seek to {d:.0} ms is {t} at op {d}, fingerprint {x}; playing reached op {d}, fingerprint {x}\n", .{ e.name, want.now, p.state, p.seq.cursor, got, want.cursor, want.print });
        }
        try std.testing.expectEqual(@as(usize, 0), wrong);
        // Every snapshot moment a seek replayed through was reached exactly, too.
        try std.testing.expectEqual(@as(u32, 0), p.mismatches);
        try std.testing.expectEqual(@as(u32, 0), p.timeouts);
    }

    Watchdog.enter("demos service");
    // The `demos` service lists them, fizzy's own in its order, with each one's length and chapters.
    const api = app.editor.demos.api;
    const catalog = fizzy.Entry.app_demos;
    try std.testing.expectEqual(catalog.entries.len, api.list().len);
    for (catalog.entries, api.list()) |e, info| {
        try std.testing.expectEqualStrings(e.name, info.name);
        try std.testing.expectEqual(sdk.services.demos.Api.Origin.bundled, info.origin);
        try std.testing.expect(info.ms > 0);
    }

    // A plugin's demo is listed beside them; one reusing a name fizzy has, and a live tape, are not.
    const generation = api.generation();
    const guide = try encodedDemo("guide", true);
    defer gpa.free(guide);
    const live = try encodedDemo("live", false);
    defer gpa.free(live);
    const host = &app.editor.app.host;
    try host.registerDemo(.{ .name = "a-guide", .title = "A guide", .tape = guide });
    try host.registerDemo(.{ .name = "tour", .title = "Not the tour", .tape = guide });
    try host.registerDemo(.{ .name = "a-live-tape", .title = "Live", .tape = live });
    try std.testing.expect(api.generation() != generation);
    const listed = api.list();
    try std.testing.expectEqual(catalog.entries.len + 1, listed.len);
    const added = listed[listed.len - 1];
    try std.testing.expectEqualStrings("a-guide", added.name);
    try std.testing.expectEqualStrings("A guide", added.title);
    try std.testing.expectEqual(sdk.services.demos.Api.Origin.plugin, added.origin);
    try std.testing.expectEqual(@as(usize, 2), added.chapters.len);

    // It plays by name, to its end, named the one playing while it does.
    try std.testing.expectEqual(sdk.services.demos.Api.Play.unknown, api.play("no-such-demo", 0));
    try std.testing.expectEqual(sdk.services.demos.Api.Play.started, api.play("a-guide", 0));
    try std.testing.expectEqualStrings("a-guide", api.current().?);
    var frames: usize = 0;
    while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.ended, p.state);
    try std.testing.expectEqual(@as(u32, 0), p.timeouts);

    // From a chapter, it starts there.
    const second = added.chapters[1].at;
    try std.testing.expectEqual(sdk.services.demos.Api.Play.started, api.play("a-guide", second));
    frames = 0;
    while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expect(p.seq.now >= @as(f64, @floatFromInt(second)));

    Watchdog.enter("window material");
    // The window's material a tape sets is the demo's: a cut and the end give the person theirs.
    const settings = &app.editor.app.settings;
    p.unload();
    try dvui.testing.settle(headlessFrame);
    settings.window_material = .blur;
    const glassy = try materialDemo();
    defer gpa.free(glassy);
    try app.editor.demo.playTape(glassy);
    frames = 0;
    while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(fizzy.core.material.Kind.frost, settings.window_material);
    // Written while the tape has it frosted, the file says what the person chose.
    app.editor.flushSettings();
    {
        const path = try std.fs.path.join(gpa, &.{ app.editor.app.config_folder, "settings.zon" });
        defer gpa.free(path);
        const written = try std.Io.Dir.cwd().readFileAlloc(dvui.io, path, gpa, .limited(1 << 20));
        defer gpa.free(written);
        try std.testing.expect(std.mem.find(u8, written, ".window_material = .blur") != null);
    }
    p.seek(0);
    frames = 0;
    while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(fizzy.core.material.Kind.blur, settings.window_material);
    p.seek(@floatFromInt(p.duration()));
    frames = 0;
    while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(fizzy.core.material.Kind.frost, settings.window_material);
    p.unload();
    try dvui.testing.settle(headlessFrame);
    try std.testing.expectEqual(fizzy.core.material.Kind.blur, settings.window_material);
    settings.window_material = .liquid;

    Watchdog.enter("person's panes");
    // A demo plays among the person's panes: their split and their documents stay where they are
    // through a play, a seek and the end, and the demo's tabs open beside them.
    {
        const wb = &app.editor.workbench;
        p.unload();
        try dvui.testing.settle(headlessFrame);
        // The person's own split first: a file of theirs in a pane of its own beside the zip's.
        const readme = try std.fs.path.join(gpa, &.{ app.root_buf[0 .. std.mem.findScalar(u8, &app.root_buf, 0) orelse 0], "notes.md" });
        defer gpa.free(readme);
        try std.Io.Dir.cwd().writeFile(dvui.io, .{ .sub_path = readme, .data = "# Notes\n" });
        const beside = wb.newGroupingID();
        _ = try app.editor.openFilePath(readme, beside);
        // Loaded off the UI thread: it lands a frame or more on.
        frames = 0;
        while (app.editor.app.host.docFromPath(readme) == null and frames < 200) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try dvui.testing.settle(headlessFrame);
        const zip_pane = (app.editor.app.host.docFromPath("site.zip") orelse return error.TestUnexpectedResult).owner.documentGrouping(app.editor.app.host.docFromPath("site.zip").?);
        try std.testing.expect(zip_pane != beside);
        const panes_before = wb.workspaces.count();
        try std.testing.expectEqual(@as(usize, 2), panes_before);
        const split = try splitDemo();
        defer gpa.free(split);
        try app.editor.demo.playTape(split);
        frames = 0;
        while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(@as(u32, 0), p.timeouts);
        try std.testing.expect(wb.workspaces.count() >= panes_before);
        try std.testing.expect(wb.workspaces.contains(zip_pane) and wb.workspaces.contains(beside));
        p.seek(0);
        frames = 0;
        while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expect(wb.workspaces.contains(zip_pane) and wb.workspaces.contains(beside));
        p.unload();
        try dvui.testing.settle(headlessFrame);
        frames = 0;
        while (app.editor.app.host.docFromPath(readme) == null and frames < 200) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try dvui.testing.settle(headlessFrame);
        // Each document in its own pane, and both panes still there after a rebuild more.
        const back = app.editor.app.host.docFromPath(readme) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(beside, back.owner.documentGrouping(back));
        const zip_back = app.editor.app.host.docFromPath("site.zip") orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(zip_pane, zip_back.owner.documentGrouping(zip_back));
        try dvui.testing.settle(headlessFrame);
        try std.testing.expect(wb.workspaces.contains(zip_pane) and wb.workspaces.contains(beside));
        try app.editor.rawCloseFileID(back.id);
        try dvui.testing.settle(headlessFrame);
    }

    Watchdog.enter("unsaved work");
    // A demo plays on a stage of its own: unsaved work of the person's never stops one, and is
    // there after it exactly as it was — still open, still unsaved, its history and its pane
    // theirs — through a play, a seek back and an end, with settings.zon never written.
    {
        const wb = &app.editor.workbench;
        const draft = try std.fs.path.join(gpa, &.{ app.root_buf[0 .. std.mem.findScalar(u8, &app.root_buf, 0) orelse 0], "draft.md" });
        defer gpa.free(draft);
        try std.Io.Dir.cwd().writeFile(dvui.io, .{ .sub_path = draft, .data = "# Draft\n" });
        _ = try app.editor.openFilePath(draft, wb.currentGroupingID());
        frames = 0;
        while (host.docFromPath(draft) == null and frames < 200) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try dvui.testing.settle(headlessFrame);
        const doc = host.docFromPath(draft) orelse return error.TestUnexpectedResult;
        const write = try gpa.print(".{{ .path = \"{f}\", .text = \"# Draft, not saved\\n\" }}", .{std.zig.fmtString(draft)});
        defer gpa.free(write);
        try std.testing.expect(host.callCommand("text.write", write, host.arena()) == .ok);
        try dvui.testing.settle(headlessFrame);
        try std.testing.expect(doc.owner.isDirty(doc));
        const line_before = doc.owner.historyLine(doc, host.arena()) orelse return error.TestUnexpectedResult;
        const steps_before = line_before.entries.len;
        const at_before = line_before.at;
        const grouping = doc.owner.documentGrouping(doc);
        const panes_before = wb.workspaces.count();
        const docs_open = app.editor.app.open_files.count();
        try std.testing.expectEqual(doc.id, app.editor.activeDoc().?.id);
        app.editor.flushSettings();
        const settings_path = try std.fs.path.join(gpa, &.{ app.editor.app.config_folder, "settings.zon" });
        defer gpa.free(settings_path);
        const settings_before = try std.Io.Dir.cwd().statFile(dvui.io, settings_path, .{});

        try app.editor.demo.playTape(glassy);
        try std.testing.expect(app.editor.demo.active());
        frames = 0;
        while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(automation.Player.State.ended, p.state);
        // The demo's document in front, in the person's pane, the draft still open beside it.
        try std.testing.expect(std.mem.startsWith(u8, activePath(app.editor), "demo://"));
        try std.testing.expect(wb.workspaces.contains(grouping));
        try std.testing.expect(host.docFromPath(draft) != null);
        p.seek(0);
        frames = 0;
        while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        p.seek(@floatFromInt(p.duration()));
        frames = 0;
        while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        p.unload();
        try dvui.testing.settle(headlessFrame);

        // The same document, never closed: unsaved, its text and history as they were, in its pane
        // and in front.
        const back = host.docFromPath(draft) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(doc.id, back.id);
        try std.testing.expect(back.owner.isDirty(back));
        const read_args = try gpa.print(".{{ .path = \"{f}\" }}", .{std.zig.fmtString(draft)});
        defer gpa.free(read_args);
        const out = host.callCommand("text.read", read_args, host.arena()).ok orelse return error.TestUnexpectedResult;
        try std.testing.expect(std.mem.find(u8, out, "# Draft, not saved") != null);
        const line_after = back.owner.historyLine(back, host.arena()) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(steps_before, line_after.entries.len);
        try std.testing.expectEqual(at_before, line_after.at);
        try std.testing.expectEqual(grouping, back.owner.documentGrouping(back));
        try std.testing.expectEqual(panes_before, wb.workspaces.count());
        try std.testing.expectEqual(docs_open, app.editor.app.open_files.count());
        try std.testing.expectEqual(doc.id, app.editor.activeDoc().?.id);
        // Not written while the demo played, nor by its end.
        const settings_after = try std.Io.Dir.cwd().statFile(dvui.io, settings_path, .{});
        try std.testing.expectEqual(settings_before.mtime, settings_after.mtime);
        try std.testing.expectEqual(settings_before.size, settings_after.size);
        try app.editor.rawCloseFileID(back.id);
        try dvui.testing.settle(headlessFrame);
    }

    Watchdog.enter("tour on the person's window");
    // The tour on the person's window: a file they open while it plays is theirs, and the panes
    // the tour splits off are not written to `panes.zon` as theirs and are back as they were when
    // it ends.
    {
        const wb = &app.editor.workbench;
        const later = try std.fs.path.join(gpa, &.{ app.root_buf[0 .. std.mem.findScalar(u8, &app.root_buf, 0) orelse 0], "later.md" });
        defer gpa.free(later);
        try std.Io.Dir.cwd().writeFile(dvui.io, .{ .sub_path = later, .data = "# Later\n" });
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const panes_before = try wb.arrangement(arena.allocator());
        // The person's saved panes, which a split saved during the tour would overwrite.
        const dir = host.pluginInstallDir("workbench") orelse return error.TestUnexpectedResult;
        defer host.allocator.free(dir);
        try std.Io.Dir.cwd().createDirPath(dvui.io, dir);
        const panes_zon = try std.fs.path.join(gpa, &.{ dir, "panes.zon" });
        defer gpa.free(panes_zon);
        try std.Io.Dir.cwd().writeFile(dvui.io, .{ .sub_path = panes_zon, .data = ".{ .persons = true }" });

        // The explorer left open: the person's pane has no room for the tour's drop to split it
        // (`core.placement`), so the drop is left out and the tab is brought forward instead.
        // (The integration test plays the tour with it shut, for the split.)
        try std.testing.expect(!app.editor.explorer.closed);
        try app.editor.demo.play("tour");
        var held = true;
        var split = false;
        var forward = false;
        frames = 0;
        while (p.state != .ended and frames < 5_000) : (frames += 1) {
            _ = try dvui.testing.step(headlessFrame);
            if (frames == 30) _ = try app.editor.openFilePath(later, wb.currentGroupingID());
            if (frames > 5 and p.state == .playing) held = held and wb.panes_held;
            split = split or wb.workspaces.count() > panes_before.groupings.len;
            forward = forward or std.mem.endsWith(u8, activePath(app.editor), "src/main.zig");
        }
        try std.testing.expectEqual(automation.Player.State.ended, p.state);
        try std.testing.expectEqual(@as(u32, 0), p.timeouts);
        try std.testing.expect(held);
        try std.testing.expect(!split);
        try std.testing.expect(forward);
        p.unload();
        try dvui.testing.settle(headlessFrame);

        try std.testing.expect(host.docFromPath(later) != null);
        var saved_panes: [64]u8 = undefined;
        const saved_len = (try std.Io.Dir.cwd().readFile(dvui.io, panes_zon, &saved_panes)).len;
        try std.testing.expectEqualStrings(".{ .persons = true }", saved_panes[0..saved_len]);
        try std.testing.expect(!wb.panes_held and !wb.panes_dirty);
        const panes_after = try wb.arrangement(arena.allocator());
        try std.testing.expectEqual(panes_before.open, panes_after.open);
        try std.testing.expectEqualSlices(u64, panes_before.groupings, panes_after.groupings);
        try std.testing.expectEqualStrings(panes_before.tree, panes_after.tree);
        try app.editor.rawCloseFileID(host.docFromPath(later).?.id);
        try dvui.testing.settle(headlessFrame);
    }

    // A tape loaded some other way is not the one the service started.
    try app.editor.demo.play("markdown");
    try std.testing.expectEqual(@as(?[]const u8, null), api.current());

    p.unload();
    try dvui.testing.settle(headlessFrame);
    try std.testing.expectEqual(@as(?[]const u8, null), api.current());

    try std.testing.expectEqualStrings(site, app.editor.app.folder orelse "");
    try std.testing.expectEqual(docs_before, app.editor.app.open_files.count());
    try std.testing.expect(app.editor.app.host.files.?.isMounted(site));
    try std.testing.expectEqualStrings(active_before, activePath(app.editor));

    // Closing the player keeps the app as it is once the tape has ended or a person has stepped
    // in; only "Revert to before" gives the person's session back.
    {
        const wb = &app.editor.workbench;
        const draft = try std.fs.path.join(gpa, &.{ app.root_buf[0 .. std.mem.findScalar(u8, &app.root_buf, 0) orelse 0], "keep.md" });
        defer gpa.free(draft);
        try std.Io.Dir.cwd().writeFile(dvui.io, .{ .sub_path = draft, .data = "# Keep\n" });
        _ = try app.editor.openFilePath(draft, wb.currentGroupingID());
        frames = 0;
        while (host.docFromPath(draft) == null and frames < 200) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try dvui.testing.settle(headlessFrame);
        const mine = host.docFromPath(draft) orelse return error.TestUnexpectedResult;

        // A tape that ended: stopping leaves its documents and its folder, and the person's own
        // document is among the tabs of the pane it was in all along.
        try app.editor.demo.playTape(glassy);
        frames = 0;
        while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        const demo_active = activePath(app.editor);
        try std.testing.expect(std.mem.startsWith(u8, demo_active, "demo://"));
        const demo_folder = try gpa.dupe(u8, app.editor.app.folder orelse "");
        defer gpa.free(demo_folder);
        p.stop();
        try dvui.testing.settle(headlessFrame);
        try std.testing.expect(!app.editor.demo.active());
        try std.testing.expectEqualStrings(demo_active, activePath(app.editor));
        try std.testing.expectEqualStrings(demo_folder, app.editor.app.folder orelse "");
        const id = try sdk.document.surfaceId(host.arena(), mine.owner.id, mine.owner.documentPath(mine));
        var seated = false;
        for (wb.workspaces.values()) |*ws| seated = seated or ws.hasTab(id);
        try std.testing.expect(seated);

        // What the kept demo left in the layout is not written: no later launch could open it.
        app.editor.app.layout.dirty = true;
        app.editor.flushLayout();
        {
            const path = try std.fs.path.join(gpa, &.{ app.editor.app.config_folder, "layout.zon" });
            defer gpa.free(path);
            const written = try std.Io.Dir.cwd().readFileAlloc(dvui.io, path, gpa, .limited(1 << 20));
            defer gpa.free(written);
            try std.testing.expect(std.mem.find(u8, written, "demo://") == null);
        }

        // A person stepping in, then playing on: a new branch, not a replay over their work, and
        // the history before it still there to seek back into.
        try app.editor.demo.play(fizzy.Entry.app_demos.entries[0].name);
        frames = 0;
        while ((p.state != .playing or p.seq.now < 3000) and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(automation.Player.State.playing, p.state);
        p.pause();
        p.diverged = true;
        const snaps = p.snapshots.items.len;
        p.play();
        try std.testing.expect(p.branched and !p.diverged);
        try std.testing.expectEqual(automation.Player.State.playing, p.state);
        frames = 0;
        while (p.state != .ended and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(snaps, p.snapshots.items.len);
        p.seek(0);
        frames = 0;
        while (p.state == .seeking and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expect(!p.branched);

        // Reverting is the way back to the session set aside.
        p.revert();
        try dvui.testing.settle(headlessFrame);
        try std.testing.expect(!app.editor.demo.active());
        try std.testing.expect(host.docFromPath(draft) != null);
        try std.testing.expect(!std.mem.startsWith(u8, activePath(app.editor), "demo://"));
        try app.editor.rawCloseFileID(host.docFromPath(draft).?.id);
        try dvui.testing.settle(headlessFrame);
    }

    try revertClosesWhatTheTourOpened(&app);
    try revertKeepsAMovedFloat(&app);
    try tourOnARearrangedLayout(&app);
    try tourOnAPhone(&app);
    try tourPlaysOnThroughAnEmptyComposition(&app);

    // Left loaded for `down`, which quits the way `appQuit` does.
    try app.editor.demo.play(fizzy.Entry.app_demos.entries[0].name);
    for (0..5) |_| _ = try dvui.testing.step(headlessFrame);
    try std.testing.expect(app.editor.demo.active());
}

/// A tour played to its end and reverted closes what it opened, and the window is the person's
/// again: here with the explorer shut, a window the recording was not made on.
fn revertClosesWhatTheTourOpened(app: *BundledApp) !void {
    Watchdog.enter("revertClosesWhatTheTourOpened");
    const editor = app.editor;
    const p = &editor.demo.player;

    // A window the recording does not match: the explorer shut.
    editor.explorer.close(editor);
    try dvui.testing.settle(headlessFrame);
    const print_before = fizzy.Editor.Demo.layoutPrint(editor);
    const closed_before = editor.explorer.closed;

    try editor.demo.play(fizzy.Entry.app_demos.entries[0].name);
    var frames: usize = 0;
    while (p.state != .ended and frames < 20_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.ended, p.state);
    try std.testing.expectEqual(@as(u32, 0), p.timeouts);
    try std.testing.expect(fizzy.Editor.Demo.layoutPrint(editor) != print_before);

    p.revert();
    // What the tour opened glides shut over a few frames.
    frames = 0;
    while (frames < 120) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(print_before, fizzy.Editor.Demo.layoutPrint(editor));
    try std.testing.expectEqual(closed_before, editor.explorer.closed);
    try std.testing.expectEqual(@as(usize, 0), editor.app.layout.floats.items.items.len);
}

/// A float the person had, then moved while the tour played, is back where it was after the
/// revert, not flying shut: only what the snapshot lacks glides away.
fn revertKeepsAMovedFloat(app: *BundledApp) !void {
    Watchdog.enter("revertKeepsAMovedFloat");
    const editor = app.editor;
    const p = &editor.demo.player;
    const gpa = editor.app.gpa;
    const state = &editor.app.layout;

    const at: dvui.Rect = .{ .x = 120, .y = 90, .w = 220, .h = 160 };
    try state.assign(gpa, "Float 1", &.{"devtools.dashboard"});
    _ = try state.floats.add(gpa, .{ .name = state.internName(gpa, "Float 1"), .rect = at, .home = "" });
    try dvui.testing.settle(headlessFrame);

    try editor.demo.play(fizzy.Entry.app_demos.entries[0].name);
    var frames: usize = 0;
    while (frames < 60) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.playing, p.state);

    const moved = state.floats.find("Float 1") orelse return error.TestExpectedEqual;
    state.floats.items.items[moved].rect.x += 40;

    p.unload();
    try std.testing.expect(!editor.demo.active());
    frames = 0;
    while (frames < 120) : (frames += 1) _ = try dvui.testing.step(headlessFrame);

    const back = state.floats.items.items[state.floats.find("Float 1") orelse return error.TestExpectedEqual];
    try std.testing.expect(!back.closing);
    try std.testing.expectEqual(at.x, back.rect.x);
    try std.testing.expectEqual(@as(usize, 1), state.floats.items.items.len);

    state.floats.removeAt(0);
    try state.assign(gpa, "Float 1", &.{});
}

/// The tour on a window arranged unlike the recording (the dashboard dragged out of the panel into a
/// float of its own, the panel and the explorer shut): every target is found there, a tour played out leaves the
/// arrangement and the documents as they were, reverted too, and a tour stopped or closed from its
/// bar midway leaves it exactly as it stood at that moment.
fn tourOnARearrangedLayout(app: *BundledApp) !void {
    Watchdog.enter("tourOnARearrangedLayout");
    const editor = app.editor;
    const p = &editor.demo.player;
    const name = fizzy.Entry.app_demos.entries[0].name;

    const gpa = editor.app.gpa;
    const state = &editor.app.layout;
    const at: dvui.Rect = .{ .x = 900, .y = 560, .w = 220, .h = 160 };
    // Off the explorer, which the tour drags a float from, and named past the tour's own `Float 1`, which the lowest free number gives it.
    try state.assign(gpa, "Float 2", &.{"devtools.dashboard"});
    _ = try state.floats.add(gpa, .{ .name = state.internName(gpa, "Float 2"), .rect = at, .home = "" });
    editor.explorer.close(editor);
    if (editor.regionFor(sdk.keywords.ide.panel)) |panel| panel.close();
    try dvui.testing.settle(headlessFrame);
    const print_before = fizzy.Editor.Demo.layoutPrint(editor);
    const docs_before = editor.app.open_files.count();
    const explorer_closed = editor.explorer.closed;
    const panel_closed = (editor.regionFor(sdk.keywords.ide.panel) orelse return error.TestUnexpectedResult).isClosed();

    // Played to its end with every target found, then reverted: the person's arrangement again.
    try editor.demo.play(name);
    var frames: usize = 0;
    while (p.state != .ended and frames < 20_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.ended, p.state);
    try std.testing.expectEqual(@as(u32, 0), p.timeouts);
    try std.testing.expectEqual(@as(u32, 0), p.mismatches);
    // Before the revert: the tour ends with the window as it left it (what it opened is still
    // open, which is what `revert` is for), the documents it opened too, and none of the
    // person's own was closed or moved.
    for (0..120) |_| _ = try dvui.testing.step(headlessFrame);
    try std.testing.expect(fizzy.Editor.Demo.layoutPrint(editor) != print_before);
    try std.testing.expect(!editor.explorer.closed);
    try std.testing.expect(editor.app.open_files.count() > docs_before);
    try expectMovedPanelStayed(state, at);

    p.revert();
    for (0..120) |_| _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(print_before, fizzy.Editor.Demo.layoutPrint(editor));
    try std.testing.expectEqual(explorer_closed, editor.explorer.closed);
    try std.testing.expectEqual(panel_closed, (editor.regionFor(sdk.keywords.ide.panel) orelse return error.TestUnexpectedResult).isClosed());
    try std.testing.expectEqual(docs_before, editor.app.open_files.count());
    try expectMovedPanelStayed(state, at);

    // Stopped midway, and closed from the bar midway: nothing is closed, restored or moved.
    for ([_]enum { stop, close }{ .stop, .close }) |how| {
        try editor.demo.play(name);
        frames = 0;
        while ((p.state != .playing or p.seq.now < 6000) and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(automation.Player.State.playing, p.state);
        try std.testing.expectEqual(@as(u32, 0), p.timeouts);
        const print_then = fizzy.Editor.Demo.layoutPrint(editor);
        const floats_then = editor.app.layout.floats.items.items.len;
        switch (how) {
            .stop => p.stop(),
            .close => p.close(),
        }
        // The bar closes by pausing the tape where it is; the overlay, not drawn headless, then
        // reports it run back (`Transport.shut`) and the frame lets the demo go.
        if (how == .close) {
            try std.testing.expectEqual(automation.Player.State.paused, p.state);
            try std.testing.expect(editor.demo.active());
            p.transport.shut = true;
        }
        frames = 0;
        while (editor.demo.active() and frames < 400) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
        try std.testing.expect(!editor.demo.active());
        for (0..60) |_| _ = try dvui.testing.step(headlessFrame);
        try std.testing.expectEqual(print_then, fizzy.Editor.Demo.layoutPrint(editor));
        try std.testing.expectEqual(floats_then, editor.app.layout.floats.items.items.len);

        // The person's own window back for the next pass.
        editor.explorer.close(editor);
        if (editor.regionFor(sdk.keywords.ide.panel)) |panel| panel.close();
        try dvui.testing.settle(headlessFrame);
    }

    state.floats.removeAt(0);
    try state.assign(gpa, "Float 2", &.{});
}

/// The one float the person made is still theirs, where they put it.
fn expectMovedPanelStayed(state: *@import("app").layout.State, at: dvui.Rect) !void {
    try std.testing.expectEqual(@as(usize, 1), state.floats.items.items.len);
    const f = state.floats.items.items[state.floats.find("Float 2") orelse return error.TestUnexpectedResult];
    try std.testing.expect(!f.closing);
    try std.testing.expectEqual(at.x, f.rect.x);
    try std.testing.expectEqual(at.y, f.rect.y);
}

/// What straight play of a demo must keep steady, watched a frame at a time:
///
/// - **The layout carries over from chapter to chapter.** A chapter starts in the window the last
///   one left; no cut puts it back to a fresh arrangement (`Demo.layoutPrint`).
/// - **Carrying something, the pointer goes straight to where it is going.** Its distance to where
///   the glide lands never grows: chasing a target that moves for what it carries (a tab strip
///   making room) sent it back and forth every other frame (`Sequencer.Glide.carried`).
/// - **A drop's lit bubble does not flicker.** Over one drag, a bubble once left is not lit again.
const Steady = struct {
    chapter: ?usize = null,
    print: u64 = 0,
    /// The carried glide in flight, by op, and the pointer at each of its frames.
    glide: ?usize = null,
    path: std.ArrayList(dvui.Point.Physical) = .empty,
    /// The bubbles lit over the drag in flight, each once, and those lit the frame before.
    lit: std.ArrayList(u64) = .empty,
    was_lit: std.ArrayList(u64) = .empty,
    dragging: bool = false,

    fn deinit(self: *Steady, gpa: std.mem.Allocator) void {
        self.path.deinit(gpa);
        self.lit.deinit(gpa);
        self.was_lit.deinit(gpa);
    }

    fn frame(self: *Steady, gpa: std.mem.Allocator, editor: *fizzy.Editor, name: []const u8) !void {
        const p = &editor.demo.player;
        if (p.state != .playing) return;
        const tape = p.tape().?;

        const print = fizzy.Editor.Demo.layoutPrint(editor);
        const chapter = tape.chapterAt(p.seq.now);
        if (self.chapter != null and chapter != self.chapter and print != self.print) {
            std.debug.print("demo '{s}': chapter '{s}' opens on another layout than '{s}' left\n", .{ name, tape.chapters[chapter.?].title, tape.chapters[self.chapter.?].title });
            return error.LayoutCut;
        }
        self.chapter = chapter;
        self.print = print;

        const g: ?usize = if (p.seq.glide) |g| (if (g.carried) g.op else null) else null;
        if (g != self.glide) try self.landed(name);
        self.glide = g;
        if (g != null) try self.path.append(gpa, dvui.currentWindow().mouse_pt);

        const d = &editor.app.layout.view_drag;
        if (!d.active()) {
            self.dragging = false;
            return;
        }
        if (!self.dragging) {
            self.lit.clearRetainingCapacity();
            self.was_lit.clearRetainingCapacity();
        }
        self.dragging = true;
        var now_lit: std.ArrayList(u64) = .empty;
        defer now_lit.deinit(gpa);
        for (d.pending[0..d.pending_count]) |q| {
            if (!q.look.target) continue;
            const zone = q.look.hovered orelse continue;
            var h = std.hash.Wyhash.init(@backingInt(q.key));
            h.update(std.mem.asBytes(&zone));
            try now_lit.append(gpa, h.final());
        }
        // Lit now, not lit the frame before, and lit at some time before that: it went out and
        // came back.
        for (now_lit.items) |lit| {
            const before = std.mem.findScalar(u64, self.was_lit.items, lit) != null;
            const ever = std.mem.findScalar(u64, self.lit.items, lit) != null;
            if (ever and !before) {
                std.debug.print("demo '{s}': a drop's bubble lit again at {d:.0} ms after another was\n", .{ name, p.seq.now });
                return error.DropFlickers;
            }
            if (!ever) try self.lit.append(gpa, lit);
        }
        self.was_lit.clearRetainingCapacity();
        try self.was_lit.appendSlice(gpa, now_lit.items);
    }

    /// The carried glide in flight has ended: its pointer never got further from where it landed.
    fn landed(self: *Steady, name: []const u8) !void {
        defer self.path.clearRetainingCapacity();
        const pts = self.path.items;
        if (pts.len < 2) return;
        const end = pts[pts.len - 1];
        var was = std.math.floatMax(f32);
        for (pts) |pt| {
            const dist = @sqrt((pt.x - end.x) * (pt.x - end.x) + (pt.y - end.y) * (pt.y - end.y));
            if (dist > was + 2) {
                std.debug.print("demo '{s}': a carried pointer turned back, {d:.0} px from where it landed after {d:.0}\n", .{ name, dist, was });
                return error.PointerTurnedBack;
            }
            was = @min(was, dist);
        }
    }
};

fn activePath(editor: *fizzy.Editor) []const u8 {
    const doc = editor.activeDoc() orelse return "";
    return doc.owner.documentPath(doc);
}

/// Open a zip of `files` from its bytes, as the web page opens one it fetched
/// (`FizzyWebOpenBytes`), and return the folder it mounted as, in `std.testing.allocator`.
fn openZipFromBytes(editor: *fizzy.Editor, name: []const u8, files: []const struct { []const u8, []const u8 }) ![]u8 {
    const gpa = std.testing.allocator;
    var mem = try fizzy.core.vfs.Mem.init(gpa);
    defer mem.deinit();
    for (files) |f| try mem.put(f[0], f[1]);
    const bytes = try fizzy.core.vfs.zip.pack(gpa, &mem);
    defer gpa.free(bytes);
    _ = try editor.openFileFromBytes(try editor.app.gpa.dupe(u8, name), bytes, 0);
    try dvui.testing.settle(headlessFrame);
    const folder = editor.app.folder orelse return error.NotMounted;
    try std.testing.expect(std.mem.startsWith(u8, folder, "zip://"));
    return gpa.dupe(u8, folder);
}

/// A demo that frosts the window a moment in (`fizzy.windowMaterial`), encoded.
fn materialDemo() ![]u8 {
    const gpa = std.testing.allocator;
    var s: automation.Script = .init(gpa, "glass", "Glass");
    errdefer s.deinit();
    try s.keyframe(.{ .root = "demo://glass", .files = &.{.{ .path = "notes.md", .text = "# Notes\n" }}, .open = &.{"notes.md"} });
    s.pause(400);
    try s.commandWith("fizzy.windowMaterial", .{ .kind = "frost" });
    s.pause(600);
    var owned = try s.finish();
    defer owned.deinit();
    return automation.binary.encode(gpa, owned.tape, .{});
}

/// A demo that drags its second tab onto the editor's right edge, opening a pane beside, encoded.
fn splitDemo() ![]u8 {
    const gpa = std.testing.allocator;
    var s: automation.Script = .init(gpa, "split", "Split");
    errdefer s.deinit();
    try s.keyframe(.{
        .root = "demo://split",
        .files = &.{ .{ .path = "a.md", .text = "# A\n" }, .{ .path = "b.md", .text = "# B\n" } },
        .open = &.{ "a.md", "b.md" },
    });
    try s.drag(.{ .tag = "workbench.tab:demo://split/b.md" }, .{ .tag = "region:Main", .dx = 132 }, .{});
    s.pause(600);
    var owned = try s.finish();
    defer owned.deinit();
    return automation.binary.encode(gpa, owned.tape, .{});
}

/// A tape a plugin might register, encoded: a demo opening on a keyframe of one file, in two
/// chapters, or (`demo` false) a live tape of the same pauses, which a demo list leaves out.
fn encodedDemo(name: []const u8, demo: bool) ![]u8 {
    const gpa = std.testing.allocator;
    var s: automation.Script = .init(gpa, name, name);
    errdefer s.deinit();
    s.check.live = !demo;
    if (demo) try s.keyframe(.{ .root = "demo://guide", .files = &.{.{ .path = "notes.md", .text = "# Notes\n" }}, .open = &.{"notes.md"} });
    try s.chapter("One");
    s.pause(600);
    try s.chapter("Two");
    s.pause(600);
    var owned = try s.finish();
    defer owned.deinit();
    return automation.binary.encode(gpa, owned.tape, .{});
}

/// An IME emptying a composition no one began, as SDL on Wayland reports whenever a text field
/// takes focus or moves, is not the person typing: the tour plays on. Their text pauses it.
fn tourPlaysOnThroughAnEmptyComposition(app: *BundledApp) !void {
    Watchdog.enter("tourPlaysOnThroughAnEmptyComposition");
    const editor = app.editor;
    const p = &editor.demo.player;
    try editor.demo.play(fizzy.Entry.app_demos.entries[0].name);
    var frames: usize = 0;
    while ((p.state != .playing or p.seq.now < 3000) and frames < 2_000) : (frames += 1) _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.playing, p.state);

    _ = try dvui.currentWindow().addEventText(.{ .text = "", .selected = true });
    _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.playing, p.state);

    _ = try dvui.currentWindow().addEventText(.{ .text = "a" });
    _ = try dvui.testing.step(headlessFrame);
    try std.testing.expectEqual(automation.Player.State.paused, p.state);

    p.revert();
    try dvui.testing.settle(headlessFrame);
    try std.testing.expect(!editor.demo.active());
}

/// The tour on a phone: the files view is the explorer sheet over the documents, which the role
/// `explorer` names, and the tour opens it. (Run from the test above: the editor comes up once.)
fn tourOnAPhone(app: *BundledApp) !void {
    Watchdog.enter("tourOnAPhone");
    const p = &app.editor.demo.player;
    fizzy.core.platform.cached_form_factor = .mobile;
    defer fizzy.core.platform.cached_form_factor = .desktop;
    // A phone's screen, not the desktop's window with a phone's shape.
    app.t.backend.size = .{ .w = 390, .h = 844 };
    app.t.backend.size_pixels = .{ .w = 780, .h = 1688 };
    defer {
        app.t.backend.size = .{ .w = 1280, .h = 800 };
        app.t.backend.size_pixels = .{ .w = 2560, .h = 1600 };
    }
    for (0..5) |_| _ = try dvui.testing.step(headlessFrame);

    try app.editor.demo.play("tour");
    for (0..5) |_| _ = try dvui.testing.step(headlessFrame);
    var buf: [192]u8 = undefined;
    const explorer = app.editor.regionFor(sdk.keywords.ide.sidebar) orelse return error.TestUnexpectedResult;
    const resolved = automation.Input.resolve(p.stage, "region:role:explorer", &buf);
    try std.testing.expectEqualStrings(explorer.name, resolved["region:".len..]);

    var opened = false;
    var frames: usize = 0;
    while (p.state != .ended and frames < 20_000) : (frames += 1) {
        _ = try dvui.testing.step(headlessFrame);
        if (app.editor.regionFor(sdk.keywords.ide.sidebar)) |r| {
            if (!r.isClosed() and dvui.tagGet("workbench.file:demo://tour/README.md") != null) opened = true;
        }
    }
    try std.testing.expectEqual(automation.Player.State.ended, p.state);
    try std.testing.expectEqual(@as(u32, 0), p.timeouts);
    try std.testing.expect(opened);
}
