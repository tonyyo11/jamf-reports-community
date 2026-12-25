"""PreToolUse hook for Edit and Write: tell Claude which branch commits touched the file.

This is the "Branch-history check before edit" rule in CLAUDE.md. The hook only adds context.
It never blocks an edit: a file outside a git repository adds nothing, and a history that
cannot be read is reported as unread, not as zero commits. Python rather than zsh, because
cloud sessions have no zsh.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

BASE = "origin/main"
SHOWN = 8


def git(folder: Path, *args: str) -> str | None:
    try:
        done = subprocess.run(["git", "-C", str(folder), *args], capture_output=True,
                              text=True, errors="replace", timeout=10, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout.strip() if done.returncode == 0 else None


def history(file: Path) -> str | None:
    """The text for Claude, or None when the file is in no repository."""
    folder = file.parent
    while not folder.is_dir() and folder != folder.parent:
        folder = folder.parent  # Write can create the folder too.
    top = git(folder, "rev-parse", "--show-toplevel")
    if not top:
        return None
    # Resolve the folder only: git tracks a link by its own name.
    file = file.parent.resolve() / file.name
    try:
        name = file.relative_to(Path(top).resolve()).as_posix()
    except ValueError:
        return None
    log = git(Path(top), "log", "--oneline", "--no-decorate", "--no-show-signature",
              f"{BASE}..HEAD", "--", f":(literal){name}")
    if log is None:
        return f"Branch history of {name} could not be read (is {BASE} fetched?)."
    commits = log.splitlines()
    text = f"Branch history: {len(commits)} commits in {BASE}..HEAD touch {name}"
    if not commits:
        return text + "."
    if len(commits) > SHOWN:
        text += f", newest {SHOWN} shown"
    return "\n".join([text + ":", *commits[:SHOWN]])


def main() -> None:
    try:
        path = json.load(sys.stdin)["tool_input"]["file_path"]
    except (ValueError, KeyError, TypeError):
        return
    text = history(Path(path))
    if text:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "additionalContext": text}}))


if __name__ == "__main__":
    main()
