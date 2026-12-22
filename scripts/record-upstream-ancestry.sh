#!/usr/bin/env bash
# Records an upstream commit as merged, for a sync whose content landed as a
# squash commit. It creates a merge commit on HEAD that changes no files, and
# never pushes. The record-ancestry job in upstream-sync.yml runs it.
#
# Usage: SYNC_SHA=<40-character upstream SHA> scripts/record-upstream-ancestry.sh
# Needs an upstream/main ref. Exit 0 when recorded or already an ancestor.
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
	echo "::error::$1"
	exit 1
}

sha="${SYNC_SHA:-}"
if ! [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
	fail "record_sync_sha must be a full 40-character lowercase commit SHA."
fi
if ! git merge-base --is-ancestor "$sha" upstream/main; then
	fail "$sha is not an ancestor of upstream/main."
fi

# --grep also matches commit bodies, so check each subject.
subject_re='^chore: sync with upstream Ghostty main \(([0-9a-f]{7,40})\)'
landed=false
while IFS= read -r subject; do
	if [[ "$subject" =~ $subject_re && "$sha" == "${BASH_REMATCH[1]}"* ]]; then
		landed=true
	fi
done < <(git log --format=%s --grep='^chore: sync with upstream Ghostty main (' HEAD)
if [ "$landed" != true ]; then
	fail "HEAD has no sync commit for $sha."
fi

if git merge-base --is-ancestor "$sha" HEAD; then
	echo "::notice::HEAD already contains upstream $sha."
	exit 0
fi

# A subject proves nothing about the tree, and `-s ours` would hide missing
# content from every later sync. Compare the trees: each upstream file that
# differs from $sha must be a listed fork patch within its line budget.
if ! BASE="$sha" bash scripts/check-conflict-hotspots.sh; then
	fail "HEAD does not contain the content of $sha."
fi

git merge -s ours --no-ff -m "chore: record upstream ancestry for $(git rev-parse --short "$sha")" "$sha"

if [ "$(git rev-parse 'HEAD^{tree}')" != "$(git rev-parse 'HEAD^1^{tree}')" ]; then
	fail "The ancestry merge changed the tree."
fi
if ! git merge-base --is-ancestor "$sha" HEAD; then
	fail "$sha is still not an ancestor of HEAD."
fi
