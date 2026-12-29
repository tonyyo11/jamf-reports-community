"""Tests for branch_history.py, run through the command .claude/settings.json gives Claude Code."""

from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETTINGS = json.loads((ROOT / ".claude/settings.json").read_text())
COMMAND = SETTINGS["hooks"]["PreToolUse"][0]["hooks"][0]["command"]


def hook(file: Path, project: Path = ROOT) -> str:
    """The context the hook adds. Exit 2 would block the edit, so anything but 0 fails."""
    done = subprocess.run(["sh", "-c", COMMAND], capture_output=True, text=True, check=True,
                          input=json.dumps({"tool_input": {"file_path": str(file)}}),
                          env={**os.environ, "CLAUDE_PROJECT_DIR": str(project)})
    if not done.stdout:
        return ""
    return json.loads(done.stdout)["hookSpecificOutput"]["additionalContext"]


class BranchHistoryTests(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.repo = self.folder / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.commit("base")

    def git(self, *args: str) -> None:
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", *identity, *args], cwd=self.repo, check=True, capture_output=True)

    def commit(self, subject: str) -> None:
        with (self.repo / "a [1].txt").open("a") as file:
            file.write(subject)
        self.git("add", "-A")
        self.git("commit", "-q", "--no-gpg-sign", "-m", subject)

    def test_counts_and_lists_the_commits_since_main(self) -> None:
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        for number in range(10):
            self.commit(f"change {number}")
        lines = hook(self.repo / "a [1].txt").splitlines()
        self.assertIn("10 commits in origin/main..HEAD touch a [1].txt, newest 8", lines[0])
        self.assertEqual(len(lines), 9)
        self.assertTrue(lines[1].endswith("change 9"))
        self.assertIn("0 commits", hook(self.repo / "new/folder/b.txt"))

    def test_an_unread_history_is_not_zero_commits(self) -> None:
        self.assertIn("could not be read", hook(self.repo / "a [1].txt"))

    def test_nothing_is_added_and_nothing_blocked_where_the_hook_cannot_help(self) -> None:
        self.assertEqual(hook(self.folder / "outside.txt"), "")
        self.assertEqual(hook(self.repo / "a [1].txt", project=self.folder / "gone"), "")


if __name__ == "__main__":
    unittest.main()
