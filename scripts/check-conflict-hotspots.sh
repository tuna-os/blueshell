#!/bin/sh
# Verifies CONFLICT_HOTSPOTS.md against the fork's actual diff.
#
# UPSTREAM_SYNC.md pillar 2 says "Every upstream file we modify is listed
# there" and "touch a new upstream file -> add an entry in the same PR".
# This script is the CI backstop: it computes the upstream files the fork
# actually modifies since its upstream base commit, and fails loudly if any
# modified upstream file is not listed in CONFLICT_HOTSPOTS.md.
#
# It also gates HACKING.md against the tree: every fork-added file under
# src/apprt/gtk/class/ and src/apprt/gtk/ui/, and every .github/workflows/*.yml
# file, must be named (by file name) in HACKING.md.
#
# Finally it enforces a per-file patch-size ratchet: added+deleted lines
# against the upstream base, per modified upstream file, must not exceed the
# budget in scripts/conflict-hotspots-budget.tsv. Growth has to raise the
# budget in the same diff, so reviewers see it (UPSTREAM_SYNC.md pillar 3).
#
# Usage: scripts/check-conflict-hotspots.sh [base_commit]
# Exit 0 on success; exit 1 on any hotspot or HACKING.md drift.
set -eu

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

hotspots_file="CONFLICT_HOTSPOTS.md"

if [ ! -f "$hotspots_file" ]; then
	echo "check-conflict-hotspots: $hotspots_file not found" >&2
	exit 1
fi

upstream_url="https://github.com/ghostty-org/ghostty.git"
base=""
if [ -n "${1:-}" ]; then
	base="$1"
elif [ -n "${BASE:-}" ]; then
	base="$BASE"
else
	# A sync that lands as an ordinary commit does not move the upstream
	# merge-base, so its subject records the target. A squash merge appends
	# " (#<PR>)". --grep also matches commit bodies, so filter the subjects.
	sync_subject="$(git log --format=%s --grep='^chore: sync with upstream Ghostty main (' \
		| awk '/^chore: sync with upstream Ghostty main \(/ && !seen++')"
	sync_target="$(printf '%s\n' "$sync_subject" | sed -nE 's/^chore: sync with upstream Ghostty main \(([0-9a-f]{7,40})\)( \(#[0-9]+\))?$/\1/p')"
	if [ -n "$sync_subject" ] && [ -z "$sync_target" ]; then
		echo "check-conflict-hotspots: malformed upstream sync target in commit subject: $sync_subject" >&2
		exit 1
	fi

	upstream_ref=""
	if git rev-parse --verify upstream/main >/dev/null 2>&1; then
		upstream_ref="upstream/main"
	elif git rev-parse --verify ghostty/main >/dev/null 2>&1; then
		upstream_ref="ghostty/main"
	elif git fetch --quiet --filter=blob:none "$upstream_url" main 2>/dev/null; then
		# CI checkouts have no ghostty remote. The patch-size budgets are measured
		# against the real upstream merge-base, so use it rather than the stale
		# first-fork-commit fallback below, which never advances across syncs.
		upstream_ref="FETCH_HEAD"
	fi

	target=""
	if [ -n "$sync_target" ]; then
		# Only a commit in upstream's history may become the base. Otherwise a
		# subject naming a fork commit would hide the fork's patch.
		is_upstream_target() {
			target="$(git rev-parse --verify --quiet "${sync_target}^{commit}")" \
				&& [ -n "$upstream_ref" ] \
				&& git merge-base --is-ancestor "$target" "$upstream_ref"
		}
		if ! is_upstream_target; then
			# A local upstream ref can predate the sync target.
			if git fetch --quiet --filter=blob:none "$upstream_url" main 2>/dev/null; then
				upstream_ref="FETCH_HEAD"
				if ! is_upstream_target; then
					echo "check-conflict-hotspots: sync target $sync_target is not an upstream commit." >&2
					exit 1
				fi
			else
				# Offline, use the base that applied before targets were recorded. An
				# unverified target must not become the base.
				echo "check-conflict-hotspots: warning: cannot verify sync target $sync_target without $upstream_url;" >&2
				echo "using an older base, which can report false drift. Pass the base as an argument or BASE." >&2
				target=""
			fi
		fi
	fi

	if [ -n "$upstream_ref" ]; then
		base="$(git merge-base HEAD "$upstream_ref" || true)"
	fi
	# Once a later sync moves the merge-base past the target, the target is stale.
	if [ -n "$target" ] && { [ -z "$base" ] || git merge-base --is-ancestor "$base" "$target"; }; then
		base="$target"
	fi

	if [ -z "$base" ]; then
		first_fork_commit="$(git log --grep='^ptyxis-port: M1+M2' -n 1 --format='%H')"
		if [ -n "$first_fork_commit" ]; then
			base="$(git rev-parse "${first_fork_commit}^")"
		fi
	fi
fi

if [ -z "$base" ]; then
	echo "check-conflict-hotspots: cannot determine upstream base commit" >&2
	exit 1
fi

modified_since_base="$(git diff --name-only "${base}..HEAD")"
files_at_base="$(git ls-tree -r --name-only "$base")"
files_at_base_file="$(mktemp)"
missing_file="$(mktemp)"
actual_file="$(mktemp)"
listed_file="$(mktemp)"
trap 'rm -f "$files_at_base_file" "$missing_file" "$actual_file" "$listed_file"' EXIT

printf '%s\n' "$files_at_base" >"$files_at_base_file"

actual="$(
	printf '%s\n' "$modified_since_base" | while IFS= read -r f; do
		[ -z "$f" ] && continue
		grep -qxF "$f" "$files_at_base_file" && printf '%s\n' "$f"
	done | sort -u
)"

listed="$(
	awk '
		/^## / && / — (HIGH|MEDIUM|LOW) risk$/ {
			sub(/ — (HIGH|MEDIUM|LOW) risk$/, "")
			line = $0
			while (match(line, /`[^`]+`/)) {
				path = substr(line, RSTART + 1, RLENGTH - 2)
				print path
				line = substr(line, RSTART + RLENGTH)
			}
		}
	' "$hotspots_file" | sort -u
)"

printf '%s\n' "$actual" >"$actual_file"
printf '%s\n' "$listed" >"$listed_file"

comm -23 "$actual_file" "$listed_file" >"$missing_file"
missing="$(cat "$missing_file")"
status=0

if [ -n "$missing" ]; then
	echo "check-conflict-hotspots: $hotspots_file has drifted from the fork's diff against base ${base}." >&2
	echo >&2
	echo "Modified upstream files with NO entry in $hotspots_file:" >&2
	printf '%s\n' "$missing" | sed 's/^/  /' >&2
	echo >&2
	echo "Add entries for these files to $hotspots_file per UPSTREAM_SYNC.md pillar 2." >&2
	status=1
fi

# HACKING.md gate: fork-added GTK class/ui files and all workflow files must
# be named in HACKING.md, so the PR that adds one also documents it.
hacking_file="HACKING.md"
if [ ! -f "$hacking_file" ]; then
	echo "check-conflict-hotspots: $hacking_file not found" >&2
	exit 1
fi

undocumented="$(
	{
		git diff --name-only --diff-filter=A "${base}..HEAD" -- \
			src/apprt/gtk/class src/apprt/gtk/ui
		ls .github/workflows/*.yml
	} | while IFS= read -r f; do
		[ -z "$f" ] && continue
		grep -qF "${f##*/}" "$hacking_file" || printf '%s\n' "$f"
	done
)"

if [ -n "$undocumented" ]; then
	echo "check-conflict-hotspots: $hacking_file does not name these files:" >&2
	printf '%s\n' "$undocumented" | sed 's/^/  /' >&2
	echo >&2
	echo "Add them to the layout table or CI workflow tables in $hacking_file." >&2
	status=1
fi

# Patch-size ratchet. Binary files (numstat "-") are not measured.
budget_file="scripts/conflict-hotspots-budget.tsv"
if [ ! -f "$budget_file" ]; then
	echo "check-conflict-hotspots: $budget_file not found" >&2
	exit 1
fi

tab="$(printf '\t')"
over="$(
	git diff --numstat --no-renames "${base}..HEAD" | while IFS="$tab" read -r added deleted f; do
		[ -z "$f" ] && continue
		[ "$added" = "-" ] && continue
		grep -qxF "$f" "$files_at_base_file" || continue
		size=$((added + deleted))
		budget="$(awk -F "$tab" -v f="$f" '$1 !~ /^#/ && $2 == f { print $1; exit }' "$budget_file")"
		if [ -z "$budget" ]; then
			printf '%s: %s lines, no budget\n' "$f" "$size"
		elif [ "$size" -gt "$budget" ]; then
			printf '%s: %s lines, budget %s\n' "$f" "$size" "$budget"
		fi
	done
)"

if [ -n "$over" ]; then
	echo "check-conflict-hotspots: upstream-file patches exceed their budget in $budget_file:" >&2
	printf '%s\n' "$over" | sed 's/^/  /' >&2
	echo >&2
	echo "Move the fork code into a fork-owned file (UPSTREAM_SYNC.md pillar 3). If the growth is" >&2
	echo "deliberate, raise the budget in $budget_file in the same PR and update the $hotspots_file entry." >&2
	status=1
fi

if [ "$status" -ne 0 ]; then
	exit "$status"
fi

echo "check-conflict-hotspots: all modified upstream files are listed in $hotspots_file; $hacking_file names every fork-added GTK file and workflow; patch sizes are within budget."
exit 0
