# Upstream test-suite coverage (Gate 1 drift detection)

Upstream's `.github/workflows/test.yml` stays inherited and guarded to
`ghostty-org/ghostty` (it needs `namespace-profile-*` runners, Cachix and
`nix develop`). The fork-owned `.github/workflows/upstream-tests.yml` runs the
feasible Linux/GTK subset on GitHub-hosted runners (`ubuntu-26.04` for GTK jobs, since libadwaita >= 1.7
is required, and for `test-fuzz-libghostty`, since Zig 0.17's LLVM 22 bitcode
needs `clang-22`; `ubuntu-24.04` for the other non-GTK jobs). It runs on
`workflow_dispatch`,
`pull_request` for `upstream-sync/*` heads or the `upstream-sync` label, and a
weekly Monday schedule that tests `ptyxis-port`. Sync PRs opened by
`upstream-sync.yml` use `GITHUB_TOKEN`, which never fires `pull_request`, so
`upstream-sync.yml` calls this workflow itself (`workflow_call`) with the sync
branch it just pushed. The `$/` in that call (`uses: $/.github/workflows/...`) is
GitHub's
[self-repository syntax](https://github.blog/changelog/2026-07-30-reference-same-repository-actions-with-self-repository-syntax/),
not a typo: it means this repository at the running commit. Superseded runs are
cancelled.

**Where to see the result for an automatic sync PR:** in the Actions tab, open
the `upstream-sync` run that opened the PR; the suite is its `upstream-tests`
jobs. It is not a separate `upstream-tests` run and does not appear as a check
on the PR, so look there before merging. A red `upstream-sync` run whose
`rebase` job is green means the sync worked and the tests failed. The
`upstream-tests` job is skipped when the sync pushed no branch (already up to
date, a sync PR already open, or a conflict) or its `rebase` job failed.

The called run uses the default branch's Actions cache scope, but the sync
branch is not reviewed yet. The calling job therefore sets `cache-mode: read`:
the tests can restore caches but cannot save any. Log messages about a cache
that was not saved are expected there.

This coverage only happens when `upstream-sync.yml` runs, and that workflow is
switched off ([#231](https://github.com/tuna-os/blueshell/issues/231)). Until
it is switched on again, the other triggers are the coverage: the weekly run and
manual dispatch
([decision](https://github.com/tuna-os/blueshell/issues/295#issuecomment-7878819305)).
The weekly run tests `ptyxis-port`, not the head of an open sync PR, so on its
own it finds drift only after a sync has merged. To test a sync branch before
merging it, dispatch the workflow on that branch:

```sh
gh workflow run upstream-tests.yml --repo tuna-os/blueshell --ref upstream-sync/<date>
```

Tracking: [#295](https://github.com/tuna-os/blueshell/issues/295).

## Running here

| Upstream job | Where it runs |
|---|---|
| `test`, `test-simd`, `test-sentry-linux`, `test-i18n`, `build-linux-libghostty`, `build-flatpak` | `upstream-tests.yml` `test-core` (default `zig build test` also in `zig-test.yml`) |
| `test-gtk` | `test-gtk` (x11 × wayland matrix) |
| `build-linux` | `ptyxis-tests.yml` (x86_64) |
| `test-lib-vt`, `test-lib-vt-pkgconfig`, `build-cmake`, `build-dist-lib-vt`, `test-pkg-linux`, `test-fuzz-libghostty`, `test-esctest` (report-only), `zig-fmt` | `zig-fmt`, `test-lib-vt`, `test-lib-vt-pkgconfig` (with `build-cmake`), `build-dist-lib-vt`, `test-pkg-linux`, `test-fuzz-libghostty`, `test-esctest` |

## Not run, with blockers

| Upstream job / step | Blocker |
|---|---|
| `zig build --system "$(realpath zig-pkg)"` step of `test` | needs the Nix/`zon2nix`-built `zig-pkg/`; replaced by `--fetch=all` |
| `-fsys=simdutf` in `test-lib-vt-pkgconfig` | `libsimdutf-dev` is not packaged in Ubuntu 24.04 (the `test-lib-vt` runner) |
| `-fsys=gtk4-layer-shell` paths | `libgtk4-layer-shell-dev` is not packaged in Ubuntu 24.04; built with `-fno-sys=gtk4-layer-shell` |
| `build-linux` aarch64 | no known GitHub-hosted arm64 runner image with libadwaita >= 1.7 (`ubuntu-24.04-arm` ships 1.5, which fails `gtk_blueprint_check`) |
| `translations`, `blueprint-compiler`, `test-kaitai`, `valgrind`, `build-dist`, `test-debian-13`, `build-snap`, `trigger-snap`, `trigger-flatpak` | not yet ported; feasible follow-ups on Ubuntu (`valgrind`/`test-debian-13` need extra packages or a container; snap/flatpak triggers need upstream secrets) |
| `build-examples-zig`, `build-examples-cmake`, `build-libghostty-vt`, `build-libghostty-vt-freestanding`, `-wasm`, `-features` | not yet ported; libghostty-vt packaging jobs, feasible follow-up (macOS/Windows/Android variants out of scope) |
| macOS jobs (`test-macos`, `build-macos*`, Swift lint, xcframework) | no macOS runner; deliberately out of scope per ROADMAP |
| Windows jobs | no Windows target; out of scope per ROADMAP |
| Nix jobs (`nix-check`, `test-nix`, flake/`zon2nix` checks), Cachix jobs | need `nix develop` and `CACHIX_AUTH_TOKEN` |
| Namespace-runner-only jobs, release/deploy/docs-publish jobs | need `namespace-profile-*` runners or upstream secrets |
| Dependabot/spell/prettier/alejandra/typos lint jobs | not behavioural drift; covered by upstream when it merges |

The first fully green run is
[51329629217](https://github.com/tuna-os/blueshell/actions/runs/51329629217),
dispatched on `ptyxis-port` on 2026-12-23. On that evidence, Gate 1's drift row
is met for the subset listed under "Running here", with these limits:

- `test-esctest` is excluded from the claimed subset. It is report-only, as it
  is upstream, so its check stays green when cases fail and its success does not
  prove that every esctest case passes. Read the tally in the run's step summary
  instead. A failure in any other `upstream-tests.yml` job fails its check.
- `build-linux` (x86_64) is not part of that run. `ptyxis-tests.yml` runs it as
  a separate check.
- The row does not claim that every sync PR is tested automatically. The call
  from `upstream-sync.yml` does that only once that workflow is switched on
  again; until then, testing before a merge takes the manual dispatch described
  above.
