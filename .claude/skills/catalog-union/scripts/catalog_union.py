#!/usr/bin/env python3
"""Three-way merge for app/Localization/Localizable.xcstrings.

Git merge driver: catalog_union.py --driver BASE OURS THEIRS  (result written to OURS)
By hand:          catalog_union.py --check FILE
Exit 0 merged or clean, 1 conflict or check finding, 2 unreadable input.

On a conflict the merged tree (ours' value at each conflicting leaf) is still written, with a
top-level CONFLICT_KEY listing the paths, so a careless `git add` fails --check.
"""

import json
import os
import re
import shutil
import sys
import tempfile

MISSING = object()
# A language entry (root > strings > key > localizations > lang) is merged whole.
ATOMIC_DEPTH = 4
CONFLICT_KEY = "__catalog_union_conflict__"
MARKER = re.compile(r"^(<{7}|={7}|>{7})( |$)", re.M)


class Conflict(Exception):
    pass


def dump(data):
    # Same call as app/scripts/sync-strings.zsh, so a merged file equals what it would write.
    return json.dumps(
        data, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : ")
    )


def fail(msg):
    print(f"catalog_union: {msg}", file=sys.stderr)
    sys.exit(2)


def load(path, empty_ok=False):
    try:
        with open(path, encoding="utf8") as f:
            text = f.read()
    except (OSError, UnicodeDecodeError) as e:
        fail(f"cannot read {path}: {e}")
    if empty_ok and not text.strip():  # add/add: git passes an empty %O
        return text, {}
    if MARKER.search(text):
        fail(f"conflict markers in {path}")
    try:
        return text, json.loads(text)
    except ValueError as e:
        fail(f"{path} is not valid JSON: {e}")


def same(a, b):
    # Plain == calls 1, true and 1.0 equal; the serialized form does not.
    if a is MISSING or b is MISSING:
        return a is b
    return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)


def write_atomic(path, text):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(path)))
    try:
        with os.fdopen(fd, "w", encoding="utf8") as f:
            f.write(text)
        shutil.copymode(path, tmp)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def merge(base, ours, theirs, path, conflicts):
    if same(ours, theirs):
        return ours
    if same(ours, base):
        return theirs
    if same(theirs, base):
        return ours
    if all(isinstance(v, dict) for v in (ours, theirs)) and len(path) < ATOMIC_DEPTH:
        b = base if isinstance(base, dict) else {}
        out = {}
        for k in sorted(set(b) | set(ours) | set(theirs)):
            v = merge(b.get(k, MISSING), ours.get(k, MISSING), theirs.get(k, MISSING),
                      path + (k,), conflicts)
            if v is not MISSING:
                out[k] = v
        return out
    conflicts.append(path)
    return ours


def main_driver(base_p, ours_p, theirs_p):
    (bt, b), (ot, o), (_, t) = load(base_p, empty_ok=True), load(ours_p), load(theirs_p)
    conflicts = []
    merged = merge(b, o, t, (), conflicts)
    paths = [" > ".join(p) for p in conflicts]
    if paths:
        merged[CONFLICT_KEY] = paths
        for p in paths:
            print("catalog_union: conflict at " + p, file=sys.stderr)
    # sync-strings writes no trailing newline; keep whatever the base has (ours for an empty base).
    newline = (bt if bt.strip() else ot).endswith("\n")
    write_atomic(ours_p, dump(merged) + ("\n" if newline else ""))
    return 1 if paths else 0


def main_check(path):
    text, data = load(path)
    if isinstance(data, dict) and CONFLICT_KEY in data:
        print(f"catalog_union: {path} has unresolved conflicts: {data[CONFLICT_KEY]}",
              file=sys.stderr)
        return 1
    if text.rstrip("\n") != dump(data):
        print(f"catalog_union: {path} is not in sorted sync-strings format", file=sys.stderr)
        return 1
    return 0


def main(argv):
    if len(argv) == 5 and argv[1] == "--driver":
        return main_driver(*argv[2:])
    if len(argv) == 3 and argv[1] == "--check":
        return main_check(argv[2])
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
