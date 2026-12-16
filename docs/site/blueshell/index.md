---
sidebar_position: 1
sidebar_label: "Blueshell"

status: unknown
---

**A container-native terminal for GNOME — the Ghostty engine with the Ptyxis experience**

Blueshell is a fork of [Ghostty](https://ghostty.org) with
[Ptyxis](https://gitlab.gnome.org/chergert/ptyxis)'s features ported in. It
pairs Ghostty's GPU-accelerated terminal engine with the container-first
workflow Ptyxis pioneered for GNOME: Toolbox, Distrobox, and Podman
containers appear straight in the new-tab menu, profiles snapshot your
whole configuration, and a full Ptyxis-style preferences window drives
Ghostty's config live — no config-file editing required (though it's
still just `~/.config/ghostty/config` underneath, and always editable).

![GNOME 47+](https://img.shields.io/badge/GNOME-47%2B-blue)
![Zig](https://img.shields.io/badge/Zig-0.17-f7a41d)
![License: MIT](https://img.shields.io/badge/License-MIT-blue)

## Features

**From the Ghostty engine:**

- **GPU-accelerated rendering** — HarfBuzz shaping, ligatures, fast scrollback
- **Kitty graphics protocol** — inline images in the terminal
- **OSC 8 hyperlinks**, splits, tab overview, fuzzy command palette
- **Standard Ghostty configuration** — every [Ghostty config option](https://ghostty.org/docs/config) works

**Ported from Ptyxis:**

- **Container tabs** — running Toolbox / Distrobox / Podman containers listed in the new-tab menu; one click opens a shell inside, via the ptyxis-agent PTY handoff

**TunaOS extras:**

- **[Corral](https://github.com/tuna-os/corral) integration** — running corral VMs and containers appear as spawn targets (`corral ssh` / `corral ct console`), alongside opt-in Lima, LibVirt, Incus, Kubernetes, and KubeVirt providers (`BLUESHELL_VM_PROVIDERS=corral,…`)
- **Profiles** — named snapshots of your full configuration with live switching and a per-profile editor (command, font, palette, opacity, cursor, scrollback, key compatibility)
- **Preferences window** — palette picker (244 palettes from the Gogh collection), font, cursor, scrolling, bells, notifications, shell integration, active-keybinding list with capture-to-rebind
- **Hamburger menu** — Ptyxis's theme swatches (system/light/dark) and zoom row
- **Libadwaita UI** — Wayland and X11, light and dark

## Installing

Released builds are on [FlatPark](https://flatpark.org/apps/org.tunaos.blueshell)
for x86_64 and aarch64. FlatPark apps use Flathub runtimes, so add both remotes:

```bash
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists flatpark https://dl.flatpark.org/flatpark.flatpakrepo
flatpak install flatpark org.tunaos.blueshell
```

TunaOS no longer uses its old `tuna-os` remote (`tunaos.org/flatpak`), and
nothing publishes to it any more. If you installed Blueshell from it, install
it again from FlatPark with
`flatpak install --reinstall flatpark org.tunaos.blueshell`.

`.github/workflows/publish-flatpak.yml` still pushes an OCI image to
`ghcr.io/tuna-os/blueshell` on every push to `ptyxis-port`.

## Building

### Option A: Flatpak (recommended for testing)

```bash
flatpak-builder --install --user build-dir flatpak/org.tunaos.blueshell.yml
```

### Option B: Native Zig build

Requires Zig 0.17.x and the GTK4/libadwaita stack (blueprint-compiler ≥ 0.20):

```bash
# Fedora 43+ (host or toolbox):
sudo dnf install blueprint-compiler gtk4-layer-shell-devel libadwaita-devel

zig build -Dapp-runtime=gtk -Doptimize=ReleaseFast
# Binary at zig-out/bin/ghostty
```

See [HACKING.md](https://github.com/tuna-os/blueshell/blob/ptyxis-port/HACKING.md)
for the full developer guide.

## Development

Blueshell is maintained as a patch-set on top of upstream Ghostty:

- **Upstream tracking** — a weekly CI rebase onto `ghostty-org/ghostty:main` opens a PR (clean) or a conflict issue with per-file resolution recipes; see [UPSTREAM_SYNC.md](https://github.com/tuna-os/blueshell/blob/ptyxis-port/UPSTREAM_SYNC.md)
- **Testing** — unit + integration suites that re-parse everything the preferences UI writes with Ghostty's real config parser, a headless UI smoke test, and an automated screenshot walkthrough uploaded as a CI artifact; see [TESTING.md](https://github.com/tuna-os/blueshell/blob/ptyxis-port/TESTING.md)
- **Fork-first layout** — Ptyxis features live in new files (`src/apprt/gtk/class/preferences_*.zig`, `profile_*.zig`, vendored `ptyxis-agent`) so upstream rebases stay small

## Credits

Blueshell exists because of two excellent projects, and is a fork of one
carrying the ideas of the other:

- **[Ghostty](https://ghostty.org)** by Mitchell Hashimoto — the terminal
  itself: emulation core, GPU renderer, GTK application runtime, splits,
  command palette. Blueshell is a downstream fork of Ghostty.
- **[Ptyxis](https://gitlab.gnome.org/chergert/ptyxis)** by Christian
  Hergert — the container-first UX this fork ports in: the container
  provider agent, profile system design, preferences layout, palette
  collection, and the container symbolic icons.

Blueshell is not affiliated with or endorsed by either project. Please
report Blueshell bugs to
[tuna-os/blueshell](https://github.com/tuna-os/blueshell/issues), never
upstream.

## License

MIT — matching upstream Ghostty (see [LICENSE](https://github.com/tuna-os/blueshell/blob/ptyxis-port/LICENSE)). Vendored components retain their respective upstream licenses (e.g. `third_party/ptyxis-agent` is GPL-3.0-or-later; see [`third_party/ptyxis-agent/PROVENANCE.md`](https://github.com/tuna-os/blueshell/blob/ptyxis-port/third_party/ptyxis-agent/PROVENANCE.md)).

## Related

- [Ghostty](https://ghostty.org) — the upstream terminal this forks
- [Ptyxis](https://gitlab.gnome.org/chergert/ptyxis) — the GNOME container terminal whose features are ported here
- [FlatPark](https://flatpark.org/apps/org.tunaos.blueshell): where released builds are published
