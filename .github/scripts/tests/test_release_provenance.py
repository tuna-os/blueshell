"""Tests for release-provenance.py against a real local Git history.

The fixture builds a miniature rebase fork: an "upstream" repository with a
main branch, and a fork that rebases a patch on top of one upstream commit
while upstream moves ahead. No network and no GitHub.
"""
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

SPEC = importlib.util.spec_from_file_location(
    "release_provenance", Path(__file__).parents[1] / "release-provenance.py"
)
provenance = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(provenance)


def run(repo, *args):
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    ).stdout.strip()


def init_repo(path):
    path.mkdir(parents=True)
    run(path, "init", "-q", "-b", "main")
    run(path, "config", "user.name", "Fixture")
    run(path, "config", "user.email", "fixture@example.com")
    run(path, "config", "commit.gpgsign", "false")


def commit(path, message, filename=None):
    if filename is None:
        filename = "file.txt"
    target = path / filename
    target.write_text(target.read_text() + message + "\n" if target.exists() else message + "\n")
    run(path, "add", "-A")
    run(path, "commit", "-q", "-m", message)
    return run(path, "rev-parse", "HEAD")


class ProvenanceFixture(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.upstream = root / "upstream"
        self.fork = root / "fork"
        self.notes = root / "release-notes.md"

        init_repo(self.upstream)
        self.u1 = commit(self.upstream, "upstream: first")
        self.u2 = commit(self.upstream, "upstream: second")
        self.u3 = commit(self.upstream, "upstream: third", "upstream-only.txt")

        init_repo(self.fork)
        run(self.fork, "remote", "add", "upstream", str(self.upstream))
        run(self.fork, "fetch", "-q", "upstream", "main")
        run(self.fork, "checkout", "-q", "-b", "ptyxis-port", self.u2)
        self.f1 = commit(self.fork, "fork: ptyxis patch")
        run(self.fork, "remote", "add", "origin", "https://github.com/tuna-os/blueshell.git")
        run(self.fork, "update-ref", "refs/remotes/origin/ptyxis-port", self.f1)

    def invoke(self, *args, repo=None, expect=0):
        argv = ["--repo", str(repo or self.fork), *args]
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            status = provenance.main(argv)
        self.assertEqual(status, expect, stderr.getvalue())
        return stdout.getvalue(), stderr.getvalue()

    def derive(self, **kwargs):
        out, _ = self.invoke("derive", **kwargs)
        return json.loads(out)

    # -- derivation -------------------------------------------------------

    def test_derives_rebased_upstream_base_and_fork_commit(self):
        data = self.derive()
        self.assertEqual(data["schema"], 1)
        self.assertEqual(data["upstream_repository"], "ghostty-org/ghostty")
        self.assertEqual(data["upstream_base"], self.u2)
        self.assertEqual(data["upstream_base_short"], self.u2[:9])
        self.assertEqual(data["upstream_base_subject"], "upstream: second")
        self.assertEqual(data["upstream_tip"], self.u3)
        self.assertEqual(data["upstream_commits_behind"], 1)
        self.assertEqual(data["fork_repository"], "tuna-os/blueshell")
        self.assertEqual(data["fork_branch"], "ptyxis-port")
        self.assertEqual(data["fork_commit"], self.f1)

    def test_upstream_base_is_full_commit_and_ancestor(self):
        data = self.derive()
        self.assertRegex(data["upstream_base"], r"^[0-9a-f]{40}$")
        run(self.fork, "merge-base", "--is-ancestor", data["upstream_base"], "HEAD")

    def test_fetch_upstream_populates_the_base_ref(self):
        clone = Path(self.temp.name) / "clone"
        subprocess.run(
            ["git", "clone", "-q", "--no-checkout", str(self.fork), str(clone)],
            check=True,
        )
        run(clone, "config", "user.name", "Fixture")
        run(clone, "config", "user.email", "fixture@example.com")
        run(clone, "checkout", "-q", "-B", "ptyxis-port", self.f1)
        data = self.derive(
            repo=clone,
            **{},
        ) if False else None
        out, _ = self.invoke(
            "--repo",
            str(clone),
            "--fetch-upstream",
            "--upstream-url",
            str(self.upstream),
            "derive",
        )
        self.assertEqual(json.loads(out)["upstream_base"], self.u2)
        self.assertEqual(out.count(self.u2), 1)
        self.assertIn("upstream", run(clone, "remote").split())

    def test_fetch_upstream_retries_then_succeeds(self):
        clone = Path(self.temp.name) / "clone-retry"
        subprocess.run(
            ["git", "clone", "-q", "--no-checkout", str(self.fork), str(clone)],
            check=True,
        )
        run(clone, "checkout", "-q", "-B", "ptyxis-port", self.f1)
        original_git = provenance.git
        calls = {"filtered": 0}

        def flaky(repo, *args, check=True):
            if "--filter=blob:none" in args and calls["filtered"] == 0:
                calls["filtered"] += 1
                raise provenance.ProvenanceError("simulated transient fetch failure")
            return original_git(repo, *args, check=check)

        provenance.git = flaky
        self.addCleanup(setattr, provenance, "git", original_git)
        out, _ = self.invoke(
            "--repo",
            str(clone),
            "--fetch-upstream",
            "--upstream-url",
            str(self.upstream),
            "derive",
        )
        self.assertEqual(calls["filtered"], 1)
        self.assertEqual(json.loads(out)["upstream_base"], self.u2)

    def test_missing_upstream_ref_fails_loudly(self):
        _, err = self.invoke(
            "--upstream-ref",
            "refs/remotes/upstream/does-not-exist",
            "derive",
            expect=1,
        )
        self.assertIn("release provenance check failed", err)

    # -- squash-landed upstream syncs --------------------------------------

    def advance_upstream(self):
        sha = commit(self.upstream, "upstream: fourth", "fourth.txt")
        run(self.fork, "fetch", "-q", "upstream", "main")
        return sha

    def squash_sync(self, target, suffix=" (#1)"):
        """Land upstream's content as one ordinary single-parent commit."""
        run(self.fork, "merge", "-q", "--squash", target)
        subject = f"chore: sync with upstream Ghostty main ({target[:9]}){suffix}"
        run(self.fork, "commit", "-q", "-m", subject)
        return run(self.fork, "rev-parse", "HEAD")

    def fork_commit_with_message(self, *paragraphs):
        messages = [arg for text in paragraphs for arg in ("-m", text)]
        run(self.fork, "commit", "-q", "--allow-empty", *messages)

    def test_squash_landed_sync_derives_the_sync_target(self):
        u4 = self.advance_upstream()
        head = self.squash_sync(self.u3)
        data = self.derive()
        self.assertEqual(data["upstream_base"], self.u3)
        self.assertEqual(data["upstream_base_short"], self.u3[:9])
        self.assertEqual(data["upstream_base_subject"], "upstream: third")
        self.assertEqual(
            data["upstream_base_date"], run(self.upstream, "show", "-s", "--format=%cs", self.u3)
        )
        self.assertEqual(data["upstream_tip"], u4)
        self.assertEqual(data["upstream_commits_behind"], 1)
        self.assertEqual(data["fork_commit"], head)

    def test_newest_of_two_squash_landed_syncs_wins(self):
        u4 = self.advance_upstream()
        self.squash_sync(self.u3)
        self.squash_sync(u4, suffix="")
        data = self.derive()
        self.assertEqual(data["upstream_base"], u4)
        self.assertEqual(data["upstream_commits_behind"], 0)

    def test_recording_the_ancestry_keeps_the_derived_base(self):
        self.advance_upstream()
        self.squash_sync(self.u3)
        before = self.derive()
        run(self.fork, "merge", "-q", "-s", "ours", "-m", "record ancestry", self.u3)
        self.assertEqual(run(self.fork, "merge-base", "HEAD", "upstream/main"), self.u3)
        after = self.derive()
        self.assertEqual(before["upstream_base"], self.u3)
        self.assertEqual(after["upstream_base"], self.u3)
        self.assertEqual(before["upstream_commits_behind"], after["upstream_commits_behind"])

    def test_old_merge_base_is_rejected_after_a_squash_landed_sync(self):
        self.squash_sync(self.u3)
        # What a merge-base-only derivation would have published.
        stale = {**self.derive(), "upstream_base": self.u2}
        self.notes.write_text(provenance.render_section(stale))
        sidecar = Path(self.temp.name) / "provenance.json"
        sidecar.write_text(json.dumps(stale))
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("provenance mismatch for upstream_base", err)
        _, err = self.invoke("verify-json", "--provenance-file", str(sidecar), expect=1)
        self.assertIn("provenance mismatch for upstream_base", err)

    def test_later_real_merge_makes_the_sync_target_stale(self):
        self.squash_sync(self.u3)
        u4 = self.advance_upstream()
        run(self.fork, "merge", "-q", "-m", "merge upstream", "upstream/main")
        data = self.derive()
        self.assertEqual(data["upstream_base"], u4)
        self.assertEqual(data["upstream_commits_behind"], 0)

    def test_later_rebase_makes_the_sync_target_stale(self):
        self.squash_sync(self.u3)
        u4 = self.advance_upstream()
        # Keep the sync commit, which the rebase would otherwise drop as
        # already applied upstream.
        run(
            self.fork, "rebase", "-q", "--reapply-cherry-picks", "--empty=keep", "upstream/main"
        )
        self.assertIn("chore: sync with upstream", run(self.fork, "log", "--format=%s"))
        self.assertEqual(self.derive()["upstream_base"], u4)

    def test_malformed_sync_subject_fails(self):
        for tail in ("(not-a-sha)", "(abc123)", f"({self.u3}) trailing", f"({self.u3}"):
            with self.subTest(tail=tail):
                self.fork_commit_with_message(f"chore: sync with upstream Ghostty main {tail}")
                _, err = self.invoke("derive", expect=1)
                self.assertIn("malformed upstream sync target", err)

    def test_sync_subject_naming_an_unknown_commit_fails(self):
        self.fork_commit_with_message(f"chore: sync with upstream Ghostty main ({'0' * 39}1)")
        _, err = self.invoke("derive", expect=1)
        self.assertIn("does not name a commit", err)

    def test_sync_subject_naming_a_fork_commit_fails(self):
        self.fork_commit_with_message(f"chore: sync with upstream Ghostty main ({self.f1})")
        _, err = self.invoke("derive", expect=1)
        self.assertIn("is not an upstream commit", err)

    def test_sync_text_in_a_commit_body_is_ignored(self):
        self.fork_commit_with_message(
            "docs: describe the sync",
            f"chore: sync with upstream Ghostty main ({self.u3})",
        )
        self.assertEqual(self.derive()["upstream_base"], self.u2)

    # -- notes rendering and round trip ----------------------------------

    def append_notes(self, initial=""):
        if initial:
            self.notes.write_text(initial)
        self.invoke("append", "--notes-file", str(self.notes))
        return self.notes.read_text()

    def test_append_records_both_commits_and_preserves_handwritten_notes(self):
        notes = self.append_notes("## Highlights\n\n- a hand-written change\n")
        self.assertIn("## Highlights", notes)
        self.assertIn("- a hand-written change", notes)
        self.assertIn("## Build provenance", notes)
        self.assertIn(self.u2, notes)
        self.assertIn(self.f1, notes)
        self.assertIn("ghostty-org/ghostty", notes)
        self.assertIn("ptyxis-port", notes)
        self.assertIn("upstream: second", notes)
        self.assertIn(provenance.BLOCK_BEGIN, notes)
        self.assertIn(provenance.BLOCK_END, notes)
        self.assertIn("<!-- blueshell-release-provenance: {", notes)

    def test_append_is_idempotent_and_replaces_previous_section(self):
        first = self.append_notes("## Highlights\n\n- a hand-written change\n")
        second = self.append_notes("## Highlights\n\n- a hand-written change\n")
        self.assertEqual(first, second)
        self.assertEqual(second.count(provenance.BLOCK_BEGIN), 1)
        self.assertEqual(second.count("## Build provenance"), 1)
        self.assertEqual(second.count("- a hand-written change"), 1)

    def test_append_updates_stale_provenance_instead_of_duplicating(self):
        self.append_notes("keep me\n")
        commit(self.upstream, "upstream: fourth", "another-upstream-only.txt")
        run(self.fork, "fetch", "-q", "upstream", "main")
        notes = self.append_notes("keep me\n")
        self.assertEqual(notes.count(provenance.BLOCK_BEGIN), 1)
        self.assertIn("keep me", notes)
        # The base has not moved, so the recorded upstream base is the same;
        # the informational behind count tracks the new upstream tip.
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        self.assertEqual(marker["upstream_base"], self.u2)
        self.assertEqual(marker["upstream_base_subject"], "upstream: second")
        self.assertEqual(marker["upstream_commits_behind"], 2)
        self.assertIn("| Upstream commits since base | [2]", notes)

    def test_append_replaces_duplicate_provenance_sections(self):
        block = self.append_notes("Release notes\n")
        self.notes.write_text(block + "\n" + block)

        notes = self.append_notes()

        self.assertEqual(notes.count(provenance.BLOCK_BEGIN), 1)
        self.invoke("verify", "--notes-file", str(self.notes))

    def test_append_rejects_nested_provenance_markers(self):
        notes = (
            f"Release notes\n{provenance.BLOCK_BEGIN}\nouter\n"
            f"{provenance.BLOCK_BEGIN}\ninner\n{provenance.BLOCK_END}\n"
            f"outer\n{provenance.BLOCK_END}\n"
        )
        self.notes.write_text(notes)

        _, err = self.invoke("append", "--notes-file", str(self.notes), expect=1)

        self.assertIn("nested", err)
        self.assertEqual(self.notes.read_text(), notes)

    def test_verify_accepts_notes_it_just_wrote(self):
        self.append_notes("Release notes\n")
        out, _ = self.invoke("verify", "--notes-file", str(self.notes))
        self.assertIn("provenance OK", out)
        self.assertIn(self.u2, out)
        self.assertIn(self.f1, out)

    def test_verify_tolerates_upstream_advancing_after_release(self):
        self.append_notes("Release notes\n")
        commit(self.upstream, "upstream: later fix", "later.txt")
        run(self.fork, "fetch", "-q", "upstream", "main")
        # The base and both release commits are unchanged, so the release is
        # still the same build. The informational behind count may move.
        self.invoke("verify", "--notes-file", str(self.notes))
        refreshed = self.derive()
        self.assertEqual(refreshed["upstream_base"], self.u2)
        self.assertEqual(refreshed["upstream_commits_behind"], 2)

    # -- one-snapshot notes and sidecar -----------------------------------

    def test_from_json_notes_and_sidecar_are_the_same_snapshot(self):
        output = Path(self.temp.name) / "provenance.json"
        self.invoke("json", "--output", str(output))
        self.invoke("--from-json", str(output), "append", "--notes-file", str(self.notes))
        marker = json.loads(provenance.MARKER_RE.search(self.notes.read_text()).group(1))
        self.assertEqual(marker, json.loads(output.read_text()))
        # The generated snapshot must still verify against the tree.
        self.invoke("verify", "--notes-file", str(self.notes))
        self.invoke("verify-json", "--provenance-file", str(output))

    def test_from_json_rejects_missing_identity_fields(self):
        bad = Path(self.temp.name) / "bad.json"
        bad.write_text(json.dumps({"upstream_base": self.u2}))
        _, err = self.invoke(
            "--from-json", str(bad), "append", "--notes-file", str(self.notes), expect=1
        )
        self.assertIn("missing 'schema'", err)
        self.assertFalse(self.notes.exists())

    def test_from_json_rejects_non_json(self):
        bad = Path(self.temp.name) / "bad.json"
        bad.write_text("not json")
        _, err = self.invoke(
            "--from-json", str(bad), "append", "--notes-file", str(self.notes), expect=1
        )
        self.assertIn("release provenance check failed", err)

    # -- failure modes ----------------------------------------------------

    def test_verify_fails_without_provenance(self):
        self.notes.write_text("Release notes without provenance\n")
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("exactly one provenance section", err)

    def test_verify_fails_on_missing_file(self):
        _, err = self.invoke(
            "verify", "--notes-file", str(Path(self.temp.name) / "absent.md"), expect=1
        )
        self.assertIn("release provenance check failed", err)

    def test_verify_fails_on_stale_upstream_base(self):
        self.notes.write_text(self.append_notes("notes\n").replace(self.u2, self.u1))
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("provenance mismatch for upstream_base", err)

    def test_verify_fails_on_wrong_fork_commit(self):
        self.notes.write_text(self.append_notes("notes\n").replace(self.f1, self.u3))
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("provenance mismatch for fork_commit", err)

    def test_verify_fails_on_wrong_fork_branch(self):
        notes = self.append_notes("notes\n")
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        marker["fork_branch"] = "some-other-branch"
        notes = notes.replace(
            provenance.MARKER_RE.search(notes).group(1),
            json.dumps(marker, sort_keys=True, separators=(",", ":")),
        )
        self.notes.write_text(notes)
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("provenance mismatch for fork_branch", err)

    def test_verify_fails_on_malformed_marker(self):
        notes = self.append_notes("notes\n")
        broken = provenance.MARKER_RE.sub(
            "<!-- blueshell-release-provenance: {not json} -->", notes
        )
        self.notes.write_text(broken)
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("malformed provenance marker", err)

    def test_verify_fails_on_missing_marker_field(self):
        notes = self.append_notes("notes\n")
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        del marker["upstream_base"]
        replacement = json.dumps(marker, sort_keys=True, separators=(",", ":"))
        self.notes.write_text(notes.replace(provenance.MARKER_RE.search(notes).group(1), replacement))
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("missing 'upstream_base'", err)

    def test_subject_with_braces_does_not_break_the_marker(self):
        self.u2 = commit(self.upstream, "config: handle } and { braces", "braces.txt")
        run(self.fork, "fetch", "-q", "upstream", "main")
        run(self.fork, "rebase", "-q", "upstream/main")
        notes = self.append_notes("notes\n")
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        self.assertEqual(marker["upstream_base"], self.u2)
        self.assertIn("} and {", marker["upstream_base_subject"])
        self.invoke("verify", "--notes-file", str(self.notes))

    def test_subject_with_arrow_and_braces_does_not_break_the_marker(self):
        self.u2 = commit(
            self.upstream, "config: handle } --> and { braces", "braces-arrow.txt"
        )
        run(self.fork, "fetch", "-q", "upstream", "main")
        run(self.fork, "rebase", "-q", "upstream/main")
        notes = self.append_notes("notes\n")
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        self.assertEqual(marker["upstream_base"], self.u2)
        self.assertIn("} --> and {", marker["upstream_base_subject"])
        self.invoke("verify", "--notes-file", str(self.notes))

    def test_verify_fails_on_duplicate_provenance_sections(self):
        block = self.append_notes("notes\n")
        self.notes.write_text(block + "\n" + block)
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("exactly one provenance section", err)

    def test_verify_fails_on_unbalanced_markers(self):
        self.notes.write_text(
            f"notes\n{provenance.BLOCK_BEGIN}\n{provenance.BLOCK_END}\n{provenance.BLOCK_END}\n"
        )
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("exactly one provenance section", err)

    def test_verify_json_fails_on_wrong_sidecar(self):
        self.append_notes("notes\n")
        sidecar = Path(self.temp.name) / "provenance.json"
        self.invoke("json", "--output", str(sidecar))
        data = json.loads(sidecar.read_text())
        data["fork_commit"] = self.u3
        sidecar.write_text(json.dumps(data))
        _, err = self.invoke(
            "verify-json", "--provenance-file", str(sidecar), expect=1
        )
        self.assertIn("provenance mismatch for fork_commit", err)

    def test_verify_json_fails_on_malformed_json(self):
        bad = Path(self.temp.name) / "bad.json"
        bad.write_text("{nope")
        _, err = self.invoke("verify-json", "--provenance-file", str(bad), expect=1)
        self.assertIn("malformed provenance JSON", err)

    def test_verify_json_fails_on_non_object(self):
        bad = Path(self.temp.name) / "bad.json"
        bad.write_text("[]")
        _, err = self.invoke("verify-json", "--provenance-file", str(bad), expect=1)
        self.assertIn("must be a JSON object", err)

    def test_verify_fails_on_non_commit_values(self):
        notes = self.append_notes("notes\n")
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        marker["fork_commit"] = "deadbeef"
        replacement = json.dumps(marker, sort_keys=True, separators=(",", ":"))
        self.notes.write_text(notes.replace(provenance.MARKER_RE.search(notes).group(1), replacement))
        _, err = self.invoke("verify", "--notes-file", str(self.notes), expect=1)
        self.assertIn("provenance mismatch for fork_commit", err)

    # -- sidecar and CLI surface -----------------------------------------

    def test_json_writes_the_same_provenance_as_the_marker(self):
        notes = self.append_notes("notes\n")
        output = Path(self.temp.name) / "provenance.json"
        self.invoke("json", "--output", str(output))
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        self.assertEqual(json.loads(output.read_text()), marker)
        self.assertTrue(output.read_text().endswith("\n"))

    def test_table_cells_cannot_break_the_notes_table(self):
        cell = provenance._table_cell("weird | pipes\nand lines")
        self.assertNotIn("\n", cell)
        self.assertEqual(cell, "weird \\| pipes and lines")

    def test_double_dash_in_subject_cannot_break_out_of_marker(self):
        self.u2 = commit(self.upstream, "upstream: guard -- comment terminator", "dash.txt")
        run(self.fork, "fetch", "-q", "upstream", "main")
        # Rebase the fork patch onto the new upstream tip. The derived values,
        # not the rewritten history, remain the authority.
        run(self.fork, "rebase", "-q", "upstream/main")
        self.f1 = run(self.fork, "rev-parse", "HEAD")
        notes = self.append_notes("notes\n")
        marker_text = notes[
            notes.index("<!-- blueshell-release-provenance: {") : notes.index(
                provenance.BLOCK_END
            )
        ]
        self.assertNotIn("guard -- comment", marker_text)
        self.assertIn("guard \\u002d\\u002d comment", marker_text)
        marker = json.loads(provenance.MARKER_RE.search(notes).group(1))
        self.assertEqual(marker["upstream_base"], self.u2)
        self.assertIn("guard -- comment", marker["upstream_base_subject"])
        self.invoke("verify", "--notes-file", str(self.notes))

    def test_help_lists_the_three_release_commands(self):
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            with self.assertRaises(SystemExit) as caught:
                provenance.main(["--help"])
        self.assertEqual(caught.exception.code, 0)
        self.assertIn("append", stdout.getvalue())
        self.assertIn("verify", stdout.getvalue())
        self.assertIn("json", stdout.getvalue())


if __name__ == "__main__":
    unittest.main()