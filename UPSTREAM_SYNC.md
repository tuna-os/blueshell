# Staying in sync with upstream Ghostty

Blueshell is a patch-set on top of `ghostty-org/ghostty`. The whole
strategy is built around one goal: **keep the downstream diff small,
mechanical to re-apply, and loudly alarmed** so weekly rebases stay a
15-minute chore instead of a rescue mission.

## The four pillars

### 1. Automated weekly rebase — `.github/workflows/upstream-sync.yml`

Every Monday 09:00 UTC (and on manual dispatch) CI fetches
`ghostty-org/ghostty:main` and attempts `git rebase` of `ptyxis-port`:

- **Clean rebase** → pushes `upstream-sync/<date>` and opens a PR
  against `ptyxis-port`. Merge it after CI (`ptyxis-tests` +
  `ghostty-ptyxis` flatpak) is green.
- **Conflicts** → opens an issue labeled `upstream-sync` listing the
  conflicted files and the upstream commit range, with local
  reproduction steps.

The run stands down in two cases: when `ptyxis-port` already contains
upstream's HEAD, and while an `upstream-sync/*` PR is still open —
otherwise the next run would stack a second branch and PR on an
overlapping commit range, and the two would conflict with each other
rather than with upstream. Merge or close the open one and the next run
resumes.

> The `upstream-sync` label has to exist on the repo. Labels do not
> survive a repository transfer, and every run between the 2026-08-17
> move into `tuna-os` and 2026-09-06 failed at `gh issue create --label
> upstream-sync` — on the conflict path only, so the workflow looked
> fine on any week that rebased cleanly.

**Recording ancestry after a squash merge.** A sync PR that lands as a
squash commit brings in upstream's content but not its history. Recording
that history moves the merge-base to the landed upstream commit:

- A later sync made by hand with `git merge upstream/main` (as in #271)
  no longer meets the conflicts that the landed sync already resolved.
- The weekly run's upstream commit range starts at the landed commit, and
  the run stands down while upstream has nothing newer.

It does **not** make the weekly rebase cleaner. `git rebase upstream/main`
replays the fork's own commits and drops merge commits, so it replays the
same commits and stops at the same conflicts with or without the record.
Expect a conflict issue again once upstream moves on, and resolve it with a
merge if replaying the fork's history is not worth it. Release provenance
and the conflict-map check find the right base without the record too.

Only after the sync's content is on `ptyxis-port`, dispatch the workflow
there with the full upstream SHA:

```bash
gh workflow run upstream-sync.yml --repo tuna-os/blueshell \
  --ref ptyxis-port -f record_sync_sha=<40-character upstream SHA>
```

With `record_sync_sha` set, the rebase is skipped. The `record-ancestry`
job runs `scripts/record-upstream-ancestry.sh`, which refuses unless
`ptyxis-port` has a `chore: sync with upstream Ghostty main (<sha>)` commit
for that SHA and the conflict-map check passes with that SHA as its base:
every upstream file that differs must be a listed patch within its budget.
The job then pushes a `git merge -s ours` commit that changes no files.
Leave the input empty for a normal sync run.

The job pushes straight to `ptyxis-port`, and there is no separate approval
step: anyone who can dispatch the workflow can run it. It is dispatch-only,
runs only on `ptyxis-port` in `tuna-os/blueshell`, refuses unless the content
check passes, changes no files, and never force-pushes. Only the push step
receives the write token.

### 2. The conflict map — `CONFLICT_HOTSPOTS.md`

Every upstream file we modify is listed there with *what* we changed,
*why it can break*, and a *resolution recipe*. When the sync run flags a
conflict, resolve using the recipe, and keep the file honest:

- Touch a new upstream file → add an entry in the same PR.
- Drop a patch (e.g. it was upstreamed) → delete the entry in the same
  commit.

`scripts/check-conflict-hotspots.sh` is the CI backstop for this: it
diffs `HEAD` against the fork's base commit and fails if any upstream
file modified by the fork diff is not listed in `CONFLICT_HOTSPOTS.md`.
It also enforces a patch-size ratchet: each modified upstream file has a
budget (added+deleted lines against the base) in
`scripts/conflict-hotspots-budget.tsv`. Growing a patch past its budget
fails CI until the PR raises the budget, which makes the growth a
reviewed diff line. Lowering a budget is always fine.

### 3. Additions over modifications

Fork code lives in **new files** wherever possible
(`preferences_window.zig`, `preferences_logic.zig`, `profile_store.zig`,
`config_bridge.zig`, `test/ui/`, workflows). New files can't conflict.
The residual patches to upstream files are deliberately tiny and
documented in the hotspots map. When a patch could serve upstream, send
it upstream (see issue #6 pattern) — every accepted patch is a hotspot
entry deleted forever.

### 4. Drift alarms — the test suite

Rebases that *merge cleanly but break behavior* are the dangerous ones.
The fork's tests (see `TESTING.md`) are written to convert silent drift
into red CI on the sync PR:

- Every preference-UI combo table is checked **bidirectionally** against
  the corresponding upstream config enum: an upstream member added,
  renamed, or removed fails `preferences_logic` tests even though no
  file conflicted.
- Everything the UI writes is re-parsed by upstream's real config
  parser with zero-diagnostic assertions, so upstream key renames or
  syntax changes surface immediately.
- The headless smoke test catches blueprint/libadwaita/template
  breakage from upstream UI-toolkit bumps.

## Operator playbook

Weekly, when the sync PR/issue arrives:

1. **PR, CI green** → merge. Done.
2. **PR, CI red** → the diff merged but semantics drifted; the failing
   test names point at the table/key to update (usually a one-line
   table + blueprint string-list addition).
3. **Issue (conflicts)** → follow the reproduction block in the issue,
   resolve each file with its `CONFLICT_HOTSPOTS.md` recipe, push the
   branch, open the PR, let CI vouch for it.

Tracking upstream **releases** instead of `main` is a deliberate
non-goal while the fork iterates quickly; if that changes, point the
workflow's `fetch upstream main` at the release tag instead.

## Publishing upstream Ghostty alongside Blueshell

`.github/workflows/publish-ghostty-flatpak.yml` builds **pinned
upstream Ghostty** (`com.mitchellh.ghostty`) and exports its `/app` tree as
release tarballs for FlatPark
([docs/ghostty-releases.md](docs/ghostty-releases.md)). The app IDs differ,
so it can be installed side by side with Blueshell.

The workflow no longer publishes to the old TunaOS Flatpak remote
(`tunaos.org/flatpak`), which TunaOS no longer uses. If you installed
`com.mitchellh.ghostty` from that remote, it stays on the build of
2026-12-06 and gets no more updates, security fixes included. This Ghostty
build is not on FlatPark yet
([flatpark/flatpark#928](https://github.com/flatpark/flatpark/issues/928)).
Until it is, install Ghostty from another source if you need a current build.

The manifest is owned by this repo
(`flatpak/ghostty-stock/com.mitchellh.ghostty.yml`): it builds a pinned upstream
commit (a `type: git` source) with upstream's build commands unchanged,
plus one TunaOS addition — a launcher wrapper that passes the host's
`~/.config/ghostty` as optional config files, since Flatpak redirects
`XDG_CONFIG_HOME` into the sandbox (tuna-os/blueshell#117). No patches
to upstream's source. The workflow file is trigger policy only; the body
is the canonical reusable pipeline in `tuna-os/.github`.

The price of the wrapper is two vendored files
(`flatpak/ghostty-stock/dependencies.yml`,
`flatpak/ghostty-stock/zig-packages.json`), copied from upstream at the
pinned ref. Bumping the pin means refreshing them and diffing the
build-commands against the new ref's own manifest — the header comments
on each file say exactly how. Pull requests touching any of these files
get a build-only validation run (no publish), so pin bumps are checked
before they ship.

It runs weekly (Sundays 05:00 UTC) plus `workflow_dispatch`. Weekly, not
daily, because the reusable pipeline has no "upstream unchanged"
short-circuit — every run is two full Zig builds.

One upstream detail worth knowing: that manifest sets
`default-branch: tip`, while the remote's `tuna-os.flatpakrepo` declares
`DefaultBranch=master`. A `tip` ref would make the install fail with
"Nothing matches". Nothing patches it, and nothing needs to —
flatpak-builder resolves the branch as manifest `branch:` →
`--default-branch` → manifest `default-branch:`, and
`flatpak-github-actions` always passes `--default-branch=master`. Keep
that in mind before moving the build off that action.
