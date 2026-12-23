"""Check that upstream-sync.yml runs upstream-tests.yml on the sync branch.

Sync PRs are opened with GITHUB_TOKEN, which never fires `pull_request`, so
upstream-sync.yml has to call upstream-tests.yml itself. These checks read the
workflow text, so they need no YAML package.
"""

from pathlib import Path
import re
import unittest

WORKFLOWS = Path(__file__).parents[2] / "workflows"
SYNC = (WORKFLOWS / "upstream-sync.yml").read_text()
TESTS = (WORKFLOWS / "upstream-tests.yml").read_text()


def jobs(text):
    """Map each job name to the text of its block."""
    parts = re.split(r"^  ([\w-]+):\n", text.split("\njobs:\n", 1)[1], flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def triggers(text):
    block = re.search(r"^on:\n(.*?)(?=^\S)", text, flags=re.M | re.S).group(1)
    return set(re.findall(r"^  (\w+):", block, flags=re.M))


class SyncCallsTests(unittest.TestCase):
    def caller(self):
        callers = [
            block
            for block in jobs(SYNC).values()
            if "uses: $/.github/workflows/upstream-tests.yml\n" in block
        ]
        self.assertEqual(len(callers), 1, "no job calls upstream-tests.yml")
        return callers[0]

    def test_runs_only_when_a_branch_was_pushed(self):
        caller = self.caller()
        self.assertIn("    needs: rebase\n", caller)
        self.assertIn("    if: needs.rebase.outputs.branch != ''\n", caller)
        self.assertIn("      ref: ${{ needs.rebase.outputs.branch }}\n", caller)

        rebase = jobs(SYNC)["rebase"]
        self.assertIn("      branch: ${{ steps.push.outputs.branch }}\n", rebase)
        push = next(s for s in rebase.split("      - name: ") if "id: push\n" in s)
        self.assertIn("steps.rebase.outputs.clean == 'true'", push)
        self.assertLess(push.index("git push origin"), push.index("GITHUB_OUTPUT"))

    def test_caller_is_read_only(self):
        caller = self.caller()
        self.assertIn("    permissions:\n      contents: read\n", caller)
        self.assertNotIn("write", caller)
        self.assertNotIn("secrets:", caller)


class CalledWorkflowTests(unittest.TestCase):
    def test_triggers(self):
        self.assertEqual(
            triggers(TESTS),
            {"pull_request", "schedule", "workflow_dispatch", "workflow_call"},
        )

    def test_every_job_checks_out_the_requested_ref(self):
        ref = (
            "          ref: ${{ inputs.ref || "
            "(github.event_name == 'schedule' && 'ptyxis-port') || '' }}\n"
        )
        for name, block in jobs(TESTS).items():
            with self.subTest(job=name):
                self.assertEqual(block.count("uses: actions/checkout@"), 1)
                self.assertIn(ref, block)

    def test_every_job_stays_off_ordinary_prs(self):
        gate = (
            "    if: >-\n"
            "      github.event_name != 'pull_request' ||\n"
            "      startsWith(github.head_ref, 'upstream-sync/') ||\n"
            "      contains(github.event.pull_request.labels.*.name, 'upstream-sync')\n"
        )
        for name, block in jobs(TESTS).items():
            with self.subTest(job=name):
                self.assertIn(gate, block)

    def test_called_run_has_its_own_concurrency_group(self):
        # Without inputs.ref the called run shares github.ref with the weekly
        # run, and one would cancel the other.
        self.assertIn(
            "  group: upstream-tests-${{ inputs.ref || "
            "github.event.pull_request.number || github.ref }}\n",
            TESTS,
        )


if __name__ == "__main__":
    unittest.main()
