# Fizzy

Cross-platform, open-source general editor written in Zig, UI via [DVUI](https://github.com/david-vanderson/dvui). Targets native (macOS/Linux/Windows) and web (wasm32). Layout/UX is IDE-shaped (VSCode-like): sidebar rail + explorer, menubar, center tabs/splits, bottom panel, infobar.

**Read this file first, then go deeper via the links below — don't re-derive the architecture from scratch.**
`sdk/`, `app/`, `core/`, `backend/`, `plugins/`, `web/` and `tests/` each have a short `AGENTS.md`
of their own: the rules and pitfalls of that directory. Read it before working there. Pitfalls with
no single home are in [`docs/PITFALLS.md`](docs/PITFALLS.md).

**How we work** — one plan step per PR, claiming work before building it, jj, verifying, the SDK
release train — is [`CONTRIBUTING.md`](CONTRIBUTING.md). **Read it before you change anything.**

These instructions are `AGENTS.md` files, which agents of any make read. Each sits beside a
one-line `CLAUDE.md` that imports it (`@AGENTS.md`) for Claude Code, whose own `AGENTS.md`
support is a fallback that a `CLAUDE.md` overrides; the root one imports `CONTRIBUTING.md` too.
Edit the `AGENTS.md`; leave the stubs as they are.

## The core idea: fizzy + plugins

Fizzy the app is itself a near-empty host (window, frame loop, layout shape, document model) that owns **no editing features**. Everything the user sees — pixel-art editing, the file explorer/tabs/splits, text editing — is contributed by **plugins** that register against a stable SDK. Plugins never import each other; they meet only at the SDK.

```
Fizzy (Editor) ←── Host registries + EditorAPI ──→ Plugin (register(host) + vtable)
```

- **`sdk/src/`** — the entire contract. `Host` (registries + service locator), `Plugin` (identity + vtable of hooks Fizzy calls), `Surface` (the one drawable contribution: keywords say where it may go, the app's regions accept it), `RegionSpec` (a plugin declaring a place of its own inside the one it was given), `DocHandle` (opaque `{ptr, id, owner}` — Fizzy routes every doc op to `owner`, never inspects `ptr`), `EditorAPI` (Fizzy's own read/util surface plugins reach back through), `keywords.zig` (how a region accepts a surface), `dylib.zig`/`dvui_context.zig` (runtime-library C-ABI + dvui injection).
- **`app/`** — the framework an application switches on, never in a dylib: `App` (the host runtime state — host, documents, settings, keymap, layout state, watchers; fizzy's `Editor` embeds one as `editor.app`), `layout` (Layout/Region/State, the picker, view drags, split trees), `settings`, `keymap`, `Recents`, `store`, `update`, `watch`, `window`, `single_instance`. The module root is `app/root.zig`. Everywhere it needed to name fizzy is a `{ctx, vtable}` seam the app fills in.
- **`src/editor/`** — Fizzy itself: `Editor.zig` (frame loop, plugin registration/loading), `layout.zig` (fizzy's shape), `Menu.zig`, `Sidebar.zig`, `Settings.zig`, etc.
- **`core/`** — the shared floor used by Fizzy *and* plugins: `widgets` (Split, DockingWidget, Tabs, Tree, Canvas; BlurBackdrop re-exported from the backend's glass), `anim`, `dialogs`, `draw`, `icon`, `image`, math, fs, paths, platform detection. Not plugin-owned; don't move it. (`Atlas`/`Sprite` are there only because pixi still loads its packed UI atlas through them — see the note in `core/core.zig`.) `core.fuzzy` is the one matcher behind every filter box in the app (settings tree, file tree, plugin store, LSP completions) — wrap zf through it rather than matching by hand, and remember **lower scores are better**. Draw icons with `core.icon.icon`, not `dvui.icon` — same arguments, cached as a texture.
- **`plugins/`** — bundled built-in plugins. Each is file-for-file the **same shape a third-party plugin would use**: root `plugin.zig` + identity-only `plugin.zig.zon` + `build.zig` + `build.zig.zon` (optional `src/**`), plus fizzy-internal glue in `static/`. No author `root.zig` or `<name>.zig` hub — the build helper generates the dylib entry; files use named imports (`fizzy_sdk`/`dvui`/…). Builds standalone with `cd plugins/<name> && zig build`.

**Two link modes, one source:** built-in plugins compile **static** (linked directly, all targets incl. web) or **dynamic** (`.dylib`/`.so`/`.dll`, desktop-only, `dlopen`'d — this is how third-party plugins ship too). `FIZZY_STATIC_<NAME>=1` env var forces static for a given built-in (useful when debugging dylib loading).

## Currently bundled plugins (check `ls plugins/` — this list moves)

- **`workbench`** — file tree and the document panes (each pane is a region the plugin declares; each open document is a surface the app registers); owns no documents. Exposes a `files` service other plugins use to open/close/manage files without importing workbench.
- **`text`** — generic text/code editor; fallback owner for any file extension nothing else claims.
- **`image`** — read-only PNG/JPG/GIF/BMP/TGA viewer with zoom/pan (fallback when pixi is not installed).
- **`markdown`** — `.md` preview utility plugin.
- **`archive`** — opens a `.zip` as a mounted folder (the web's "open a vault" path, too).
- **`devtools`** — the dashboard: where the app's time goes, from `core.profile`, for a person and an agent alike.
- **`guides`** — every demo the app can play, on the rail: fizzy's tour and each plugin's own, by chapter, through the `demos` service.
- **`dashboard`** — what needs the person, one card at a time (a carousel with a slide between cards), drawn from the `dashboard.cards` service; with no provider it offers a demo of three cards.
- `shared` — build helpers used across plugins' `static/integration.zig` (not a plugin itself).

**Pixi (pixel-art editor) and Drive (Google Drive as a mount) live outside this repo** as third-party-style plugins ([`fizzyedit/pixi`](https://github.com/fizzyedit/pixi), [`fizzyedit/drive`](https://github.com/fizzyedit/drive)) — they ship and update purely through the plugin store (`docs/PLUGINS.md` §6), with no special treatment in Fizzy itself. **Trust `ls plugins/` and `jj log` over any doc's plugin list.**

## Writing a plugin

1. Copy [`fizzyedit/example-plugin`](https://github.com/fizzyedit/example-plugin) (one surface,
   nothing else) as your template; `plugins/text/` or `plugins/image/` when the plugin owns
   documents.
2. Add identity-only `plugin.zig.zon` (`id`/`name`/`version`/`min_sdk_version`). Implement root `plugin.zig`: `Plugin` + `register(host)` + vtable; call `host.register{Surface,Menu,Command,Service,…}` as needed. A surface's keywords (`sdk.keywords`) say where it may go; the app's regions accept it, and the user can move it with the picker.
3. Plugin prefs: `sdk.settings.Schema(struct { … })` then `.register(host, &plugin, …)` — Fizzy draws them only while the plugin is loaded. User config on disk is ZON (`settings.zon` / `recents.zon`).
4. Editor plugins implement the document vtable cluster; a plugin that lays out documents itself declares its panes with `host.region(spec)` and draws the accepted surfaces where it wants them.
5. User-invoked actions are **`Command`s** — `"<active_owner_id>.<action>"`.
6. `zig build install` drops `{id}/{id}.dylib` (its own directory) into the fizzy plugins dir (no sidecar `.zon`).
7. Memory: `host.allocator` vs `host.arena()`; never touch `dvui.currentWindow().gpa` directly.
8. ABI: structural fingerprint at `dlopen` (`fizzy_plugin_abi_fingerprint`). A change that moves the boundary's shape records the new `recorded_sdk_shape_fingerprint` and leaves `sdk_version` alone; only an SDK release PR bumps the version (`CONTRIBUTING.md`, "Changing the SDK").

Full contract: **[`docs/PLUGINS.md`](docs/PLUGINS.md)**. Living reshape plan: **[`plans/PLUGIN_MANIFEST_PLAN.md`](https://github.com/fizzyedit/plans/blob/main/plans/PLUGIN_MANIFEST_PLAN.md)**.

## Bundling plugins into an app

Which plugins an executable links in is build data: `build/sdk.zig`'s `bundledPluginsModule`
generates `bundled_plugins` (`pub const modules = .{ @import("workbench"), … }`) and the
runtime iterates it. Nothing in `app/` or `src/` registers a plugin by name, though two are
imported as libraries and so always built: workbench (its state still lives on the Editor, so
every list must include it) and markdown (the store draws READMEs with it). An app built on
fizzy lists every plugin it links with `defer-app` + `fizzy.buildApp(fizzy_dep, &.{
fizzy.plugins.workbench, fizzy.plugins.text, .{ .name, .module = dep.module("plugin") } })`:
fizzy's own are entries with no module, built for each executable (`build/plugins.zig`'s
`link`), and only those listed register or get a dylib. `.@"dynamic-plugins" = false` (or
`-Ddynamic-plugins=false`) makes an app link-only: no plugin dylib is built, and nothing loads
at runtime (fizzy's dylibs, the user plugins directory, the store, a web page's `?plugin=`),
all decided at comptime (`App.loads_plugins`). What is fizzy's own (bundle id, update feed,
`VERSION`, its plist and resource script) only fizzy's root `build.zig` passes (`Options.own`);
an app sets its identity through fizzy's options (`app-name`, `app-bundle-id`, `app_version`,
`repo-url`, `app-package-title`, `app-icon`, `app-icon-ico`, `app-icon-icns`, …), and
`try fizzy.addPackageSteps(b, fizzy_dep)` gives its own build `package` and `packageall`, which
ship the files of each directory in `package-dirs` beside the executable and pass `vpk-args` to
`vpk pack`. See
[`fizzyedit/example-app`](https://github.com/fizzyedit/example-app), which bundles
`fizzyedit/example-plugin`.

A plugin package with dependencies of its own builds its static module against the executables
that link it: it exposes a function over `fizzy.plugin.staticModule(b, framework, .{})`, and the
app lists what that returns for `fizzy.framework(fizzy_dep, .native)`. Such a module is linked as
it is, its dependencies with the targets, modules and C sources its build gave them. An unwired
`"plugin"` module is copied for each executable instead (`build/plugins.zig`'s `rehome`), and
gets each of what the SDK exports a plugin (`dvui`, `core`, `fizzy_sdk`, `icons`, `tape`,
`replay`) that its build did not wire, the executable's own.
`fizzy.addApp` is `buildApp` returning the executables, for steps of the app's own. An entry's
`targets` names the kinds of executable that link it, each with the module built against that
kind's framework (`.{ .target = .web, .module = ... }`); one the browser cannot run names only
`.native`.
It returns the web build too, one directory (`web`; the page and the rest apart, `web_page` and
`web_files`), and `fizzy.addWebSteps(b, fizzy_dep)` gives an app built with `buildApp` a `web`
step that installs it.

**The example repos move with fizzy.** `fizzyedit/example-app` (fizzy as a library, in every
shape) and `fizzyedit/example-plugin` (the plugin template) live outside this repo, and CI builds
both against each pull request's own tree (`scripts/check-examples.sh`, which you can run
locally): a change here that breaks either fails here. A change that needs them changed too
lands its PR in that repo alongside.

An app that wants fizzy's own shape with a different frame sets the **`Chrome`** build options
(`src/editor/Chrome.zig`): `-Dchrome-sidebar-edge=right` puts the rail and Sidebar on the right
(the width stays the Sidebar's `extent`), `-Dchrome-panel=false` leaves out the Panel and fizzy's
Output view, `-Dchrome-menu-bar=false` and `-Dchrome-infobar=false` leave out those bars
(macOS keeps its native menu). The defaults are fizzy's own frame. `-Dapp-layout-start=` is a
`layout.zon` a profile without one starts from (`.{ .regions = .{ .{ .name = "Panel", .extent = 0
} } }`) and Reset Layout returns to, such as a narrow Sidebar or the Panel shut. An app-supplied layout
(`-Dapp-layout=`) draws its own frame. The phone shape reads only `sidebar_edge` (landscape
sheets) and `panel`.

## Plugin store: built, not forward-looking

The plugin registry/install flow (author repo → release CI → `fizzyedit/plugins` registry →
in-app store) is fully built and is the canonical publishing path for every third-party
plugin, `pixi` included. It's documented end-to-end in `docs/PLUGINS.md` §6; the registry
repo itself is [`fizzyedit/plugins`](https://github.com/fizzyedit/plugins) and the reusable
release CI is [`fizzyedit/plugin-build-action`](https://github.com/fizzyedit/plugin-build-action).
Don't trust older narrative docs that call this forward-looking/not-yet-built.

## Shipped shapes, meant to be copied (dvui's methodology)

Fizzy follows dvui's approach to widgets, one level up: it ships a handful of **layout shapes**
(fizzy's own in `src/editor/layout.zig`; `shapes/{minimal,studio,endless}.zig` in
`fizzyedit/example-app`) rather than a configurable layout engine. An app
either picks one as-is and writes no layout code at all, or **copies** the closest one into its
own source and edits it.

That constrains how these are written, and the constraint is the point:

- A shape is ordinary code over the public `Layout` API — a couple of dozen lines. Nothing in it
  may be privileged or reach into fizzy internals a copier could not reach, or copying becomes
  forking.
- Prefer adding a *new shape* over adding an option to an existing one. A mode flag is declared
  policy; a second file the user can read end to end is not.
- Anything a shape needs that only fizzy can provide is a bug in `Layout`, not a reason for a
  special case. A plugin that needs something from the shape asks the framework (a region by
  its keywords, `host.region`), never a widget the shape happened to create.

## Where things live

```
core/      the shared floor both an app and a plugin dylib draw with — widgets (Split,
           DockingWidget, Tabs, Tree, Canvas), anim, dialogs, draw, icon, image, fs, paths,
           math, fuzzy, lsp
backend/   fizzy's native backend, a package of its own: SDL3, its GPU renderer, the platform
           pieces (title bars, glass, OS windows) and fizzy's in-app glass (`src/glass/`, which
           `core` re-exports); pins SDL, zig-objc and zigwin32
sdk/       the plugin contract: `sdk/src/**` is the SDK itself, the files beside it are its
           build surface (this directory ships standalone as `fizzy-sdk-v*.tar.gz`);
           `sdk/tape/` is the std-only demo-tape library shipped with it, `sdk/replay/` the
           dvui half that plays tapes into a window (dvui and `tape` only)
app/       the framework an application switches on — layout, store, update, watch, window,
           single_instance, automation (demos); never compiled into a dylib
plugins/   the bundled plugins, in the exact shape a third-party plugin has
src/       fizzy the application — `Entry`, `editor/`, `backend/`
build/     the app build API
```

A plugin reaches for `core/` and `sdk/`; an app additionally for `app/`; `src/` is fizzy's own
source and nothing outside fizzy should need to look in it.

## File naming: a file is a struct

Zig files *are* structs, so the repo follows that literally and you should too:

- **`CapitalName.zig` IS the struct.** Fields are declared at the top level of the file, with
  `const Surface = @This();` (the file's own name, as in std; `Self` only inside a type-returning
  fn), and consumers write `const Surface = @import("Surface.zig");` — not a
  file containing `pub const Surface = struct { ... }`, which nests the type one level deeper for
  no reason. Existing examples: `Host.zig`, `Plugin.zig`, `DocHandle.zig`, `Surface.zig`,
  `RegionSpec.zig`.
- **`lowercase.zig` is a namespace** of related declarations with no single type at its centre:
  `keywords.zig`, `paths.zig`, `document.zig`, `fingerprint.zig`.

### Case-renaming an existing file is a CI trap

macOS and Windows filesystems are case-insensitive; Linux CI is not. Renaming a *tracked* file
from `surface.zig` to `Surface.zig` looks like a no-op to git locally, so the rename is never
staged — and then CI fails to resolve `@import("Surface.zig")` on a case-sensitive filesystem.
Use `git mv -f old.zig tmp && git mv -f tmp New.zig` (two steps) when changing only case, and
check `git status --porcelain` actually shows the rename before committing.

The same case-insensitivity will silently destroy work: `rm sdk/src/surface.zig` deletes
`sdk/src/Surface.zig`, and *writing* `app/App.zig` overwrites `app/app.zig`. Watch for it when
converting a file to the capitalized form, and never keep two names differing only by case in
one directory — that is why the `app` module root is `app/root.zig`, not `app/app.zig`.

## Build

```sh
zig build              # native exe
zig build check-web    # wasm
zig build test         # unit tests
zig build test-integration  # headless integration tests (CI runs them on Linux)
zig build test-sdk-version  # CI lock: the recorded fingerprint matches the live plugin boundary
```

Run heavy builds as `scripts/zb build test` (same arguments): it waits for a free build slot and a calm load average first (`CONTRIBUTING.md`, "Verify, and say how").

Run all of these after touching the SDK boundary (`sdk/src/**`) or a plugin's vtable usage.

### Keep the plugin build free of app-only dependencies

Plugins depend on the **`sdk/` package** (its own `build.zig` + `build.zig.zon`), not the repo root. The root zon owns the editor build and may list app-only deps (Velopack, nightwatch, …). A root-zon `.lazy = true` URL dep is **not** enough by itself: Zig eagerly unpacks lazy URL deps that already sit in the global cache into every consumer's `zig-pkg`, so after any app build a plugin depending on the root package would grow a Velopack tree even though `lazyDependency` never runs on the plugin path.

Pattern:

- **Plugins** (built-in + third-party): `.fizzy = .{ .path = ".../sdk" }` locally, or the `fizzy-sdk-v*` **release asset** URL from the matching `sdk-v*` tag (not the git archive — that is the monorepo root zon with Velopack). Call `fizzy.plugin.create` / `.install` as before; `b.dependency("fizzy", .{ .plugin_sdk = true })` still works (the option is accepted and ignored — `sdk/` always exports modules). Packing: `scripts/pack-sdk.sh` / `.github/workflows/sdk-tag.yml`.
- **App**: repo-root `zig build` as usual. The app **consumes `sdk/` as a dependency** (`.fizzy_sdk = .{ .path = "sdk/" }`), so build scripts reach `plugin`/`core_module`/`sdk_version` through `@import("fizzy_sdk")` and never by relative path into `sdk/` — a file may belong to only one module, so a path import claims it for the root build module and breaks the dependency outright. The same applies in reverse: nothing under `src/` may relative-import an `sdk/` file. Velopack stays `.lazy = true` in the root zon; never `@import("velopack_zig")` — the helper surface is vendored in `build/velopack.zig` and resolved only in `build/app.zig` via `lazyDependency`.
- **dvui is pinned in exactly one place — `sdk/build.zig.zon` — and is deliberately absent from the root zon.** The app borrows it via `build/sdk.zig`'s `dvuiDependency` (which forwards backend/target/optimize normally), and build scripts get dvui's build API from `@import("fizzy_sdk").dvui`. Do **not** "fix" the missing root dep by re-adding `.dvui`: two pins that drift make `recorded_sdk_shape_fingerprint` unsatisfiable by *both* the app and plugin-SDK builds at once, and the resulting error asks for a new recorded fingerprint, which cannot satisfy both. Bump or swap to a local checkout in `sdk/build.zig.zon` only.
- Shared `core` import wiring lives in `sdk/core_module.zig` and is called from the app build *and* `sdk/plugin_sdk.zig`'s `exportModules` so the import set can't drift. Note the `with_tui = false` on the zf dependency: without it, zf's standalone terminal binary drags `libvaxis` into every plugin build.

Acceptance test after any build-graph change:

```sh
cd plugins/image && rm -rf .zig-cache zig-out zig-pkg && zig build -Doptimize=ReleaseFast
ls zig-pkg | grep -i velo   # must be empty
```

CI builds plugins for all 6 host targets by cross-compiling with `-Dtarget=` (see `fizzyedit/plugin-build-action`); pure-Zig + vendored-C plugins don't need per-arch runners.

## When you need more than this file

New and changed code and comments follow [`docs/STYLE.md`](docs/STYLE.md) (Zig names, file layout,
memory, errors, `anytype`, invariants, tests, comments) and [`docs/ZIG.md`](docs/ZIG.md) (writing Zig
on purpose: ownership, errors, cost per frame, tests that prove the fix).

Reviews and PR self-checks answer the four questions in [`docs/REVIEW.md`](docs/REVIEW.md).

**Plans live in a private repo, [`fizzyedit/plans`](https://github.com/fizzyedit/plans)**, open to
the `fizzyedit` organization. A path written `plans/X.md` — here, in the code's comments, in
PRs — means `plans/X.md` in that repo. Clone it beside the others (`~/dev/fizzyedit/plans`,
`gh repo clone fizzyedit/plans`) and read the plan before working on its step; a session without
access works from what the code and its public docs say.

- **The library/framework work (merged from bookmark `fizzy-lib` in #194)** → [`plans/LIB_CHECKPOINT.md`](https://github.com/fizzyedit/plans/blob/main/plans/LIB_CHECKPOINT.md):
  what was done and the agreed next steps. Its ground rules predate `CONTRIBUTING.md`, which wins
  where they differ.

- Demos that play the real app (tapes, the player, rewind, writing a demo, the anchors widgets
  publish) → [`docs/AUTOMATION.md`](docs/AUTOMATION.md); where it is going (recording, seeking,
  libraries) → [`plans/AUTOMATION_PLAN.md`](https://github.com/fizzyedit/plans/blob/main/plans/AUTOMATION_PLAN.md). The tape, sequencer and
  script are the `tape` library in `sdk/tape/` (std-only); the players, their input and anchors
  the `replay` library in `sdk/replay/` (dvui and `tape` only, for any dvui app); fizzy's overlay
  and plugin service in `app/automation/`; fizzy's stage and bundled demos in
  `src/editor/Demo.zig` + `src/app_demos.zig` + `src/demos/`, with the app's demos registered at
  startup.
- Floating views (a view dropped on its own place's middle floats into a glass window: the rule,
  occlusion, close-home, persistence) → `app/layout/SPLITS.md` "Floating a view"; taking floats out
  into OS windows (ImGui-style viewports, per-OS dressing, the dvui replay hook) →
  [`plans/POPOUT_WINDOWS_PLAN.md`](https://github.com/fizzyedit/plans/blob/main/plans/POPOUT_WINDOWS_PLAN.md).
- Full plugin contract + lifecycle/hook tables → `docs/PLUGINS.md`
- Driving a running fizzy from outside (`curl` on its socket, the commands as the API, events,
  OpenAPI) → [`docs/CONTROL.md`](docs/CONTROL.md); code in `app/control/`.
- The forks and patches fizzy builds on (fizzyedit/dvui, SDL's patches in `backend/patches/sdl`, sdl_zig): what each changes, where each is pinned, how to bump → [`docs/DEPENDENCIES.md`](docs/DEPENDENCIES.md)
- Native windows and glass: what Liquid Glass can do (measured), the drag's glass as one native
  overlay on macOS 26, and fizzy's backend owning its windows while taking SDL's releases →
  [`plans/NATIVE_WINDOWS_PLAN.md`](https://github.com/fizzyedit/plans/blob/main/plans/NATIVE_WINDOWS_PLAN.md)
- Living reshape plan (identity `plugin.zig.zon`, comptime `settings.Schema`, ZON user config, no sidecars) → [`plans/PLUGIN_MANIFEST_PLAN.md`](https://github.com/fizzyedit/plans/blob/main/plans/PLUGIN_MANIFEST_PLAN.md)
