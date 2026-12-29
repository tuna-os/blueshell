# Blueshell — Container-native terminal for GNOME

**Blueshell** is a container-oriented terminal emulator for GNOME, combining the Ptyxis-style user experience with the Ghostty rendering engine. It brings first-class container support (Toolbox, Distrobox, Podman) together with Ghostty's high-performance HarfBuzz text rendering, Kitty graphics protocol, OSC 8 hyperlinks, GPU acceleration, and splits — packaged in Ptyxis's polished GNOME interface.

App ID: `org.tunaos.blueshell`

---

<!-- hive-contribute-plea: donated-compute appeal, keep in sync across repos -->
## Contribute compute — no code needed

**[Donate time with your AI CLI](https://hub.tunaos.org/#contribute).**

Your machine runs one task at a time using your signed-in AI coding CLI.
The relay alternates between eligible **School** (OS) and **Reef** (apps)
hives after each task. If one hive has no work, the other can continue.

The guide covers prerequisites, verified `just` setup, credentials, provider
costs, and how to stop with Ctrl+C. Your subscription quota or API charges apply.
Never post account credentials or API keys in issues or pull requests.

## What makes it different

| | Blueshell |
| --- | --- |
| **Renderer** | Ghostty — HarfBuzz, GPU-accelerated, Kitty graphics, OSC 8 hyperlinks, ligatures |
| **Container integration** | First-class — spawn shells in Toolbox / Distrobox / Podman from the new-tab menu via `ptyxis-agent` |
| **Profiles** | Ptyxis-style per-profile config snapshots — palette, font, opacity, cursor, command, scrollback |
| **Preferences window** | Full Ptyxis-style UI — palette picker, font, cursor, scrollback, window theme, shell integration, notifications |
| **Light / dark** | Follows the desktop light/dark preference out of the box; the Ptyxis-style System / Light / Dark picker in the main menu overrides it |
| **Agent awareness** | Tab badges for programs that report their status ([OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)), with screen-based guessing for other agents (opt-in via `agent-detect`) — idle / working / blocked / done / failed, desktop notifications, blocked-tab tint, "Next Blocked Agent" |
| **Splits / tabs** | Ghostty splits + tab overview |
| **Command palette** | Ghostty fuzzy command palette |
| **Desktop** | GNOME / Libadwaita, Wayland + X11 |

---

## Installation

### FlatPark (recommended)

Blueshell is on [FlatPark](https://flatpark.org/apps/org.tunaos.blueshell),
which repackages the x86_64 and aarch64 tarballs of each release. FlatPark apps
use Flathub runtimes, so add both remotes:

```sh
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists flatpark https://dl.flatpark.org/flatpark.flatpakrepo
flatpak install flatpark org.tunaos.blueshell
```

Updates then arrive through normal `flatpak update`, a little after each
release. TunaOS no longer uses its old `tuna-os` remote
(`tunaos.org/flatpak`). If you installed Blueshell from it, install it again
from FlatPark with `flatpak install --reinstall flatpark org.tunaos.blueshell`.
The app is listed on [tunaos.org](https://tunaos.org/) alongside the other
TunaOS apps.

### Which upstream fixes does this build have?

Blueshell is a rebase-based fork, so the release notes are the answer. The
**Build provenance** section of a release records the upstream Ghostty base
commit, the fork commit, and the fork branch. It is generated from the build's
git tree and verified by the release workflow, not typed by hand.

### Flatpak bundle — direct download

The same builds are attached to the rolling
[`tip`](https://github.com/tuna-os/blueshell/releases/tag/tip) release, so
these URLs always serve the newest `ptyxis-port` build:

```sh
# x86_64
curl -LO https://github.com/tuna-os/blueshell/releases/download/tip/blueshell-x86_64.flatpak
flatpak install --user --reinstall blueshell-x86_64.flatpak

# aarch64
curl -LO https://github.com/tuna-os/blueshell/releases/download/tip/blueshell-aarch64.flatpak
flatpak install --user --reinstall blueshell-aarch64.flatpak
```

Bundles installed this way don't auto-update — re-run the commands, or use the
remote above.

Every release's notes name the exact upstream Ghostty commit the build is
rebased on, so you can see which upstream fixes it contains:

- [`tip`](https://github.com/tuna-os/blueshell/releases/tag/tip) (rolling) and
  each [`v*` release](https://github.com/tuna-os/blueshell/releases) have a
  **Build provenance** section and a `blueshell-*-provenance.json` asset.
- The upstream base links to the upstream commits that have landed since it.
  [`ROADMAP.md`](ROADMAP.md) Gate 2 explains the release contract.

### Flatpak — build from source

```sh
flatpak-builder --install --user build-dir flatpak/org.tunaos.blueshell.yml
```

### Build from source

Requires Zig 0.17.x (or the minimum version declared in `build.zig.zon`) and the GTK4/Libadwaita development stack.

#### Dependencies by distribution

**Fedora 43+:**
```sh
sudo dnf install blueprint-compiler gtk4-layer-shell-devel libadwaita-devel meson
```

**Ubuntu / Debian:**
```sh
sudo apt install libgtk-4-dev libadwaita-1-dev blueprint-compiler meson gettext libxml2-utils
```
*Note for Ubuntu/Debian:* If `libgtk4-layer-shell-dev` is not packaged in your release (e.g. Ubuntu 24.04), add `-fno-sys=gtk4-layer-shell` to the `zig build` command to build the vendored copy. Also ensure `blueprint-compiler` is version 0.20 or newer (on older distros, clone from upstream or install via pip/flatpak).

**Arch Linux:**
```sh
sudo pacman -S gtk4 gtk4-layer-shell libadwaita blueprint-compiler meson
```

**openSUSE (Tumbleweed / Leap):**
```sh
sudo zypper install gtk4-devel libadwaita-devel blueprint-compiler meson
```
*Note for openSUSE:* If `gtk4-layer-shell-devel` is unavailable (e.g. on Leap), pass `-fno-sys=gtk4-layer-shell` to `zig build`.

#### Building

```sh
# Download Zig 0.17.x from https://ziglang.org/download/ and put on PATH

git clone https://github.com/tuna-os/blueshell
cd blueshell
zig build -Dapp-runtime=gtk -Doptimize=ReleaseFast
# Binary at zig-out/bin/ghostty
```

See [HACKING.md](HACKING.md) for the full developer guide including the debug build workflow.
Also see [TESTING.md](TESTING.md) for the test architecture (unit, integration,
UI smoke, screenshot walkthrough), [UPSTREAM_SYNC.md](UPSTREAM_SYNC.md) for how
the fork tracks upstream Ghostty, and
[docs/TUNA_OS_PROMOTION.md](docs/TUNA_OS_PROMOTION.md) for the tuna-os
promotion + Flatpak remote plan.

---

## Container integration

Blueshell detects running Toolbox and Distrobox containers at startup and lists them in the new-tab menu. Selecting a container spawns a shell inside it via `ptyxis-agent`, which handles the D-Bus socket and PTY handoff.

Agent resolution order:

1. `PTYXIS_AGENT` environment variable
2. `/app/libexec/ptyxis-agent` (Flatpak bundle)
3. A sibling binary next to the `ghostty` executable

No extra configuration needed — if you have Toolbox or Distrobox installed, containers appear automatically.

### VM and cluster targets (opt-in)

Beyond containers, the agent can list VM and cluster shells in the new-tab
menu. These are **off by default**; opt in with a comma list in
`BLUESHELL_VM_PROVIDERS` (e.g. in `~/.profile`):

```sh
export BLUESHELL_VM_PROVIDERS=lima,incus        # or: all
```

| Provider | Needs on PATH | Opens a shell via |
| --- | --- | --- |
| `lima` | `limactl` | `limactl shell <name>` |
| `incus` | `incus` | `incus exec <name> --` |
| `libvirt` | `virsh` | `virsh console <domain>` (serial console; exit with `Ctrl+]`) |
| `kubernetes` | `kubectl` | `kubectl exec -it <pod> [-c <container>] --` (current context/namespace) |
| `kubevirt` | `virtctl` + `kubectl` | `virtctl console -n <ns> <vmi>` |
| `corral` | `corral` | VMs: `corral ssh <name>` · containers: `corral ct console <name>` ([tuna-os/corral](https://github.com/tuna-os/corral)) |

Only running instances are listed; a provider whose tool is missing is
skipped silently. Enumeration happens at agent startup (restart the app to
pick up new VMs).

NSL is not currently supported; see the [NSL provider evaluation](docs/nsl-provider-evaluation.md)
for the compatibility probe and remaining work.

---

## Program status

A program that sends [OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)
gets a tab badge with no configuration, including inside containers and over
SSH. To try it:

```sh
printf '\033]7501;state=blocked:kind=permission:app=demo\033\\'; sleep 10
```

A tab with several panes shows the most urgent one. Set `agent-notify = true`
for desktop notifications and `agent-colors = true` to tint blocked panes.

---

## Profile system

Profiles are Ghostty config file snapshots stored in:

```
~/.config/ghostty/config                  ← active config Ghostty reads
~/.config/ghostty/profiles/<name>.config  ← named snapshots
~/.config/ghostty/profiles/.active        ← name of the currently active profile
```

**Switching** a profile copies the snapshot over the active config and triggers a live reload. **Saving** overwrites the snapshot from the current active config.

The per-profile editor (accessible from Preferences → Profiles → Edit…) lets you configure per-profile:

- Palette (full 244-palette picker)
- Font family, size, thicken
- Background opacity, cursor opacity
- Bold is bright
- Custom command, exit action, tab title prefix
- Backspace/Delete key compatibility
- Scrollback limit

---

## Preferences

Open from the main (hamburger) menu → **Preferences**. It has no default
shortcut; `Ctrl+,` opens the config file instead (see below).

**Appearance**
- Palette picker (244 palettes from the Gogh collection)
- Background transparency + blur
- Font family/size/thicken
- Line spacing, column spacing
- Cursor shape (block / hollow block / I-beam / underline), blinking, opacity

**Behavior**
- Tab bar visibility + position + wide tabs
- Window save state (restore on next launch)
- Mouse hide while typing, copy-on-select
- Scrollbar, scroll on keystroke/output, scrollback limit
- Shell integration
- Notify on command finish, desktop notifications
- Confirm before closing

**Shortcuts**
- Live list of active keybindings from the current config
- Quick access to open the config file or reload config

**Profiles**
- Create, switch, save, delete profiles
- Open the per-profile editor

---

## Key bindings (defaults)

| Action | Binding |
| --- | --- |
| New tab | `Ctrl+Shift+T` |
| Close tab | `Ctrl+Shift+W` |
| Next / previous tab | `Ctrl+Tab` / `Ctrl+Shift+Tab` |
| Split right / down | `Ctrl+Shift+O` / `Ctrl+Shift+E` |
| Zoom in / out | `Ctrl+=` / `Ctrl+-` |
| Command palette | `Ctrl+Shift+P` |
| Open config file | `Ctrl+,` |
| Reload config | `Ctrl+Shift+,` |
| Search | `Ctrl+Shift+F` |

All keybindings are configurable via `keybind = trigger=action` in `~/.config/ghostty/config`.

---

## Configuration

Blueshell uses Ghostty's standard config format at `~/.config/ghostty/config`. All [Ghostty config options](https://ghostty.org/docs/config) are supported. Changes are applied live via Preferences or by editing the file and pressing `Ctrl+Shift+,`.

---

## Credits

- **[Ghostty](https://ghostty.org)** by Mitchell Hashimoto — terminal emulation engine, renderer, GTK apprt
- **[Ptyxis](https://gitlab.gnome.org/chergert/ptyxis)** by Christian Hergert — UI design, container integration, palette collection, profile system design
- **Blueshell** ports Ptyxis's UI into Ghostty's GTK apprt as Zig

License: MIT (matching upstream Ghostty; vendored `ptyxis-agent` is GPL-3.0-or-later — see [LICENSE](LICENSE) and [third_party/ptyxis-agent/PROVENANCE.md](third_party/ptyxis-agent/PROVENANCE.md))
