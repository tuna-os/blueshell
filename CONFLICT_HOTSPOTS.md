# Upstream Rebase Hotspots

This file lists every upstream Ghostty file we modify in `ptyxis-port`,
what we changed, and why. When `upstream-sync` flags a conflict in one
of these files, this is your map.

If a file isn't listed here, our changes there are additions in new
locations and conflict only by coincidence — read the diff.

**Scope.** This map covers every upstream Ghostty file modified in
`ptyxis-port` (including source files under `src/`, root configurations
and documentation, flatpak manifests, and workflows under
`.github/workflows/`). `scripts/check-conflict-hotspots.sh` enforces
that every upstream file modified by the fork is listed here.

When upstreaming a hotspot makes a downstream patch unnecessary
(issue #6 is the canonical example), delete the entry from this file
in the same commit that drops the patch.

---

## `src/termio/Exec.zig` — HIGH risk

**What we changed:**

- Extracted the PTY stream, reader-thread, and termios-timer setup into
  `threadEnterPty`, shared by the exec and adopt backends.
- Added shared PTY lifecycle helpers for thread exit, focus changes, and
  queued writes. Thread-local data lookup accepts both backend tags.
- Kept subprocess creation and process watching exclusively in `Exec`;
  adopted descriptors no longer add state or branches to `Subprocess`.

**Why it can break:** upstream frequently changes the read pipeline,
`ThreadData`, or `Exec.threadEnter`. Those changes must remain common to
both PTY-backed backends without moving subprocess state into adopt mode.

**Resolution recipe:** preserve upstream's latest post-spawn PTY setup,
then keep `threadEnterPty` as the single initialization path used after
`Subprocess.start` and by `Adopt.threadEnter`. Keep process-watch setup in
`Exec.threadEnter` only.

**Upstreaming:** issue #6.

---

## `src/termio/backend.zig` — HIGH risk

**What we added:** the `.adopt` backend and thread-data variants. `Adopt`
owns an externally-created PTY master, applies terminal resizes, and uses
the shared Exec PTY read/write lifecycle without creating or watching a
subprocess.

**Why it can break:** every new upstream backend method or exhaustive
switch must define adopt behavior too.

**Resolution recipe:** retain the `.adopt` variants and delegate
PTY-only operations to the shared helpers in `Exec.zig`. Process
inspection uses the owned PTY; abnormal child-exit handling remains
exec-only.

---

## `src/Surface.zig` — MEDIUM risk

**What we added:** queries `rt_surface.externalMasterFd()` via
`@hasDecl`. When present, it selects the `.adopt` backend directly;
otherwise it builds the normal `Exec` backend and subprocess environment.

**Why it can break:** upstream changes backend initialization in
`Surface.init` or adds backend-dependent child-exit reporting.

**Resolution recipe:** preserve the backend selection before
`Termio.init`. The external fd goes only into `Adopt.Config`; never add it
back to `Exec.Config`.

---

## `src/apprt/embedded.zig` — LOW risk

**What we added:** stub `externalMasterFd(*const Surface) ?c_int` that
returns `null`. Two lines.

**Why it can break:** unlikely. Only conflicts if upstream adds a method
with the same name immediately above `defaultTermioEnv`.

---

## `src/apprt/gtk/Surface.zig` — LOW risk

**What we added:** wrapper `externalMasterFd` delegating to the class
implementation.

**Resolution recipe:** add the wrapper next to `defaultTermioEnv`.

---

## `src/apprt/gtk/class/surface.zig` — LOW risk

**What we added:** `externalMasterFd` calls
`Application.default().takePendingExternalMasterFd()`.
`sendDesktopNotification` defaults an empty title to `"Blueshell"` and
uses `"org.tunaos.blueshell"` as the notification icon.

Agent awareness (RFC #22) lives in the fork-owned `surface_agent.zig`
(foreground-process detection, which reads the PTY master directly from
the adopt backend, viewport sampling, badge, notification and tint).
`surface.zig` keeps only one `Private` field
(`agent: surface_agent.AgentWatch`), the `agentTick` timer trampoline,
and three call sites: `priv.agent.stop()` in `dispose`,
`priv.agent.start(...)` at the end of `propConfig`, and
`priv.agent.acknowledge(...)` in `updateFocus`.

**Resolution recipe:** keep the call sites; if upstream restructures
`propConfig`, `dispose` or `updateFocus`, move the one-line calls to the
equivalent place. The agent logic itself never conflicts.

---

## `src/apprt/gtk/class/application.zig` — HIGH risk

**What we changed:**

- New imports: `ContainerClient`, `Container`, `palette_mod`,
  `preferences_window`, `config_bridge`.
- Private struct gains: `container_client`, `container_model`,
  `pending_container_spawn` (`PendingContainerSpawn` ownership transaction),
  `next_container_spawn_token`.
- New methods: `containerModel`, `containerClient`,
  `allocContainerSpawnToken`, `setPendingContainerSpawn`,
  `takePendingContainerMasterFd`, `takePendingContainerMetadata`,
  `abortPendingContainerSpawn`,
  `startupContainerClient`, `resolveAgentPath`.
- Startup hook to call `startupContainerClient` so the agent is
  reachable before any window opens.
- New actions: `preferences`.
- Smoke-test env hooks (`GHOSTTY_PTYXIS_TEST_*`).
- Force-analysis comptime block listing all `ContainerClient` and
  `PendingContainerSpawn` methods we want eagerly analyzed.
- Inside upstream's `Action` dispatcher (kept in this file, in
  upstream's position between `Application` and `setGtkEnv`): the
  desktop-notification default title `"Blueshell"` and icon
  `org.tunaos.blueshell`, and a block at the top of `reloadConfig` that
  sets `quiet_reload` from `opts.soft` or `pending_quiet_reload` (the
  quiet-reload state `window.zig` reads through `isQuietReload`). These
  are the dispatcher's only fork patches. Keep the dispatcher in this
  file: moving it to a fork-owned file turns every upstream edit to it
  into a hand-ported conflict.

**Why it can break:** upstream churns the actions array, the Private
struct, the startup sequence, and Ghostty-action handlers all
independently. Every release tends to touch this file.

**Resolution recipe:** treat the conflict as additions. Our entries
in the actions array are NEW names; if upstream renamed an existing
action ours still apply unchanged. Our Private struct additions go at
the end of the struct after upstream's fields. Smoke-test envs and
the comptime block are leaf additions — keep them.
Inside `Action`, take upstream's version of each handler, then re-apply
the two notification strings and the `reloadConfig` quiet-reload block.

---

## `src/apprt/gtk/class/window.zig` — HIGH risk

**What we changed:**

- Imports for `Container`, `gio`, `glib` already exist upstream — no
  new imports.
- Private struct gains `new_tab_button`, `new_tab_button_compact`,
  `menu_button` and `menu_button_compact` template-child bindings
  (existing widgets we needed to grab), a `tab_context_menu: *gio.Menu`
  field (bound with `bindTemplateChildPrivate`), and one
  `hamburger: window_menu.HamburgerMenu` field.
- The Ptyxis-style hamburger menu (menu model, System / Light / Dark
  style selector, zoom row) lives in the fork-owned
  `window_menu.zig`. `window.zig` keeps only the call sites:
  `priv.hamburger.init(...)` at the end of `init`,
  `hamburger.syncThemeSelectors()` in `propConfig` and
  `propMenuActive`, and `hamburger.setZoomText(...)` in
  `updateZoomLabel`.
- `init` gains an `initTabPaletteMenu` call, which builds the per-tab
  palette context menu.
- Actions array gains `new-tab-in-container`, `set-theme`, `zoom-in`,
  `zoom-out`, `zoom-reset`, `context-tab-palette`,
  `context-tab-palette-reset`, `fullscreen`, `unfullscreen`,
  `tab-overview` and `next-blocked-agent`, each with its `action*`
  handler.
- `refreshContainerMenu` builds a Gio.Menu from
  `Application.containerModel` and sets it on both split buttons.
- `spawnInContainerById` + `actionNewTabInContainer` + helpers
  (`PtsLibc` extern block, `smokeSpawnInContainer`).
- `actionNewTabInContainer` allocates a container spawn token, initiates
  the spawn transaction with `errdefer compat_fd.close(master_fd)`,
  and spawns the new tab page carrying `.container_spawn_token = token`.
  After tab creation, pending container metadata is applied to the
  freshly-selected `Adw.TabPage` and transaction resources are finalized.

**Patch size:** budgeted in `scripts/conflict-hotspots-budget.tsv`
(see UPSTREAM_SYNC.md pillar 3). New fork logic here goes in a
fork-owned file; the container spawn and palette code are the next
candidates to move.

**Why it can break:** upstream redesigns the new-tab dropdown, the
actions array, or the action wiring.

**Resolution recipe:** new actions in the array are additions. The
container-spawn logic is self-contained at the end of the file —
move it as a block if upstream restructured. The
`newTabPage` → `getSelectedPage` → setTitle/setIcon
sequence depends on `tab_view.setSelectedPage(page)` being called
synchronously by `newTabPage` (line ~484 currently). If upstream makes
new-tab async, this will need a signal handler on
`tab_view::page-attached`.

---

## `src/apprt/gtk/ui/1.4/window.blp` — MEDIUM risk

**What we changed:**

- Both compact and full `Adw.SplitButton`s for new-tab gained `id`
  attributes (`new_tab_button`, `new_tab_button_compact`).
- `main_menu` rewritten: added Theme section (3 items), Zoom section
  (3 items). The original sections (New Tab/Window, Tab Overview,
  Fullscreen, Preferences/Shortcuts/About) are preserved below.

**Why it can break:** upstream restyles the header or the menu.

**Resolution recipe:** add our Theme and Zoom sections to whatever
new menu structure upstream produced; keep the SplitButton IDs.

---

## `src/apprt/gtk/build/gresource.zig` — LOW risk

**What we added:** one entry `.{ .major = 1, .minor = 5, .name =
"preferences-window" }` so the build bundles our blueprint.

**Resolution recipe:** add the line. The build script reads this list
and finds the corresponding `ui/1.5/preferences-window.blp`.

---

## `src/apprt/surface.zig` + `src/termio/stream_handler.zig` — MEDIUM risk

**What we added:** OSC 7501 program status for the GTK app. `Message` gets
a `program_status` variant; `stream_handler.zig` answers the support query,
forwards reports, and reports new prompts and full resets. The payload and
record store are in the fork-owned `src/apprt/program_status.zig`.

**Why it can break:** upstream implements the parser and libghostty-vt
effect already, and may wire OSC 7501 into the app itself.

**Resolution recipe:** if upstream handles `.program_status` in the app,
prefer its plumbing and keep only the GTK presentation.

---

## `src/apprt/gtk.zig` — LOW risk

**What we added:** two test imports for fork-owned GTK-free modules.

**Resolution recipe:** keep the imports beside upstream's list.

---

## `src/termio/message.zig` + `src/termio/Thread.zig` — LOW risk

**What we added:** an `inject_output: WriteReq.Alloc` message variant
(message.zig) and its handler in the Thread message switch
(Thread.zig): free the buffer, call `io.processOutput(v.data)`. Used by
the per-tab palette OSC injection (`osc_palette.zig`).

**Why it can break:** upstream reshapes the Message union or the
Thread dispatch switch.

**Resolution recipe:** re-add the variant next to the `write_*`
members and the handler case next to `.write_alloc`; the handler body
is three lines and only depends on `processOutput` staying public.

**Upstreaming:** could ride along with issue #6's discussion — a
parser-injection message is broadly useful for embedders.

---

## `src/config/Config.zig` + `src/config.zig` — HIGH risk

**What we added:**

- `@"exit-action": ExitAction = .close` and the `ExitAction` enum, plus
  the `pub const ExitAction = Config.ExitAction;` re-export in
  `src/config.zig`.
- `@"agent-detect": RepeatableString`, `@"agent-notify": bool`,
  `@"agent-colors": bool` — the RFC #22 agent-awareness options.
  The `agent-detect` doc comment spells out the `matchAgent` rules
  (program name, interpreter script, `-m` module), so it runs longer
  than a one-line note.
- **A changed upstream default:** `@"window-theme"` was `.auto`, we ship
  `.system`, together with the rewritten doc comment above it.
- **Flatpak host config.** `loadDefaultFiles` now calls
  `loadFlatpakHostFiles` first (new fn right after it) and the
  template-creation check reads `!xdg_loaded and !host_loaded`. The
  logic lives in the new file `src/config/flatpak_host.zig`, imported
  as `flatpak_host` at the top of `Config.zig`.

**Why it can break:** `Config.zig` is upstream's central config struct
and one of the files upstream edits most often. Worse, the
`window-theme` patch is a *modification*, not an addition: a rebase can
drop it without producing a conflict at all. Upstream keeps `.auto`,
our line is gone, nothing fails, and the app silently stops following
the desktop light/dark preference.

**Resolution recipe:** the three additions are order-insensitive struct
fields — re-add them anywhere in the field list, keeping the doc
comments. Then explicitly re-check `@"window-theme"`: it must read
`.system`. Verify with `grep -n 'window-theme' src/config/Config.zig`
after every rebase, whether or not the file conflicted.

If `loadDefaultFiles` conflicts: keep upstream's body, then re-add the
`const host_loaded = try self.loadFlatpakHostFiles(alloc);` line before
the XDG load and the `and !host_loaded` in the non-macOS template
branch. Without it the Flatpak build silently stops reading
`~/.config/ghostty` (issue #117) — no compile error, no test failure
outside Flatpak.

---

## `src/config/theme.zig` — LOW risk

**What we added:** a `host_user` member of `Location` (between `user`
and `resources`; enum order is search priority), its `dir()` branch, and
the `flatpak_host` import. Lets user themes in the host's
`~/.config/ghostty/themes` resolve inside Flatpak.

**Resolution recipe:** re-add the enum member in that position and the
`.host_user` switch arm. `list_themes.zig` needs no change.

---

## `src/termio/shell_integration.zig` — HIGH risk

**What we added:** a `host_resource_dir: ?[]const u8` parameter on the
public `setup()` signature, threaded into `setupBash`, `setupZsh`,
`setupNushell`, and `setupXdgDataDirs` (fish/elvish) as a non-optional
`host_resource_dir: []const u8`. In each, the in-sandbox `resource_dir`
is used for the file-existence check and `host_resource_dir` for the
env value (`ENV`, `ZDOTDIR`, `XDG_DATA_DIRS`) — a Flatpak-only split,
because the subprocess may run outside the sandbox and needs a
host-accessible path. Without it the host shell can't find the
integration files; for zsh it is worse, since a bad `ZDOTDIR` makes zsh
skip the user's `~/.zshrc` entirely (issue #117 follow-up). The direct
unit tests pass the same dir twice; `zsh: host resources dir` and
`xdg: host resources dir` cover the split.

**Why it can break:** we changed a public function's parameter list, so
every upstream call site of `setup()` is a patch of ours too. Any
upstream change to `setup()`, `setupBash`, or the resource-dir plumbing
collides.

**Resolution recipe:** re-add the optional parameter last on `setup()`,
pass `host_resource_dir orelse resource_dir` down to all four helpers,
and keep the check-path/env-path split inside each. Fix up upstream
call sites and the in-file tests (same dir twice, plus the two
host-path tests).

**2026-10 upstream Io refactor:** upstream replaced `std.fs.*` file APIs
with `std.Io.Dir.*(global.io(), …)`, `EnvMap` with
`std.process.Environ.Map`, and deleted `src/os/env.zig`. Our
`setupBash`/`setupZsh`/`setupXdgDataDirs` splits had to be re-expressed
on the new calls (`openFileAbsolute`/`openDirAbsolute` take `global.io()`
first, `close` takes it too, `env.remove` is now
`env.swapRemove`); the new fork files `profile_store.zig`,
`config_bridge.zig`, and `flatpak_host.zig` needed the same port and —
being new files — never conflicted, so they fail at compile time
instead. After any rebase, grep fork-owned files for
`std.fs.openFileAbsolute`, `std.fs.max_path_bytes`, `getEnvMap`, and
`os/env.zig` imports. (Also: 0.16 `zig fmt` rejects a trailing `;`
after an if/else statement.)

**Upstreaming:** a sandbox-aware resource dir is not Blueshell-specific
— Ghostty's own Flatpak build has the same problem. Worth an upstream
issue.

---

## `src/apprt/gtk/class/tab.zig` + `src/apprt/gtk/ui/1.0/tab.blp` — MEDIUM risk

**What we added:**

- A `title-prefix` property on `Tab` (Ptyxis-style, e.g. a container
  name followed by " · "), prepended to the computed title unless a
  title override is set.
- The agent-state badge: per-tab idle / working / blocked / done / failed
  indicator, its icons, and the needs-attention pulse (RFC #22). The tab
  takes the most urgent state of its panes and recomputes on tree changes.
- `tab.blp` threads `template.title-prefix` into the `computed_title`
  bind expression's argument list.

**Why it can break:** upstream reshapes `computed_title` or its bind
arguments; the `.blp` bind list is positional, so an upstream argument
added or removed silently changes what our prefix binds to.

**Resolution recipe:** re-add the property and the badge, then check
the `computed_title` bind in `tab.blp` argument by argument against the
Zig signature — a mismatch here compiles and fails at runtime.

---

## `src/apprt/gtk/class.zig` — LOW risk

**What we added:** one re-export line,
`pub const ContainerClient = @import("class/container_client.zig").Client;`,
and two test-collection imports in the `test {}` block
(`_ = @import("build/gresource.zig");` and `_ = @import("build/info.zig");`).

**Resolution recipe:** re-add the re-export line next to the other class
re-exports, and keep the `test {}` imports.

---

## `src/apprt/gtk/desktop_notifications.zig` — LOW risk

**What we changed:** The fallback notification title is `Blueshell` (not
`Ghostty`) and the icon is `org.tunaos.blueshell`. Upstream moved
desktop notifications into this file in the 2026-12-04 sync; before that
the same branding lived in `Surface.sendDesktopNotification`.

**Resolution recipe:** Take upstream's logic, then re-apply the two
branding strings.

---

## `.github/workflows/lib-docs.yml` + `.github/workflows/release-lib-vt.yml` — LOW risk

**What we changed:** Nothing; we deliberately do not carry these. They
are upstream's libghostty-vt docs/release pipelines (Vercel, signing
secrets) and do not apply to Blueshell. They first appeared in the
2026-12-04 sync. Upstream expanded both pipelines in the 2026-12-21 sync;
their removal budgets are updated to match.

**Resolution recipe:** On a merge or rebase they arrive as new files;
drop them (`git rm`) and keep the budget entry deleting them.

---

## `.gitignore` — LOW risk

**What we added:** `zig-pkg/` to keep the vendored package cache out
of commits.

---

## `build.zig.zon` — LOW risk

**What we changed:** `.version` is ours, not upstream's. It must equal
the `vX.Y.Z` release tag exactly — the build panics on tagged builds
otherwise. Upstream bumps it on their own cadence (`1.3.2-dev`, …);
we set it deliberately per Blueshell release (currently `1.3.1`, the
Ghostty release we match).

**Resolution recipe:** on conflict, keep OUR `.version` line. Never take
upstream's `-dev` version, or the next tagged Flatpak build aborts.
(`minimum_zig_version` is upstream's to bump — take theirs.)

---

## `AGENTS.md` — LOW risk

**What we changed:** Added one pointer line under "Issue and PR Guidelines"
to `FORK_AGENTS.md` (fork-owned), which holds Blueshell's issue/PR rules and
the `## Working alongside Hive` section. The only other patch is upstream's
FreeBSD VM test line.

**Why it can break:** Upstream updates agent instructions or formatting, or
appends its own section at the end of the file.

**Resolution recipe:** Take upstream's text, then keep our pointer line to
`FORK_AGENTS.md`. Never put fork rules back into `AGENTS.md`.

---

## `CONTRIBUTING.md` — LOW risk

**What we added:** The `## Contribute compute — no code needed` section
(linking to `https://hub.tunaos.org/#contribute`) and the
`<!-- hive-contribute-plea -->` comment.

**Why it can break:** Upstream rewrites intro sections or contribution policies.

**Resolution recipe:** Preserve the contribute compute section above
"The Critical Rule".

---

## `HACKING.md` — MEDIUM risk

**What we changed:** Rewrote the top half for Blueshell development:
introduced the `ptyxis-port` branch, building with GTK/libadwaita and Ptyxis
agent dependencies, the testing architecture, and the contribute-compute appeal,
while delegating the remainder to upstream's developer guide. The CI workflow
tables carry one row per fork workflow (scripts/check-conflict-hotspots.sh
requires it), such as Autorelease.

**Why it can break:** Upstream updates build commands, dependencies, or
document layout.

**Resolution recipe:** Preserve Blueshell-specific building and architecture
notes at the top; incorporate any upstream build system updates below.

---

## `README.md` — MEDIUM risk

**What we changed:** Complete rebranding from Ghostty to Blueshell: title,
description, screenshots, container integration features, Flatpak installation
commands from the TunaOS repository, and development instructions. Also a
"Which upstream fixes does this build have?" pointer to the release provenance
section and the roadmap's release contract (blueshell#296).

**Why it can break:** Upstream rewrites README badges, download links, or
feature matrices.

**Resolution recipe:** Keep Blueshell branding, features, screenshots, and
installation instructions.

---

## `flatpak/com.mitchellh.ghostty-debug.yml` — LOW risk

**What we changed:** Renamed upstream's debug manifest to
`flatpak/org.tunaos.blueshell-debug.yml` (`app-id: org.tunaos.blueshell-debug`,
dropped `rename-icon`, added `--own-name`/`--talk-name=org.tunaos.blueshell-debug`,
`-Dapp-id=org.tunaos.blueshell`, and `--filesystem=home:ro` for host
`~/.config/ghostty`).

**Why it can break:** Upstream updates or re-adds `flatpak/com.mitchellh.ghostty-debug.yml`.

**Resolution recipe:** Keep this file deleted; Blueshell's debug manifest
lives at `flatpak/org.tunaos.blueshell-debug.yml`.

---

## `flatpak/com.mitchellh.ghostty.yml` — LOW risk

**What we changed:** Removed upstream's stock manifest in favor of the
repo-owned pinned manifest in `flatpak/ghostty-stock/com.mitchellh.ghostty.yml`
(issues #105, #117).

**Why it can break:** Upstream changes or adds files in `flatpak/`.

**Resolution recipe:** Keep this file deleted; Blueshell manages stock
Ghostty flatpak packaging under `flatpak/ghostty-stock/`.

---

## `.github/workflows/clean-artifacts.yml` — LOW risk

**What we changed:** Set workflow-level `permissions: contents: read` and
granted `actions: write` only on the `remove-old-artifacts` job (#183) so the
artifact cleanup action can run.

**Resolution recipe:** Keep the read-only top-level block and the job-level
`actions: write`.

---

## `.github/workflows/flatpak.yml` + `.github/workflows/publish-tag.yml` + `.github/workflows/snap.yml` — LOW risk

**What we changed:** Added a top-level `permissions: contents: read` block
(#163). The same block was added to most other inherited workflows listed
here. `flatpak.yml` also updates `bundle:` and `manifest-path:` to
`org.tunaos.blueshell` / `dist/flatpak/org.tunaos.blueshell.yml`.

**Resolution recipe:** Keep the top-level read-only `permissions` block when
taking upstream changes to these workflows, and keep `flatpak.yml` pointing
at `org.tunaos.blueshell`.

---

## `.github/workflows/milestone.yml` — LOW risk

**What we changed:** Switched `runs-on` from upstream's custom
`namespace-profile-ghostty-sm` to standard GitHub-hosted `ubuntu-latest`, added
`timeout-minutes: 10`, and added PR concurrency group. #297: disabled the
`pull_request_target` trigger and guarded `update-milestone` to
`ghostty-org/ghostty`.

**Resolution recipe:** Retain `runs-on: ubuntu-latest`, timeout, and
concurrency settings, the commented-out trigger and the repository guard.

---

## `.github/workflows/nix.yml` + `.github/workflows/update-colorschemes.yml` — LOW risk

**What we changed:** Updated `cachix/install-nix-action` to v31.11.3.

**Resolution recipe:** Keep compatible action pin. The 2026-12-21 sync kept
the fork's version of these guarded workflows; on conflict, keep the fork's side.

---

## `.github/workflows/release-tag.yml` — LOW risk

**What we changed:** Removed the tag push trigger so upstream's macOS signing
pipeline (Sparkle, notarization, Sentry, R2) does not run on Blueshell releases
(which ship via `publish-flatpak.yml`), and updated `cachix/install-nix-action`.

**Resolution recipe:** Keep tag trigger commented out on upstream macOS release
flow. The 2026-12-21 sync kept the
fork's version of this guarded workflow; on conflict, keep the fork's side.

---

## `.github/workflows/release-tip.yml` — LOW risk

**What we changed:** Updated `cachix/install-nix-action` to v31.11.3 and
maintained rolling release packaging for Blueshell.

**Resolution recipe:** Retain updated action pins. The 2026-12-21 sync kept the
fork's version of this guarded workflow; on conflict, keep the fork's side.

---

Guard-only edits (#297): a header comment on `flatpak.yml`, `nix.yml`,
`publish-tag.yml`, `snap.yml`, `release-tag.yml`, `release-tip.yml` and
`update-colorschemes.yml` says why the guarded upstream workflow is kept.
Keep the comments on conflict; they are the inventory.

---

## `.github/workflows/test.yml` — MEDIUM risk

**What we changed:** Switched runners from custom Namespace profiles to
standard GitHub-hosted `ubuntu-latest`, updated `cachix/install-nix-action` pins,
and bypassed macOS signing and upstream secret-dependent jobs. #297: the
`required` aggregate job is guarded with
`github.repository == 'ghostty-org/ghostty' && always()`.

**Why it can break:** Upstream frequently updates `test.yml` test matrices,
dependencies, or runner configurations.

**Resolution recipe:** Retain standard runner (`ubuntu-latest`) assignments and
action versions. The 2026-12-21 sync kept the
fork's version of this guarded workflow; on conflict, keep the fork's side.

---

## `.github/workflows/vouch-check-issue.yml` + `.github/workflows/vouch-check-pr.yml` + `.github/workflows/vouch-manage-by-discussion.yml` + `.github/workflows/vouch-manage-by-issue.yml` + `.github/workflows/vouch-sync-codeowners.yml` — LOW risk

**What we changed:** Switched `runs-on` from `namespace-profile-ghostty-xsm` to
`ubuntu-latest`, added `timeout-minutes: 10`, updated
`actions/create-github-app-token` to v3.3.0, and added a concurrency group to
`vouch-check-pr.yml`. Added a two-line header comment (#297) and
`if: github.repository == 'ghostty-org/ghostty'` on each file's single job:
Blueshell does not use vouch (governance: BDFL).

**Resolution recipe:** Retain `runs-on: ubuntu-latest`, `timeout-minutes`,
concurrency, updated action pins, the header comment and the job `if:` guard.
---

## `src/apprt/gtk/class/Overrides.zig` — MEDIUM risk

**What we added:** `container_spawn_token: ?u64 = null` plus its entry
in `Overrides.none` (#174). The token hands a freshly created surface
the claim to a stashed container-spawn transaction (master fd and
title/icon metadata). Unit tests for `parse` sit at the end of the file.

**Why it can break:** upstream changes the `Overrides` fields, the
`parse` function, or any `newTabPage` call site — every `Overrides`
literal must keep compiling, and new call sites that should carry a
spawn token need the field threaded through.

**Resolution recipe:** keep the `container_spawn_token` field and its
`none` entry; thread it through any new `Overrides` literals or
`newTabPage`/`newTabForWindow` call sites upstream adds. Keep the tests at
the end of the file, and update them if upstream changes what `parse` accepts.

---

## `src/apprt/gtk/class/split_tree.zig` — MEDIUM risk

**What we added:** pass `.container_spawn_token` through when creating
the surface (#174), so splits of a container-spawned tab keep the token.

**Why it can break:** upstream refactors surface creation in `SplitTree`.

**Resolution recipe:** keep the field passthrough alongside the other
`overrides.*` fields.

---

## `src/main_ghostty.zig` — LOW risk

**What we added:** import `WorkerLifecycle` in the `test` block (#187).

**Why it can break:** upstream renames test files or reshuffles the
test block.

**Resolution recipe:** keep the import; drop it if upstream absorbs the
worker-lifecycle tests.

---

## `.github/pinact.yml` — LOW risk

**What we changed:** removed the `ignore_actions` exception for
`DeterminateSystems/nix-installer-action`, so pinact pins it like every
other action (#188).

**Why it can break:** upstream edits `pinact.yml`.

**Resolution recipe:** keep the exception removed; resolve any pin-SHA
drift by re-running pinact. (Workflow files' place in this map is
otherwise still open — see issue #55.)

---

## `.github/dependabot.yml` — LOW risk

**What we changed:** added `cooldown: default-days: 7` to the
`github-actions` entry, so Dependabot waits 7 days before it takes a new
action release.

**Why it can break:** upstream edits `dependabot.yml`.

**Resolution recipe:** keep the cooldown block.

---

## `.github/workflows/actions.lock` — LOW risk

**What we added:** the GitHub Actions lockfile (`gh actions-lock`). Our
workflows use exact tag refs, such as `actions/checkout@v7.0.1`, and the
lockfile pins each tag to a commit. `actions-security.yml` fails when the
lockfile does not match the workflows. Inherited workflows also carry
zizmor fixes and inline `# zizmor: ignore[...]` comments.

**Why it can break:** upstream workflows pin actions to commit SHAs, so
each sync conflicts on `uses:` lines.

**Resolution recipe:** take our tag refs, keep the zizmor changes, then
run `gh actions-lock` and commit the updated lockfile.

---

## Files we DON'T touch (assert this on rebase)

- `src/main.zig`
- `src/build.zig`
- Anything in `src/terminal/`, `src/font/`, `src/renderer/`
- `src/input/`

`src/config/` used to be on this list. It is not true and has not been
since `40068cc` — see the `Config.zig` hotspot above. The entry is kept
here as a note rather than deleted silently, because a resolver who
remembers the old rule needs to be told it changed.

If upstream-sync produces conflicts in any of those, something is
wrong — either an accidental edit, or upstream refactored a callee we
depend on. Investigate before resolving.

---

## `src/build/Config.zig` + `src/build/SharedDeps.zig` + `src/build/GhosttyDist.zig` + `src/apprt/gtk/build/info.zig` + `src/build/GhosttyResources.zig` + `src/apprt/gtk/ipc/new_tab.zig` + `src/apprt/gtk/ipc/new_window.zig` + `src/apprt/gtk/ipc/toggle_quick_terminal.zig` + `src/cli/new_tab.zig` + `src/cli/new_window.zig` — LOW risk

**What we changed:** Added the `-Dapp-id` build option in `src/build/Config.zig`
(default `org.tunaos.blueshell`, validated via `isValidAppId`, exported via
`build_options.app_id`). `src/apprt/gtk/build/info.zig` derives
`base_application_id`, `application_id`, `resource_path`, and `object_path`
from `build_options.app_id`; `src/build/SharedDeps.zig` passes `app_id` to
`generate_gresource_xml` (`src/build/GhosttyDist.zig` forwards `cfg.app_id`);
`src/build/GhosttyResources.zig` derives `app_id` for the generated desktop,
D-Bus, systemd, and metainfo files from `cfg.app_id`; and the `ipc/*` and
`cli/new_*.zig` doc comments show `org.tunaos.blueshell`
(`/org/tunaos/blueshell`). `gresource.zig` keeps Ghostty's artwork under the
upstream icon name (not licensed to Blueshell); `window.zig`'s About dialog
names Blueshell while `window.zig` and `inspector_window.zig` (`setIconName`)
plus `inspector-window.blp` keep `com.mitchellh.ghostty` for the embedded
window icon.

**Why it can break:** upstream edits `Config.zig`, `SharedDeps.zig`,
`GhosttyDist.zig`, `info.zig`, or `GhosttyResources.zig`, or adds another
use of the id.

**Resolution recipe:** keep `-Dapp-id` (default `org.tunaos.blueshell`) in
`Config.zig`, the `build_options` wiring in `SharedDeps.zig` / `GhosttyDist.zig`
/ `info.zig`, and `cfg.app_id` in `GhosttyResources.zig`; take upstream's
other changes. Grep for `com.mitchellh.ghostty` afterwards: only the embedded
icon name (plus `inspector-window.blp`), tests for `-Dapp-id=com.mitchellh.ghostty`,
the bundle id, the i18n domain, and the stock-Ghostty manifests should match.

---

## `nix/tests.nix` — LOW risk

**What we changed:** the NixOS VM tests name the debug build by its
Blueshell id: the `app-org.tunaos.blueshell-debug.service` user unit and
the `org.tunaos.blueshell-debug` window class replace the
`com.mitchellh.ghostty-debug` names (7 lines changed, 14 added+deleted).

**Why it can break:** upstream edits the same test lines or adds a
test that names the application id.

**Resolution recipe:** keep the Blueshell id; take upstream's other
changes. Grep `nix/tests.nix` for `com.mitchellh.ghostty` afterwards.

---

## `nix/package.nix` — LOW risk

**What we changed:** `installCheckPhase` globs
`share/applications/org.tunaos.blueshell*.desktop` instead of
`com.mitchellh.ghostty*.desktop` to match the installed desktop file
name (1 line changed, 2 added+deleted).

**Why it can break:** upstream edits `installCheckPhase` or changes
the desktop file check.

**Resolution recipe:** keep `org.tunaos.blueshell*.desktop`; take
upstream's other changes.
