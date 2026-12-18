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

The command runs from the worktree root, where `.claude/skills/` exists. Without the config, git
falls back to its text merge.

## Rules

Per top-level field, per key under `strings`, per field of a key, and per language under
`localizations` (a language entry is merged whole):

- added on one side only: take it; deleted on one side and unchanged on the other: delete
- changed on one side only: take the change; same change on both sides: take it
- changed differently on both sides, or deleted on one and changed on the other: conflict

On a conflict the driver prints each path (`strings > <key> > localizations > <lang>`), exits 1
and leaves the file as it was (ours); resolve those keys by hand. Nothing is guessed.

## By hand

`python3 -I ${CLAUDE_SKILL_DIR}/scripts/catalog_union.py $ARGUMENTS` with `--check FILE`: exit 0
when the file is valid JSON, has no conflict markers and equals the sorted sync-strings format
(a trailing newline is tolerated); exit 1 or 2 with the reason otherwise. The script never stages
or commits anything.

Self-check: `python3 ${CLAUDE_SKILL_DIR}/scripts/test_catalog_union.py`.
