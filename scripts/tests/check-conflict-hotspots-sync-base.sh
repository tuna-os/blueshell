#!/bin/sh
set -eu

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

fixture="$tmpdir/repo"
mkdir -p "$fixture/scripts" "$fixture/.github/workflows"
cp "$repo_root/scripts/check-conflict-hotspots.sh" "$fixture/scripts/"
printf "## \`.a.txt\` — LOW risk\n" >"$fixture/CONFLICT_HOTSPOTS.md"
printf 'test.yml\n' >"$fixture/HACKING.md"
printf '2\t.a.txt\n' >"$fixture/scripts/conflict-hotspots-budget.tsv"
printf 'workflow\n' >"$fixture/.github/workflows/test.yml"
printf 'base\n' >"$fixture/.a.txt"

git -C "$fixture" init -q
git -C "$fixture" config user.name "Conflict hotspot test"
git -C "$fixture" config user.email "hotspot-test@example.invalid"
git -C "$fixture" add .
git -C "$fixture" commit -qm "fixture base"
base="$(git -C "$fixture" rev-parse HEAD)"
# Keep the checker's upstream fetch off the network.
git -C "$fixture" config "url.$tmpdir/no-upstream.insteadOf" \
	https://github.com/ghostty-org/ghostty.git

git -C "$fixture" switch -qc upstream-base
python3 - "$fixture/.a.txt" <<'PY'
from pathlib import Path
import sys

Path(sys.argv[1]).write_text("".join(f"upstream {line}\n" for line in range(20)))
PY
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "upstream sync target"
sync_target="$(git -C "$fixture" rev-parse HEAD)"
printf 'upstream after sync %s\n' 1 2 3 4 5 >>"$fixture/.a.txt"
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "upstream advances"
git -C "$fixture" branch upstream/main

git -C "$fixture" switch -qc fork "$base"
git -C "$fixture" show "$sync_target:.a.txt" >"$fixture/.a.txt"
printf 'fork addition\n' >>"$fixture/.a.txt"
git -C "$fixture" add .a.txt
sync_subject="chore: sync with upstream Ghostty main ($(git -C "$fixture" rev-parse --short=9 "$sync_target"))"
git -C "$fixture" commit -qm "$sync_subject"

check() {
	(cd "$fixture" && bash scripts/check-conflict-hotspots.sh "$@")
}

if ! check; then
	echo "check-conflict-hotspots did not use the upstream sync target as its base" >&2
	exit 1
fi

# A squash merge appends the PR number to the subject.
git -C "$fixture" commit -q --amend -m "$sync_subject (#339)"
if ! check; then
	echo "check-conflict-hotspots rejected a squash-merged sync subject" >&2
	exit 1
fi

# The subject cannot move the base to a commit that is not upstream's, which
# would hide the fork's patch from the budget.
printf 'over budget %s\n' 1 2 3 >>"$fixture/.a.txt"
git -C "$fixture" commit -qam "grow the fork patch"
fork_commit="$(git -C "$fixture" rev-parse --short=9 HEAD)"
git -C "$fixture" commit -q --allow-empty -m "chore: sync with upstream Ghostty main ($fork_commit)"
# Offline, the target cannot be verified, so the real merge-base still applies.
if check >"$tmpdir/output" 2>&1; then
	echo "check-conflict-hotspots took an unverified fork commit as the upstream base" >&2
	exit 1
fi
if ! grep -q "exceed their budget" "$tmpdir/output"; then
	cat "$tmpdir/output" >&2
	echo "check-conflict-hotspots did not measure the fork patch while offline" >&2
	exit 1
fi
# Online, the invalid target itself is the error.
git clone -q --bare "$fixture" "$tmpdir/no-upstream"
git -C "$tmpdir/no-upstream" update-ref refs/heads/main "$(git -C "$fixture" rev-parse upstream/main)"
if check >"$tmpdir/output" 2>&1; then
	echo "check-conflict-hotspots took a fork commit as the upstream base" >&2
	exit 1
fi
if ! grep -q "$fork_commit is not an upstream commit" "$tmpdir/output"; then
	cat "$tmpdir/output" >&2
	echo "check-conflict-hotspots did not name the invalid sync target" >&2
	exit 1
fi
rm -rf "$tmpdir/no-upstream"
git -C "$fixture" reset -q --hard HEAD~2

# Only a commit subject records a sync; a body that quotes one does not.
git -C "$fixture" commit -q --allow-empty -m "Merge pull request #339" -m "$sync_subject"
if ! check; then
	echo "check-conflict-hotspots read a sync target from a commit body" >&2
	exit 1
fi

# A later real merge moves the upstream merge-base past the recorded target.
git -C "$fixture" merge -q -s ours --no-commit upstream/main
git -C "$fixture" show upstream/main:.a.txt >"$fixture/.a.txt"
printf 'fork addition\n' >>"$fixture/.a.txt"
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "merge newer upstream"
if ! check; then
	echo "check-conflict-hotspots measured a later merge against a stale sync target" >&2
	exit 1
fi

# A malformed target fails by default, but an explicit base does not need it.
git -C "$fixture" commit -q --allow-empty -m "chore: sync with upstream Ghostty main (oops)"
if check 2>/dev/null; then
	echo "check-conflict-hotspots accepted a malformed sync subject" >&2
	exit 1
fi
if ! check upstream/main || ! BASE=upstream/main check; then
	echo "check-conflict-hotspots parsed the sync subject despite an explicit base" >&2
	exit 1
fi
git -C "$fixture" reset -q --hard HEAD~1

# With no upstream ref and no network, a recorded target must not stop the
# checker: it warns and measures from the parent of the first fork commit.
offline="$tmpdir/offline"
git clone -q --single-branch --branch fork "$fixture" "$offline"
git -C "$offline" config user.name "Conflict hotspot test"
git -C "$offline" config user.email "hotspot-test@example.invalid"
git -C "$offline" config "url.$tmpdir/no-upstream.insteadOf" \
	https://github.com/ghostty-org/ghostty.git
git -C "$offline" switch -qc offline "$base"
printf 'fork addition\n' >>"$offline/.a.txt"
git -C "$offline" commit -qam "ptyxis-port: M1+M2"
git -C "$offline" commit -q --allow-empty -m "$sync_subject"
if ! (cd "$offline" && bash scripts/check-conflict-hotspots.sh) >"$tmpdir/output" 2>&1; then
	cat "$tmpdir/output" >&2
	echo "check-conflict-hotspots failed because upstream is unreachable" >&2
	exit 1
fi
if ! grep -q "cannot verify sync target" "$tmpdir/output"; then
	cat "$tmpdir/output" >&2
	echo "check-conflict-hotspots did not warn about the unverified sync target" >&2
	exit 1
fi

echo "PASS: check-conflict-hotspots-sync-base"
