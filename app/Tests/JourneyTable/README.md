# Journey table fixtures

Everything under `fixtures/` is synthetic: made up for `app/scripts/journey-table.zsh`, not
captured from a tenant. The table stages most kinds from `app/Tests/JamfReportsTests/Fixtures/
jamf-cli-data/` (see `JT_BASE` in `app/scripts/journey-table/rows.zsh`); the files here are the
ones that folder lacks. Damaged variants (`null`, truncated, links, oversized, folders) are built
by the rows themselves, since the damage is the point.
