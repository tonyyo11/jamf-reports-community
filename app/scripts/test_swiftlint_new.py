"""Tests for swiftlint_new.py. They need git and tar, and use a stub in place of SwiftLint."""

from __future__ import annotations

import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "swiftlint_new.py"
spec = importlib.util.spec_from_file_location("swiftlint_new", SCRIPT)
assert spec and spec.loader
lint = importlib.util.module_from_spec(spec)
sys.modules["swiftlint_new"] = lint
spec.loader.exec_module(lint)

# Reports each line holding BAD, with absolute paths and exit 2, as SwiftLint does for errors.
STUB = """#!{python}
import json, pathlib, sys
if pathlib.Path(".swiftlint.yml").read_text() == "crash":
    print("config is broken", file=sys.stderr)
    sys.exit(1)
if pathlib.Path(".swiftlint.yml").read_text() == "malformed":
    print("warning: Cannot parse \u2013 Falling back to default configuration", file=sys.stderr)
rows = [
    {{"file": str(file.resolve()), "line": number, "rule_id": "bad", "reason": "is bad"}}
    for file in sorted(pathlib.Path("Sources").rglob("*.swift"))
    for number, line in enumerate(file.read_text().splitlines(), 1) if "BAD" in line
]
print(json.dumps(rows))
sys.exit(2 if rows else 0)
"""


def violation(path: str, line: int, text: str, rule: str = "line_length") -> lint.Violation:
    return lint.Violation(path, line, rule, f"reason at {line}", text)


class NewViolationTests(unittest.TestCase):
    def test_a_shifted_line_is_not_new(self) -> None:
        base = [violation("A.swift", 10, "let a")]
        self.assertEqual(lint.new_violations(base, [violation("A.swift", 40, "let a")]), [])

    def test_a_count_in_the_message_is_not_new(self) -> None:
        base = [lint.Violation("A.swift", 900, "file_length", "contains 900", "}")]
        head = [lint.Violation("A.swift", 901, "file_length", "contains 901", "}")]
        self.assertEqual(lint.new_violations(base, head), [])

    def test_an_edited_line_that_was_already_a_violation_is_not_new(self) -> None:
        base = [violation("A.swift", 10, "let a")]
        self.assertEqual(lint.new_violations(base, [violation("A.swift", 10, "let b")]), [])

    def test_an_added_violation_is_new(self) -> None:
        base = [violation("A.swift", 10, "let a")]
        added = violation("A.swift", 11, "let b")
        self.assertEqual(lint.new_violations(base, [*base, added]), [added])

    def test_a_second_copy_of_the_same_line_is_new(self) -> None:
        base = [violation("A.swift", 10, "let a")]
        head = [*base, violation("A.swift", 11, "let a")]
        self.assertEqual(len(lint.new_violations(base, head)), 1)

    def test_another_rule_going_down_does_not_pay_for_a_new_violation(self) -> None:
        base = [violation("A.swift", 10, "let a", rule="comma")]
        head = [violation("A.swift", 10, "let a")]
        self.assertEqual(lint.new_violations(base, head), head)

    def test_a_moved_line_is_not_new_but_a_copied_one_is(self) -> None:
        base = [violation("A.swift", 10, "let a")]
        moved = violation("B.swift", 3, "let a")
        self.assertEqual(lint.new_violations(base, [moved]), [])
        self.assertEqual(lint.new_violations(base, [*base, moved]), [moved])

    def test_a_file_that_kept_its_count_does_not_pay_for_another_file(self) -> None:
        base = [violation("A.swift", 1, "let a")]
        added = violation("B.swift", 1, "let a")
        head = [violation("A.swift", 1, "let b"), added]
        self.assertEqual(lint.new_violations(base, head), [added])

    def test_file_length_moves_only_with_a_file_that_is_gone(self) -> None:
        base = [violation("A.swift", 403, "}", rule="file_length")]
        head = [violation("B.swift", 403, "}", rule="file_length")]
        self.assertEqual(lint.new_violations(base, head), head)
        self.assertEqual(lint.new_violations(base, head, frozenset({"A.swift"})), [])


class CommandTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder)
        self.repo = self.folder / "repo"
        self.sources = self.repo / "app/Sources"
        self.sources.mkdir(parents=True)
        (self.repo / "app/scripts").mkdir()
        shutil.copy(SCRIPT, self.repo / "app/scripts")
        (self.repo / "app/.swiftlint.yml").write_text("")
        (self.sources / "A.swift").write_text("BAD one\nfine\n")
        self.stub = self.folder / "swiftlint"
        self.stub.write_text(STUB.format(python=sys.executable))
        self.stub.chmod(0o755)
        self.git("init", "-q")
        self.commit()

    def git(self, *args: str) -> None:
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", *identity, *args], cwd=self.repo, check=True, capture_output=True)

    def commit(self) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "--no-gpg-sign", "-m", "x")

    def check(self, *extra: str, github: str = "") -> subprocess.CompletedProcess[str]:
        args = [sys.executable, "-I", str(self.repo / "app/scripts/swiftlint_new.py")]
        args += extra or ("--base", "HEAD", "--swiftlint", str(self.stub))
        return subprocess.run(args, capture_output=True, text=True, check=False,
                              env={**os.environ, "GITHUB_ACTIONS": github})

    def test_older_violations_pass(self) -> None:
        done = self.check()
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertIn("1 now, 0 to look at", done.stdout)

    def test_an_uncommitted_violation_fails_and_is_annotated_on_github(self) -> None:
        (self.sources / "A.swift").write_text("BAD one\nBAD two\n")
        done = self.check(github="true")
        self.assertEqual(done.returncode, 1)
        self.assertIn("app/Sources/A.swift:2: bad: is bad", done.stdout)
        self.assertIn("::error file=app/Sources/A.swift,line=2::bad: is bad", done.stdout)
        self.assertNotIn("A.swift:1:", done.stdout)

    def test_a_committed_violation_fails_against_the_commit_before_it(self) -> None:
        (self.sources / "B.swift").write_text("fine\nBAD two\n")
        self.commit()
        self.assertEqual(self.check().returncode, 0)
        done = self.check("--base", "HEAD^", "--swiftlint", str(self.stub))
        self.assertEqual(done.returncode, 1)

    def test_a_check_that_cannot_run_is_not_a_pass(self) -> None:
        missing = self.check("--base", "HEAD", "--swiftlint", str(self.folder / "none"))
        unknown = self.check("--base", "nowhere", "--swiftlint", str(self.stub))
        (self.repo / "app/.swiftlint.yml").write_text("crash")
        crashed = self.check()
        (self.repo / "app/.swiftlint.yml").write_text("malformed")
        ignored = self.check()
        self.assertEqual([d.returncode for d in (missing, unknown, crashed, ignored)], [2] * 4)
        self.assertIn("config is broken", crashed.stderr)


if __name__ == "__main__":
    unittest.main()
