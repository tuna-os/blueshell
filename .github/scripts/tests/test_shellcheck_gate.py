"""Tests that ptyxis-tests.yml keeps a working shellcheck gate.

Upstream's shellcheck job never runs on this fork, so the step in
ptyxis-tests.yml is the only shell lint here. These tests take the step's
script out of the workflow and run it against small fixture trees, so they
fail if the step is removed, disabled, or stops catching bad scripts.

Needs shellcheck and bash on PATH. No network, and no YAML package.
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest

WORKFLOW = Path(__file__).parents[2] / "workflows" / "ptyxis-tests.yml"

GOOD = "#!/bin/bash\necho ok\n"
# SC2164 (warning): cd without a failure check.
BAD = "#!/bin/bash\ncd /nonexistent\necho ok\n"


def shellcheck_step(text):
    """Return the lines of the step named shellcheck, dedented."""
    lines = text.splitlines()
    starts = [i for i, line in enumerate(lines) if re.fullmatch(r" *- name: shellcheck", line)]
    if len(starts) != 1:
        raise AssertionError(f"expected one shellcheck step in {WORKFLOW.name}, found {len(starts)}")
    start = starts[0]
    indent = lines[start].index("-")
    step = [" " * (indent + 2) + lines[start][indent + 2:]]
    for line in lines[start + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) <= indent:
            break
        step.append(line)
    return textwrap.dedent("\n".join(step)).splitlines()


class ShellcheckGate(unittest.TestCase):
    def setUp(self):
        self.step = shellcheck_step(WORKFLOW.read_text())
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.bin = Path(temp.name) / "bin"
        self.tree = Path(temp.name) / "tree"
        self.bin.mkdir()
        # The step installs shellcheck with sudo apt-get; make that a no-op.
        sudo = self.bin / "sudo"
        sudo.write_text("#!/bin/sh\nexit 0\n")
        sudo.chmod(0o755)
        self.write("scripts/good.sh", GOOD)

    def write(self, name, content):
        path = self.tree / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def run_gate(self):
        self.assertIn("run: |", self.step)
        body = self.step[self.step.index("run: |") + 1:]
        # Actions runs a step without an explicit shell as `bash -e`.
        return subprocess.run(
            ["bash", "-e", "-c", textwrap.dedent("\n".join(body))],
            cwd=self.tree,
            env={**os.environ, "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}"},
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )

    def test_step_is_unconditional_and_blocking(self):
        keys = {line.split(":")[0] for line in self.step if re.match(r"[a-z-]+:", line)}
        self.assertEqual(keys, {"name", "run"})

    def test_clean_tree_passes(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_bad_script_fails(self):
        for name in ("test/ui/bad.sh", "nix/build-support/bad.bash", ".github/scripts/bad.sh"):
            with self.subTest(name=name):
                self.write(name, BAD)
                result = self.run_gate()
                (self.tree / name).unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("SC2164", result.stdout)
                self.assertIn(name, result.stdout)

    def test_generated_and_vendored_trees_are_skipped(self):
        for name in ("zig-out", "macos/build", ".git", "zig-pkg"):
            self.write(f"{name}/bad.sh", BAD)
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout)


if __name__ == "__main__":
    unittest.main()
