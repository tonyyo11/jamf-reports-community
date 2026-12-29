"""Run SwiftLint on two versions of app/Sources and fail only on violations the change adds.

`app/Sources` holds thousands of older violations, so a plain run always fails. A committed
baseline file would go stale with every merge and conflict between stacked branches, and
SwiftLint's own matching includes the number in the message, so one more line in a file that is
already too long reads as a new violation. This lints the base commit and the working tree with
the working tree's app/.swiftlint.yml and compares the counts per file and rule instead:

- a file may hold no more violations of a rule than it had at the base;
- a violation whose line left another file (a move, a rename, a split) is not new. Only a file
  that lost violations of the rule can explain one elsewhere, and file_length, which is about
  the file and not a line, moves only when the old file is gone.

Warnings count like errors: the 100-column limit is a warning in the config.

Usage: swiftlint_new.py [--base REF] [--swiftlint PATH]
  --base defaults to where HEAD left origin/development. A REF given is used as it is.
Exit: 0 nothing new, 1 new violations, 2 the check could not run.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple

SOURCES = "app/Sources"
CONFIG = "app/.swiftlint.yml"
# SwiftLint prints this, exits 0 and uses its own rules when it cannot read the config.
CONFIG_IGNORED = b"Falling back to default configuration"


class CheckError(Exception):
    """The check could not run, which is never a pass."""


class Violation(NamedTuple):
    path: str
    line: int
    rule: str
    reason: str
    text: str


def run(args: list[str], cwd: Path, ok: tuple[int, ...] = (0,), stdin: bytes = b"") -> bytes:
    try:
        done = subprocess.run(args, cwd=cwd, input=stdin, capture_output=True, check=False)
    except OSError as error:
        raise CheckError(f"{args[0]} did not start: {error}") from error
    if done.returncode not in ok:
        tail = done.stderr.decode(errors="replace").strip()[-2000:]
        raise CheckError(f"{' '.join(args[:3])} exited {done.returncode}: {tail}")
    if CONFIG_IGNORED in done.stderr:
        raise CheckError(done.stderr.decode(errors="replace").strip()[-2000:])
    return done.stdout


def parse(payload: bytes, root: Path) -> list[Violation]:
    """Read SwiftLint's JSON report, with paths relative to root and each line's text."""
    try:
        rows = json.loads(payload)
    except ValueError as error:
        raise CheckError(f"SwiftLint printed no JSON report: {error}") from error
    lines: dict[Path, list[str]] = {}
    found = []
    for row in rows:
        file = Path(row["file"]).resolve()
        if file not in lines:
            lines[file] = file.read_text(encoding="utf-8", errors="replace").split("\n")
        number = row["line"] or 1
        text = lines[file][number - 1].strip() if number <= len(lines[file]) else ""
        path = file.relative_to(root.resolve()).as_posix()
        found.append(Violation(path, number, row["rule_id"], row["reason"], text))
    return found


def lint(swiftlint: str, root: Path) -> list[Violation]:
    # No --config: SwiftLint resolves the config's paths against the folder the config is in.
    args = [swiftlint, "lint", "--quiet", "--no-cache", "--reporter", "json"]
    # SwiftLint exits 2 when a violation is an error, which the older ones include.
    return parse(run(args, root / "app", ok=(0, 2)), root)


def new_violations(base: list[Violation], head: list[Violation],
                   gone: frozenset[str] = frozenset()) -> list[Violation]:
    """The head violations that the base does not account for, in path and line order.

    gone holds the paths that the change deleted or renamed.
    """
    base_count = Counter((v.path, v.rule) for v in base)
    head_count = Counter((v.path, v.rule) for v in head)

    unmatched_base = Counter((v.path, v.rule, v.text) for v in base)
    candidates = []
    for violation in head:
        key = (violation.path, violation.rule, violation.text)
        if unmatched_base[key] > 0:
            unmatched_base[key] -= 1
        else:
            candidates.append(violation)

    # What left a file can turn up in another one, up to the number the file lost.
    lost = base_count - head_count
    sources: dict[tuple[str, str], list[str]] = defaultdict(list)
    for (path, rule, text), count in unmatched_base.items():
        if rule != "file_length" or path in gone:
            sources[(rule, text)] += [path] * count

    def take_move(violation: Violation) -> bool:
        paths = sources[(violation.rule, violation.text)]
        while paths:
            source = (paths.pop(), violation.rule)
            if lost[source] > 0:
                lost[source] -= 1
                return True
        return False

    unexplained: dict[tuple[str, str], list[Violation]] = defaultdict(list)
    moved_in: Counter[tuple[str, str]] = Counter()
    for violation in candidates:
        group = (violation.path, violation.rule)
        if head_count[group] <= base_count[group]:
            continue
        if take_move(violation):
            moved_in[group] += 1
        else:
            unexplained[group].append(violation)

    # An edited line can hold an older violation, so a group is reported only for the violations
    # it gained; every line that could be the new one is then listed.
    return sorted(
        violation
        for group, violations in unexplained.items()
        if head_count[group] - base_count[group] - moved_in[group] > 0
        for violation in violations
    )


def export(repo: Path, commit: str, destination: Path) -> None:
    archive = run(["git", "archive", "--format=tar", commit, "--", SOURCES], repo)
    run(["tar", "-xf", "-"], destination, stdin=archive)
    shutil.copyfile(repo / CONFIG, destination / CONFIG)


def base_commit(repo: Path, ref: str | None) -> str:
    if ref is None:
        args = ["git", "merge-base", "origin/development", "HEAD"]
    else:
        args = ["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"]
    return run(args, repo).decode().strip()


def annotation(violation: Violation) -> str:
    message = f"{violation.rule}: {violation.reason}"
    message = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return f"::error file={violation.path},line={violation.line}::{message}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Fail on SwiftLint violations a change adds.")
    parser.add_argument("--base", help="commit to compare with")
    parser.add_argument("--swiftlint", default="swiftlint", help="the SwiftLint binary")
    options = parser.parse_args()

    try:
        top = run(["git", "rev-parse", "--show-toplevel"], Path(__file__).resolve().parent)
        repo = Path(top.decode().strip())
        commit = base_commit(repo, options.base)
        with tempfile.TemporaryDirectory(prefix="swiftlint-base-") as scratch:
            base_root = Path(scratch)
            export(repo, commit, base_root)
            with ThreadPoolExecutor() as pool:
                runs = [pool.submit(lint, options.swiftlint, root)
                        for root in (base_root, repo)]
                base, head = (done.result() for done in runs)
    except CheckError as error:
        print(f"swiftlint_new: {error}", file=sys.stderr)
        return 2

    gone = frozenset(v.path for v in base if not (repo / v.path).exists())
    found = new_violations(base, head, gone)
    for violation in found:
        print(f"{violation.path}:{violation.line}: {violation.rule}: {violation.reason}")
        if os.environ.get("GITHUB_ACTIONS") == "true":
            print(annotation(violation))
    print(f"swiftlint_new: {len(base)} violations at {commit[:8]}, {len(head)} now, "
          f"{len(found)} to look at")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
