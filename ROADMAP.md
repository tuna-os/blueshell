# Blueshell Roadmap

**Last updated**: 2026-11-25 | **Status**: Shipping on FlatPark, latest release v1.3.1

Part of the [TunaOS](https://tunaos.org) ecosystem. A container-native GNOME
terminal: Ptyxis-style user experience on the Ghostty rendering engine,
maintained as a rebase-based patch set on `ghostty-org/ghostty`.

## What this file is

Feature scope lives in the [README](README.md); the fork strategy lives in
[UPSTREAM_SYNC.md](UPSTREAM_SYNC.md) and [CONFLICT_HOTSPOTS.md](CONFLICT_HOTSPOTS.md);
build and test practice lives in [HACKING.md](HACKING.md) and [TESTING.md](TESTING.md).

What none of those carry is the **maturity contract** — what has to be
demonstrably true before Blueshell is something the org tells people to depend
on, given that it is already installable from the org's remote. That is this
file.

For a fork, maturity is not primarily a feature question. Every feature in the
README already works. The open question is whether the *maintenance machinery*
works, because a fork whose upstream intake stalls becomes an unmaintained
snapshot of somebody else's fast-moving codebase without any single day on which
that decision was made.

## Current standing

| | |
|---|---|
| Distribution | `org.tunaos.blueshell` on FlatPark (release tarballs, amd64 + arm64). Also still indexed in the old TunaOS remote since 2026-08-27, which TunaOS no longer uses |
| Versioning | `v1.3.1` released 2026-10-14, plus a rolling `tip` pre-release ([#59](https://github.com/tuna-os/blueshell/issues/59), closed) |
| Upstream freshness | Rebased onto upstream Ghostty `7597e85f` (committed upstream 2026-10-13) by [#142](https://github.com/tuna-os/blueshell/pull/142); no upstream commit has landed since ([#231](https://github.com/tuna-os/blueshell/issues/231)) |
| Upstream sync automation | `upstream-sync.yml` was repaired ([#57](https://github.com/tuna-os/blueshell/issues/57), closed) but has been switched off since 2026-10-15, so no weekly run has happened since ([#231](https://github.com/tuna-os/blueshell/issues/231)) |
| CI | `ptyxis-tests` and `zig-test` (`zig build test` on `ubuntu-latest`) run on every pull request; jobs inherited from upstream are guarded to run only in `ghostty-org/ghostty` ([#58](https://github.com/tuna-os/blueshell/issues/58), closed) |
| Governance | `.github/CODEOWNERS` routes risky paths (`.github/`, container, sudoers, polkit, SSH and signing files) to `@hanthor`; GitHub reads it before the root `CODEOWNERS` inherited from upstream |
| Second upstream | `third_party/ptyxis-agent` carries origin, revision and license in `PROVENANCE.md` ([#56](https://github.com/tuna-os/blueshell/issues/56), closed) |

## Gate 1 — the fork sustains itself

Nothing below this gate is a feature. It is the set of properties that decide
whether Blueshell is a maintained fork or a snapshot, and it is the highest
priority work in the repository.

| Gate | Required evidence |
|---|---|
| The alarm can fire | One `upstream-sync.yml` run that reaches the conflict path and successfully opens the issue — which needs `issues: write` in the workflow's `permissions` and an `upstream-sync` label that exists. Both are now in place; the conflict path has still not run on a schedule, because the workflow is switched off ([#231](https://github.com/tuna-os/blueshell/issues/231)) |
| The rebase lands | One upstream sync merged to `ptyxis-port`, closing the gap that has stood since 2026-06-03, with `upstream-sync/2026-06-08` and `upstream-sync/2026-06-15` deleted rather than left implying pending work. In part: [#142](https://github.com/tuna-os/blueshell/pull/142) merged the rebase onto `7597e85f` on 2026-10-14, but both stale branches still exist |
| Drift is detected, not just conflicted | Upstream's `test.yml` green on a runner this org actually has — at minimum the Linux/GTK subset, since this fork ships neither macOS nor Windows. `UPSTREAM_SYNC.md`'s fourth pillar assumes this suite runs. Met: [#295](https://github.com/tuna-os/blueshell/issues/295) — `zig-test.yml` runs default `zig build test` on every PR, and `upstream-tests.yml` adds the feasible Linux/GTK subset (`test-core`, `test-gtk` X11/Wayland matrix, `test-lib-vt`, and upstream variants) gated to sync PRs, weekly schedule, and manual dispatch; automatic sync PRs (opened with GITHUB_TOKEN, which never fires `pull_request`) are covered by a call from `upstream-sync.yml`, once that is switched on again ([#231](https://github.com/tuna-os/blueshell/issues/231)); until then they are covered by the weekly run, which tests `ptyxis-port` and so catches drift only after a sync merges, and by manual dispatch on the sync branch before merge, as [decided on #295](https://github.com/tuna-os/blueshell/issues/295#issuecomment-7878819305); remaining jobs and blockers are listed in [UPSTREAM_TESTS.md](UPSTREAM_TESTS.md); the dispatched run [51329629217](https://github.com/tuna-os/blueshell/actions/runs/51329629217) on `ptyxis-port` was green in every job on 2026-12-23; `test-esctest` is report-only (as upstream), so its check cannot show a failing case and it is excluded from the subset this row counts as met. Met here means that subset has run green on runners this org has; it does not mean every sync PR is tested automatically before it merges, which still waits on [#231](https://github.com/tuna-os/blueshell/issues/231) |
| The conflict map is true | Met: [#55](https://github.com/tuna-os/blueshell/issues/55) closed — `scripts/check-conflict-hotspots.sh` runs in `ptyxis-tests` and checks `CONFLICT_HOTSPOTS.md` against the files actually patched |
| The second upstream has a contract | Met: [#56](https://github.com/tuna-os/blueshell/issues/56) closed — `third_party/ptyxis-agent/PROVENANCE.md` states origin, revision and license |

**Sustained-sync definition of done**: three consecutive weekly syncs that either
merge cleanly or open a conflict issue that a human closes within the week. One
green run proves the workflow; three prove the chore.

## Gate 2 — the release contract

Reachable once Gate 1 holds, because for a fork the two are the same mechanism:
a release is *an upstream sync plus the fork's own changes*, and cutting one
without the other publishes drift.

| Gate | Required evidence |
|---|---|
| A version exists | A version tagged from `ptyxis-port`, carried into the Flatpak publish alongside `latest`, so the remote offers something pinnable and a bug report can name a build. In part: `v1.3.1` is tagged and its release carries the Flatpak bundles, but `publish-flatpak.yml` still pushes the remote image as `latest` only |
| Provenance is stated | Implemented in `publish-flatpak.yml`: every release path (`tip`, `v*` tags, FlatPark tarballs) derives the upstream base with `git merge-base HEAD upstream/main` via `.github/scripts/release-provenance.py`, appends a `Build provenance` section plus a `blueshell-*-provenance.json` sidecar, and fails before publishing if the notes or sidecar are missing or name a different base/fork commit. The gate runs as `provenance` and the release jobs re-verify the downloaded artifact. Dry-run evidence on 2026-12-12 (no release cut): derived `7597e85fd0c9c46716632c1a744f13690c1a3572` (upstream commit date 2026-10-13) from `ptyxis-port` at `fa90cf02b5937de3b71456cb65e4367a24991e17`, and confirmed a tampered base is rejected. A squash-landed sync is taken from its verified sync subject until a later sync moves the merge-base past it. The next `tip`/`v*` release will carry it. README links readers to that section |
| The front page matches reality | Met: README Installation leads with FlatPark (`flatpak install flatpark org.tunaos.blueshell`) |
| Publish is gated | The Flatpak publish refuses to run past a stated upstream-staleness threshold. Shipping to a user-facing remote from an unbounded gap is what turns a maintenance problem into a user-facing one |
| Rollback is an operation | A prior tagged digest retained in the index and a documented procedure for pointing the remote back at it |

## Gate 3 — a project someone else can join

| Gate | Required evidence |
|---|---|
| Review routing resolves | CODEOWNERS mapped to real owners, or reduced to the fork-owned paths (`preferences_window.zig`, `preferences_logic.zig`, `profile_store.zig`, `config_bridge.zig`, `test/ui/`, workflows) |
| The branch is protected | Required checks on `ptyxis-port` — its ruleset blocks deletion and force-push but requires no status check, so the path to the public remote has no gate |
| Governance is decided | Done: `mitchellh/vouch` is not adopted. Governance is an explicit BDFL line: the maintainer decides and `.github/CODEOWNERS` routes risky paths to him. The five `vouch-*` workflows are guarded to `ghostty-org/ghostty` rather than deleted, for upstream-sync cleanliness. To adopt vouch later, remove the guards and provision a Vouch GitHub App (`VOUCH_APP_ID`, `VOUCH_APP_PRIVATE_KEY`) |
| Entry points exist | Repository topics, a homepage link, and `good first issue` applied to work that qualifies — the labels exist and are unused |
| Workflow inventory is honest | Every workflow runs, is guarded to `ghostty-org/ghostty` with a header comment saying why it is kept, or is deleted. Done, including the five `vouch-*` workflows (guarded per the Governance row). Inventory: HACKING.md, CI & GitHub Workflows |

## Upstreaming

The cheapest long-term maintenance strategy is a smaller patch set, and
`UPSTREAM_SYNC.md`'s third pillar says so: *"every accepted patch is a hotspot
entry deleted forever."* [#6](https://github.com/tuna-os/blueshell/issues/6)
(external `master_fd` adoption in `termio.Exec`) was the first candidate; it was
closed as not planned. Each hotspot entry should carry a standing question —
can this go upstream? — and the answer belongs in `CONFLICT_HOTSPOTS.md` next
to the recipe.

Sibling direction: [#23](https://github.com/tuna-os/blueshell/issues/23) (closed)
asked `tuna-os/corral` for machine-readable `corral list --json`, which is the
container-integration seam Blueshell owns end to end within the org.

## Deliberately not now

- **macOS and Windows** — upstream supports both; this fork ships a GNOME/
  Libadwaita application and inherits those workflows without using them
- **Snap and Nix packaging** — manifests are inherited and unexercised; the
  Flatpak remote is the one supported channel until it has a version contract
- **A second desktop target** — the Ptyxis experience is GNOME-specific by design

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md), [HACKING.md](HACKING.md) and
[TESTING.md](TESTING.md). The fork's own test suite (`ptyxis-tests`) and
`zig-test` run on every pull request. No check is required on `ptyxis-port` yet
(Gate 3), so treat both as the contract.
