---
name: catalog-union
description: Merge app/Localization/Localizable.xcstrings three-way as JSON, so branches that add or translate different keys merge without a text conflict, and check a catalog for conflict markers and key order. Use when git reports a conflict in Localizable.xcstrings, or after any hand edit of it in a merge.
argument-hint: "--check app/Localization/Localizable.xcstrings"
allowed-tools: Bash(python3 -I ${CLAUDE_SKILL_DIR}/scripts/catalog_union.py *)
---

# Catalog union

Parallel branches that each add or translate keys in `Localizable.xcstrings` conflict as text
although they touch different keys. `catalog_union.py` merges the three versions as JSON and
writes the file in the format `app/scripts/sync-strings.zsh` writes (sorted keys, 2-space indent,
` : ` separator, no escaping of non-ASCII, trailing newline as the base has it).

## One-time setup per clone

`.gitattributes` already routes the catalog to the driver (`merge=xcstrings-union`). Git reads the
driver command from local config, so each clone runs once:

```
git config merge.xcstrings-union.driver "python3 .claude/skills/catalog-union/scripts/catalog_union.py --driver %O %A %B"
```

Git runs the driver from the top of the worktree, whichever subfolder or worktree you merge
from, so the relative path works (checked with a merge started in a subfolder). The driver also
runs for `git rebase`, `git cherry-pick` and `gh stack rebase`, since they all use git's merge
machinery. A branch without the script fails safe: git cannot run the command, treats the merge as
a conflict, and leaves the file for a hand merge. Without the config, git falls back to its text
merge.

## Rules

Per top-level field, per key under `strings`, per field of a key, and per language under
`localizations` (a language entry is merged whole):

- added on one side only: take it; deleted on one side and unchanged on the other: delete
- changed on one side only: take the change; same change on both sides: take it
- changed differently on both sides, or deleted on one and changed on the other: conflict

Both sides adding the same new key merge as a union: their languages combine, and only the same
language added with different text conflicts. Values compare as serialized JSON, so `1`, `true`
and `1.0` differ. An empty base (add/add of the whole file) is treated as `{}`.

On a conflict the driver prints each path (`strings > <key> > localizations > <lang>`) and exits 1.
It writes the merged catalog to the file, with every non-conflicting change from both sides and
ours' value at each conflicting leaf, plus a top-level `__catalog_union_conflict__` key listing the
paths. `--check` rejects that key, so a `git add` without a hand resolution fails the check and
the catalog JSON loads in `LocalizationCatalogTests` carry an unknown key. Resolve the listed keys,
then delete the marker key.

## By hand

`python3 -I ${CLAUDE_SKILL_DIR}/scripts/catalog_union.py $ARGUMENTS` with `--check FILE`: exit 0
when the file is valid JSON, has no conflict markers and equals the sorted sync-strings format
(a trailing newline is tolerated); exit 1 (conflict marker key, unsorted) or 2 (unreadable or invalid input) with the reason
otherwise. The script never stages
or commits anything.

Self-check: `python3 ${CLAUDE_SKILL_DIR}/scripts/test_catalog_union.py`.
