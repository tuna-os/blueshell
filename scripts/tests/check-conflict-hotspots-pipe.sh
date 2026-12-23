#!/bin/sh
set -eu

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

fixture="$tmpdir/repo"
mkdir -p "$fixture/scripts" "$fixture/.github/workflows" "$fixture/filler" "$tmpdir/bin"
cp "$repo_root/scripts/check-conflict-hotspots.sh" "$fixture/scripts/"
printf "## \`.a.txt\` — LOW risk\n" >"$fixture/CONFLICT_HOTSPOTS.md"
printf 'test.yml\n' >"$fixture/HACKING.md"
printf '10\t.a.txt\n' >"$fixture/scripts/conflict-hotspots-budget.tsv"
printf 'workflow\n' >"$fixture/.github/workflows/test.yml"
printf 'before\n' >"$fixture/.a.txt"

cat >"$tmpdir/bin/grep" <<'SH'
#!/bin/sh
echo "$*" >>"$GREP_LOG"
exec /usr/bin/grep "$@"
SH
chmod +x "$tmpdir/bin/grep"

python3 - "$fixture/filler" <<'PY'
from pathlib import Path
import sys

directory = Path(sys.argv[1])
for index in range(2000):
    (directory / f"entry-{index:04d}-{'x' * 100}").touch()
PY

git -C "$fixture" init -q
git -C "$fixture" config user.name "Conflict hotspot test"
git -C "$fixture" config user.email "hotspot-test@example.invalid"
git -C "$fixture" add .
git -C "$fixture" commit -qm "fixture base"
base="$(git -C "$fixture" rev-parse HEAD)"
if [ "$(git -C "$fixture" ls-tree -r --name-only "$base" | wc -c)" -lt 131072 ]; then
	echo "fixture tree is too small to fill a pipe" >&2
	exit 1
fi
printf 'after\n' >"$fixture/.a.txt"
git -C "$fixture" add .a.txt
git -C "$fixture" commit -qm "change fixture"

if PATH="$tmpdir/bin:$PATH" GREP_LOG="$tmpdir/grep.log" BASE="$base" bash "$fixture/scripts/check-conflict-hotspots.sh" >"$tmpdir/output" 2>&1; then
	status=0
else
	status=$?
fi

if grep -q 'Broken pipe' "$tmpdir/output"; then
	cat "$tmpdir/output" >&2
	echo "check-conflict-hotspots emitted a broken-pipe error" >&2
	exit 1
fi

if [ "$status" -ne 0 ]; then
	cat "$tmpdir/output" >&2
	exit "$status"
fi

if grep -qE -- '^-qxF [^ ]+$' "$tmpdir/grep.log"; then
	echo "check-conflict-hotspots piped the base file list into grep" >&2
	exit 1
fi

grep -q 'all modified upstream files are listed' "$tmpdir/output"

echo "PASS: check-conflict-hotspots-pipe"
