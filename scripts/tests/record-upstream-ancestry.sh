#!/bin/sh
# Tests scripts/record-upstream-ancestry.sh against a fixture fork.
set -eu

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

fixture="$tmpdir/repo"
mkdir -p "$fixture/scripts" "$fixture/.github/workflows"
cp "$repo_root/scripts/check-conflict-hotspots.sh" \
	"$repo_root/scripts/record-upstream-ancestry.sh" "$fixture/scripts/"
printf "## \`.a.txt\` — LOW risk\n" >"$fixture/CONFLICT_HOTSPOTS.md"
printf 'test.yml\n' >"$fixture/HACKING.md"
printf '1\t.a.txt\n' >"$fixture/scripts/conflict-hotspots-budget.tsv"
printf 'workflow\n' >"$fixture/.github/workflows/test.yml"
printf 'base\n' >"$fixture/.a.txt"
printf 'base\n' >"$fixture/b.txt"

g() {
	git -C "$fixture" "$@"
}

g init -q
g config user.name "Ancestry test"
g config user.email "ancestry-test@example.invalid"
g config "url.$tmpdir/no-upstream.insteadOf" https://github.com/ghostty-org/ghostty.git
g add .
g commit -qm "fixture base"
base="$(g rev-parse HEAD)"

g switch -qc upstream-base
printf 'upstream\n' >"$fixture/b.txt"
g commit -qam "upstream one"
landed="$(g rev-parse HEAD)"
printf 'upstream, not landed\n' >"$fixture/b.txt"
g commit -qam "upstream two"
not_landed="$(g rev-parse HEAD)"
g branch upstream/main

g switch -qc fork "$base"
printf 'fork\n' >>"$fixture/.a.txt"
g commit -qam "fork patch"
fork_commit="$(g rev-parse HEAD)"

record() {
	(cd "$fixture" && SYNC_SHA="$1" bash scripts/record-upstream-ancestry.sh) \
		>"$tmpdir/output" 2>&1
}

# rejects <sha> <expected message>: the script fails and leaves HEAD alone.
rejects() {
	before="$(g rev-parse HEAD)"
	if record "$1"; then
		echo "record-upstream-ancestry accepted '$1', expected: $2" >&2
		exit 1
	fi
	if ! grep -qF "$2" "$tmpdir/output"; then
		cat "$tmpdir/output" >&2
		echo "record-upstream-ancestry failed without: $2" >&2
		exit 1
	fi
	if [ "$(g rev-parse HEAD)" != "$before" ]; then
		echo "record-upstream-ancestry moved HEAD while rejecting '$1'" >&2
		exit 1
	fi
}

rejects "" "must be a full 40-character"
rejects "$(g rev-parse --short "$landed")" "must be a full 40-character"
rejects "$fork_commit" "is not an ancestor of upstream/main"
rejects "$landed" "has no sync commit"

g show "$landed:b.txt" >"$fixture/b.txt"
g commit -qam "chore: sync with upstream Ghostty main ($(g rev-parse --short=9 "$landed")) (#1)"

# A subject alone is not proof: this one names content that never landed.
g commit -q --allow-empty -m "chore: sync with upstream Ghostty main ($(g rev-parse --short=9 "$not_landed"))"
rejects "$not_landed" "does not contain the content"
g reset -q --hard HEAD~1

before="$(g rev-parse HEAD)"
if ! record "$landed"; then
	cat "$tmpdir/output" >&2
	echo "record-upstream-ancestry rejected a landed sync" >&2
	exit 1
fi
if [ "$(g rev-parse 'HEAD^1')" != "$before" ] || [ "$(g rev-parse 'HEAD^2')" != "$landed" ]; then
	echo "record-upstream-ancestry did not merge the sync target" >&2
	exit 1
fi
if ! g diff --quiet "$before" HEAD; then
	echo "record-upstream-ancestry changed files" >&2
	exit 1
fi

# A second run has nothing to do.
before="$(g rev-parse HEAD)"
if ! record "$landed" || [ "$(g rev-parse HEAD)" != "$before" ]; then
	cat "$tmpdir/output" >&2
	echo "record-upstream-ancestry is not idempotent" >&2
	exit 1
fi

echo "PASS: record-upstream-ancestry"
