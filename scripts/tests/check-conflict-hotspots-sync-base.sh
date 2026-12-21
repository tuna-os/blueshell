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

git -C "$fixture" switch -qc upstream-base
python3 - "$fixture/.a.txt" <<'PY'
from pathlib import Path
import sys

Path(sys.argv[1]).write_text("".join(f"upstream {line}\n" for line in range(20)))
PY
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "upstream sync target"
sync_target="$(git -C "$fixture" rev-parse HEAD)"
printf 'upstream after sync\n' >>"$fixture/.a.txt"
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "upstream advances"
git -C "$fixture" branch upstream/main

git -C "$fixture" switch -qc fork "$base"
git -C "$fixture" show "$sync_target:.a.txt" >"$fixture/.a.txt"
printf 'fork addition\n' >>"$fixture/.a.txt"
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "chore: sync with upstream Ghostty main ($(git -C "$fixture" rev-parse --short=9 "$sync_target"))"

if ! (cd "$fixture" && bash scripts/check-conflict-hotspots.sh); then
	echo "check-conflict-hotspots did not use the upstream sync target as its base" >&2
	exit 1
fi
