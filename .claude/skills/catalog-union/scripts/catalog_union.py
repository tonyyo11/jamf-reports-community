#!/usr/bin/env python3
"""Three-way merge for app/Localization/Localizable.xcstrings.

Git merge driver: catalog_union.py --driver BASE OURS THEIRS  (result written to OURS)
By hand:          catalog_union.py --check FILE
Exit 0 merged or clean, 1 conflict or check finding, 2 unreadable input.
"""

import json
import re
import sys

MISSING = object()
# A language entry (root > strings > key > localizations > lang) is merged whole.
ATOMIC_DEPTH = 4
MARKER = re.compile(r"^(<{7}|={7}|>{7})( |$)", re.M)


class Conflict(Exception):
    pass


def dump(data):
    # Same call as app/scripts/sync-strings.zsh, so a merged file equals what it would write.
    return json.dumps(
        data, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : ")
    )


def load(path):
    try:
        with open(path, encoding="utf8") as f:
            text = f.read()
    except OSError as e:
        sys.exit(f"catalog_union: cannot read {path}: {e}")
    if MARKER.search(text):
        sys.exit(f"catalog_union: conflict markers in {path}")
    try:
        return text, json.loads(text)
    except ValueError as e:
        sys.exit(f"catalog_union: {path} is not valid JSON: {e}")


def merge(base, ours, theirs, path, conflicts):
    if ours == theirs:
        return ours
    if ours == base:
        return theirs
    if theirs == base:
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
    (bt, b), (ot, o), (_, t) = load(base_p), load(ours_p), load(theirs_p)
    conflicts = []
    merged = merge(b, o, t, (), conflicts)
    if conflicts:
        for p in conflicts:
            print("catalog_union: conflict at " + " > ".join(p), file=sys.stderr)
        return 1
    # sync-strings writes no trailing newline; keep whatever the base has.
    with open(ours_p, "w", encoding="utf8") as f:
        f.write(dump(merged) + ("\n" if bt.endswith("\n") else ""))
    return 0


def main_check(path):
    text, data = load(path)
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
