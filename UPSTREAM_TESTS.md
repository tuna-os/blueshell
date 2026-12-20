# Upstream test-suite coverage (Gate 1 drift detection)

Upstream's `.github/workflows/test.yml` stays inherited and guarded to
`ghostty-org/ghostty` (it needs `namespace-profile-*` runners, Cachix and
`nix develop`). The fork-owned `.github/workflows/upstream-tests.yml` runs the
feasible Linux/GTK subset on GitHub-hosted Ubuntu 24.04 runners. It runs on
`workflow_dispatch`,
`pull_request` for `upstream-sync/*` heads or the `upstream-sync` label, and a
weekly Monday schedule that tests `ptyxis-port`. Sync PRs opened by
`upstream-sync.yml` use `GITHUB_TOKEN`, which never fires `pull_request`, so
they are covered by the weekly run and manual dispatch (per-sync-PR coverage,
e.g. via `workflow_run`, is a follow-up). Superseded runs are cancelled.

Tracking: [#295](https://github.com/tuna-os/blueshell/issues/295).

## Running here

| Upstream job | Where it runs |
|---|---|
| `test`, `test-simd`, `test-sentry-linux`, `test-i18n`, `build-linux-libghostty`, `build-flatpak` | `upstream-tests.yml` `test-core` (default `zig build test` also in `zig-test.yml`) |
| `test-gtk` | `test-gtk` (x11 × wayland matrix) |
| `build-linux` | `ptyxis-tests.yml` (x86_64), `build-linux-arm64` |
| `test-lib-vt`, `test-lib-vt-pkgconfig`, `build-cmake`, `build-dist-lib-vt`, `test-pkg-linux`, `test-fuzz-libghostty`, `test-esctest` (report-only), `zig-fmt` | `test-lib-vt` |

## Not run, with blockers

| Upstream job / step | Blocker |
|---|---|
| `zig build --system "$(realpath zig-pkg)"` step of `test` | needs the Nix/`zon2nix`-built `zig-pkg/`; replaced by `--fetch=all` |
| `-fsys=simdutf` in `test-lib-vt-pkgconfig` | `libsimdutf-dev` is not packaged in Ubuntu 24.04 |
| `-fsys=gtk4-layer-shell` paths | `libgtk4-layer-shell-dev` is not packaged in Ubuntu 24.04; built with `-fno-sys=gtk4-layer-shell` |
| macOS jobs (`test-macos`, `build-macos*`, Swift lint, xcframework) | no macOS runner; deliberately out of scope per ROADMAP |
| Windows jobs | no Windows target; out of scope per ROADMAP |
| Nix jobs (`nix-check`, `test-nix`, flake/`zon2nix` checks), Cachix jobs | need `nix develop` and `CACHIX_AUTH_TOKEN` |
| Namespace-runner-only jobs, release/deploy/docs-publish jobs | need `namespace-profile-*` runners or upstream secrets |
| Dependabot/spell/prettier/alejandra/typos lint jobs | not behavioural drift; covered by upstream when it merges |

No green run exists yet: GitHub only dispatches a workflow on the default
branch, so the first real run is after merge. Gate 1 stays "in part" until then.
