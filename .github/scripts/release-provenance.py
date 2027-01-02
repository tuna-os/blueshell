#!/usr/bin/env python3
"""Derive and verify the upstream Ghostty provenance of a Blueshell build.

Blueshell is a rebase-based fork. The load-bearing release fact is which
upstream Ghostty commit the build sits on, so every release path derives that
field from the git tree and embeds it in the release notes:

* ``append`` adds (or replaces) a marker-delimited provenance section in a
  notes file, preserving any hand-written release notes around it;
* ``verify`` re-derives the same values from the tree and fails unless the
  marker is present, well-formed, and names the same upstream base, fork
  branch, and fork commit;
* ``json`` writes the same values as a release sidecar asset.

The upstream base is the newest upstream commit whose content the build holds.
Normally that is ``git merge-base HEAD <upstream>``. A sync that lands as a
squash commit does not move the merge-base, so until a later sync moves the
merge-base past it the base is the commit named by the newest ``chore: sync
with upstream Ghostty main (<sha>)`` subject. That commit must be in upstream's
history; a malformed or unverifiable subject is an error.
``scripts/check-conflict-hotspots.sh`` picks its base by the same rule.

Exit status is non-zero on any missing or mismatched provenance.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import time

SCHEMA = 1
UPSTREAM_REPOSITORY = "ghostty-org/ghostty"
UPSTREAM_URL = f"https://github.com/{UPSTREAM_REPOSITORY}.git"
FORK_REPOSITORY = "tuna-os/blueshell"
RELEASE_BRANCH = "ptyxis-port"
DEFAULT_UPSTREAM_REF = "refs/remotes/upstream/main"

BLOCK_BEGIN = "<!-- blueshell-release-provenance:begin -->"
BLOCK_END = "<!-- blueshell-release-provenance:end -->"
MARKER_RE = re.compile(r"<!-- blueshell-release-provenance: (\{.*\}) -->")
HEX40_RE = re.compile(r"[0-9a-f]{40}")
SYNC_SUBJECT_PREFIX = "chore: sync with upstream Ghostty main ("
# A squash merge appends " (#<PR>)" to the subject.
SYNC_SUBJECT_RE = re.compile(
    r"chore: sync with upstream Ghostty main \(([0-9a-f]{7,40})\)( \(#[0-9]+\))?"
)

# Fields a published build must keep across the release, from the generated
# notes to the verification run. Upstream tip/behind-count are informational:
# upstream may advance between writing and verifying the same release, and
# that must not fail the check.
IDENTITY_FIELDS = (
    "schema",
    "upstream_repository",
    "upstream_base",
    "fork_repository",
    "fork_branch",
    "fork_commit",
)


class ProvenanceError(Exception):
    pass


def git(repo, *args, check=True):
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        raise ProvenanceError(
            f"git {' '.join(args)} failed: {result.stderr.strip() or result.stdout.strip()}"
        )
    return result.stdout.strip()


def require_commit(value, field):
    if not HEX40_RE.fullmatch(value or ""):
        raise ProvenanceError(f"{field} is not a full 40-hex commit: {value!r}")
    return value


def is_ancestor(repo, ancestor, descendant):
    result = subprocess.run(
        ["git", "-C", str(repo), "merge-base", "--is-ancestor", ancestor, descendant],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode not in (0, 1):
        raise ProvenanceError(f"git merge-base --is-ancestor failed: {result.stderr.strip()}")
    return result.returncode == 0


def find_sync_target(repo, fork_commit, upstream_ref):
    """Return the verified upstream commit of the newest sync commit, or None."""
    # --grep also matches commit bodies, so filter the subjects.
    subjects = git(
        repo, "log", "--format=%s", f"--grep=^{SYNC_SUBJECT_PREFIX}", fork_commit
    ).split("\n")
    subject = next((s for s in subjects if s.startswith(SYNC_SUBJECT_PREFIX)), None)
    if subject is None:
        return None
    match = SYNC_SUBJECT_RE.fullmatch(subject)
    if not match:
        raise ProvenanceError(f"malformed upstream sync target in commit subject: {subject!r}")
    target = git(
        repo, "rev-parse", "--verify", "--quiet", f"{match[1]}^{{commit}}", check=False
    )
    if not target:
        raise ProvenanceError(f"sync target {match[1]} does not name a commit")
    require_commit(target, "sync target")
    # Otherwise a subject naming a fork commit would become the upstream base.
    if not is_ancestor(repo, target, upstream_ref):
        raise ProvenanceError(f"sync target {target} is not an upstream commit")
    return target


def detect_fork_branch(repo, fork_commit, hint=None):
    """Name the release branch from the refs that contain the build commit."""
    if hint:
        return hint
    current = git(repo, "symbolic-ref", "-q", "--short", "HEAD", check=False)
    if current and current != "HEAD":
        return current
    refs = git(
        repo,
        "for-each-ref",
        "--format=%(refname:short)",
        "--contains",
        fork_commit,
        "refs/remotes/origin",
    ).splitlines()
    for candidate in refs:
        if candidate == f"origin/{RELEASE_BRANCH}":
            return RELEASE_BRANCH
    if refs:
        return refs[0].removeprefix("origin/")
    # A detached checkout with no fetched remote branches (for example a
    # local `git clone --no-checkout` test) still belongs to this fork.
    return RELEASE_BRANCH


def derive(repo, upstream_ref=DEFAULT_UPSTREAM_REF, fork_branch=None):
    repo = Path(repo)
    fork_commit = require_commit(git(repo, "rev-parse", "HEAD"), "fork commit")
    upstream_base = git(repo, "merge-base", fork_commit, upstream_ref)
    require_commit(upstream_base, "upstream base")
    # The merge-base must be an ancestor of the build. This is what makes it
    # the commit the last rebase or merge actually landed on.
    if git(repo, "merge-base", fork_commit, upstream_base) != upstream_base:
        raise ProvenanceError("upstream base is not an ancestor of the fork commit")
    # A squash-landed sync leaves the merge-base behind. Once a later sync moves
    # the merge-base past the target, the target is stale.
    sync_target = find_sync_target(repo, fork_commit, upstream_ref)
    if sync_target and is_ancestor(repo, upstream_base, sync_target):
        upstream_base = sync_target
    upstream_tip = require_commit(git(repo, "rev-parse", upstream_ref), "upstream tip")
    behind = int(git(repo, "rev-list", "--count", f"{upstream_base}..{upstream_tip}"))
    return {
        "schema": SCHEMA,
        "upstream_repository": UPSTREAM_REPOSITORY,
        "upstream_base": upstream_base,
        "upstream_base_short": upstream_base[:9],
        "upstream_base_date": git(repo, "show", "-s", "--format=%cs", upstream_base),
        "upstream_base_subject": git(repo, "show", "-s", "--format=%s", upstream_base),
        "upstream_tip": upstream_tip,
        "upstream_commits_behind": behind,
        "fork_repository": FORK_REPOSITORY,
        "fork_branch": detect_fork_branch(repo, fork_commit, fork_branch),
        "fork_commit": fork_commit,
    }


def _table_cell(value):
    # Keep generated notes on one line and out of the Markdown table's way.
    # Escape the table delimiter only: HTML entities would make the visible
    # subject harder to read than the actual commit title.
    return str(value).replace("\r", " ").replace("\n", " ").replace("|", "\\|")


def render_section(provenance):
    """Human-readable provenance block, ending in a machine-verifiable marker."""
    base = provenance["upstream_base"]
    tip = provenance["upstream_tip"]
    fork_commit = provenance["fork_commit"]
    upstream_repo = provenance["upstream_repository"]
    fork_repo = provenance["fork_repository"]
    upstream_url = f"https://github.com/{upstream_repo}"
    fork_url = f"https://github.com/{fork_repo}"
    compare = f"{upstream_url}/compare/{base}...{tip}"
    subject = _table_cell(provenance["upstream_base_subject"])
    date = _table_cell(provenance["upstream_base_date"])
    branch = _table_cell(provenance["fork_branch"])
    # A commit subject may contain "--" (which would close the HTML
    # comment early). Escaped dashes are still the same JSON string.
    marker = json.dumps(provenance, sort_keys=True, separators=(",", ":"))
    marker = marker.replace("--", "\\u002d\\u002d")
    return "\n".join(
        [
            BLOCK_BEGIN,
            "## Build provenance",
            "",
            "Derived from this build's git history. The upstream base is the Ghostty "
            "commit this fork was last synced to; the release check re-derives it, so "
            "it cannot be missing or stale.",
            "",
            "| Field | Value |",
            "| --- | --- |",
            f"| Upstream Ghostty base | [`{base[:9]}`]({upstream_url}/commit/{base}) "
            f"— {subject} ({date})<br>`{base}` |",
            f"| Upstream commits since base | [{provenance['upstream_commits_behind']}]({compare}) "
            f"(through `{tip[:9]}`) |",
            f"| Blueshell fork commit | [`{fork_commit[:9]}`]({fork_url}/commit/{fork_commit})<br>"
            f"`{fork_commit}` |",
            f"| Fork branch | `{branch}` |",
            "",
            f"<!-- blueshell-release-provenance: {marker} -->",
            BLOCK_END,
        ]
    )


def extract_block(notes):
    if notes.count(BLOCK_BEGIN) != 1 or notes.count(BLOCK_END) != 1:
        raise ProvenanceError("release notes must contain exactly one provenance section")
    start = notes.index(BLOCK_BEGIN)
    end = notes.index(BLOCK_END)
    if end < start:
        raise ProvenanceError("provenance section end marker precedes its begin marker")
    return notes[start : end + len(BLOCK_END)]


def append_section(notes, section):
    """Replace a previous generated section, keeping hand-written notes."""
    if notes.count(BLOCK_BEGIN) != notes.count(BLOCK_END):
        raise ProvenanceError("existing release notes have unbalanced provenance markers")
    while BLOCK_BEGIN in notes:
        start = notes.index(BLOCK_BEGIN)
        end_start = notes.index(BLOCK_END)
        if end_start < start:
            raise ProvenanceError("existing provenance markers are out of order")
        if notes.find(BLOCK_BEGIN, start + len(BLOCK_BEGIN), end_start) != -1:
            raise ProvenanceError("existing provenance markers are nested")
        end = end_start + len(BLOCK_END)
        notes = notes[:start] + notes[end:]
    if BLOCK_END in notes:
        raise ProvenanceError("existing release notes have an unmatched provenance end marker")
    kept = notes.rstrip()
    return (kept + "\n\n" if kept else "") + section.rstrip() + "\n"


def verify_identity(actual, expected, source):
    if not isinstance(actual, dict):
        raise ProvenanceError(f"{source} must be a JSON object")
    for field in IDENTITY_FIELDS:
        if field not in actual:
            raise ProvenanceError(f"{source} is missing {field!r}")
        if actual[field] != expected[field]:
            raise ProvenanceError(
                f"provenance mismatch for {field}: {source} has {actual[field]!r}, "
                f"tree derives {expected[field]!r}"
            )
    require_commit(actual["upstream_base"], "recorded upstream base")
    require_commit(actual["fork_commit"], "recorded fork commit")
    return actual


def verify_json(path, expected):
    try:
        actual = json.loads(Path(path).read_text())
    except json.JSONDecodeError as error:
        raise ProvenanceError(f"malformed provenance JSON: {error}") from error
    return verify_identity(actual, expected, "provenance metadata")


def verify_notes(notes, expected):
    block = extract_block(notes)
    # Greedy on purpose: a JSON object may contain "}" inside a string
    # (for example a commit subject), and the marker line is single-line.
    matches = MARKER_RE.findall(block)
    if len(matches) != 1:
        raise ProvenanceError("provenance section must contain exactly one machine-readable marker")
    try:
        actual = json.loads(matches[0])
    except json.JSONDecodeError as error:
        raise ProvenanceError(f"malformed provenance marker: {error}") from error
    return verify_identity(actual, expected, "provenance marker")


def ensure_upstream(repo, remote, url, ref, attempts=3):
    """Fetch upstream's main so the upstream base can be derived, never assumed."""
    remotes = git(repo, "remote").splitlines()
    if remote in remotes:
        git(repo, "remote", "set-url", remote, url)
    else:
        git(repo, "remote", "add", remote, url)
    destination = f"refs/remotes/{remote}/main"
    refspec = f"+refs/heads/main:{destination}"
    last_error = None
    for attempt in range(1, attempts + 1):
        # Blobless first: merge-base and commit subjects need the graph and
        # commit objects only, not every historical file's contents.
        for extra in (("--filter=blob:none",), ()):
            try:
                git(repo, "fetch", "--no-tags", "--force", *extra, remote, refspec)
                return destination
            except ProvenanceError as error:
                last_error = error
        if attempt < attempts:
            time.sleep(attempt * 5)
    raise ProvenanceError(f"could not fetch {url} main: {last_error}")


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path("."), help="git checkout to derive from")
    parser.add_argument("--upstream-ref", default=DEFAULT_UPSTREAM_REF)
    parser.add_argument("--upstream-remote", default="upstream")
    parser.add_argument("--upstream-url", default=UPSTREAM_URL)
    parser.add_argument(
        "--fetch-upstream",
        action="store_true",
        help="fetch the upstream main ref before deriving (release jobs)",
    )
    parser.add_argument(
        "--from-json",
        type=Path,
        default=None,
        help=(
            "use an already-derived provenance JSON instead of reading git; "
            "used so a release's notes and sidecar are one atomic snapshot"
        ),
    )
    parser.add_argument(
        "--fork-branch",
        default=None,
        help=argparse.SUPPRESS,  # tests only; CI derives the branch from refs
    )
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("derive", help="print derived provenance JSON")

    append = commands.add_parser("append", help="add/replace provenance in a notes file")
    append.add_argument("--notes-file", type=Path, required=True)

    verify = commands.add_parser("verify", help="verify a notes file against this tree")
    verify.add_argument("--notes-file", type=Path, required=True)

    verify_json_command = commands.add_parser(
        "verify-json", help="verify a provenance sidecar asset against this tree"
    )
    verify_json_command.add_argument("--provenance-file", type=Path, required=True)

    json_command = commands.add_parser("json", help="write derived provenance as a sidecar asset")
    json_command.add_argument("--output", type=Path, required=True)
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        upstream_ref = args.upstream_ref
        if args.fetch_upstream:
            upstream_ref = ensure_upstream(
                args.repo, args.upstream_remote, args.upstream_url, args.upstream_ref
            )
        if args.from_json:
            if args.command == "derive":
                raise ProvenanceError("--from-json does not apply to derive")
            try:
                provenance = json.loads(args.from_json.read_text())
            except json.JSONDecodeError as error:
                raise ProvenanceError(f"malformed provenance JSON: {error}") from error
            if not isinstance(provenance, dict):
                raise ProvenanceError("provenance JSON must be a JSON object")
            for field in IDENTITY_FIELDS:
                if field not in provenance:
                    raise ProvenanceError(f"provenance JSON is missing {field!r}")
        else:
            provenance = derive(args.repo, upstream_ref, args.fork_branch)
        if args.command == "derive":
            print(json.dumps(provenance, indent=2, sort_keys=True))
        elif args.command == "json":
            args.output.write_text(json.dumps(provenance, indent=2, sort_keys=True) + "\n")
            print(f"wrote {args.output}")
        elif args.command == "append":
            notes = args.notes_file.read_text() if args.notes_file.exists() else ""
            args.notes_file.write_text(append_section(notes, render_section(provenance)))
            print(f"recorded provenance in {args.notes_file}")
        elif args.command in ("verify", "verify-json"):
            if args.command == "verify":
                verify_notes(args.notes_file.read_text(), provenance)
            else:
                verify_json(args.provenance_file, provenance)
            print(
                "provenance OK: upstream "
                f"{provenance['upstream_base']} ({provenance['upstream_base_short']}), "
                f"fork {provenance['fork_repository']}/{provenance['fork_branch']} "
                f"at {provenance['fork_commit']}"
            )
    except (ProvenanceError, OSError) as error:
        print(f"release provenance check failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())