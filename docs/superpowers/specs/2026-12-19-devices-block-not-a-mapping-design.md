# A `devices:` block that is not a set of settings

Status: design, not built. Files it touches (`Models/FleetScope.swift`) are held by an open
round, so this waits for that merge.

## Problem

`devices:` carries one setting, `exclude_unmanaged`. A hand-edited file can hold `devices: false`,
`devices: []` or `devices: yes` instead of a mapping. Today the readers disagree about it:

| Reader | A scalar or list under `devices:` |
|---|---|
| Typed loader (`DevicesConfig.init(from:)` asks for a keyed container) | The whole config fails to decode, as it does for every other block. Config Doctor and the run say why. |
| `FleetScope(raw:)`, which every screen and the summary read | Reads `devices.exclude_unmanaged` as absent: the scope is whole and `unreadable` stays false. |
| Config screen (`ConfigService.load`) | The switch shows off. A save keeps the block as typed and says only the switch was not saved. |

So a run fails loudly while the screens count every device and say nothing. `FleetScope.load`
documents the rule this breaks: a scope that cannot be read is whole *with `unreadable` set*,
because "a silent off would count every device while the admin believes the switch is on". A
typed-but-wrong block is the same situation as an unreadable file: the admin wrote something about
the scope and the app did not honour it.

## Decision

1. **Typed loader: unchanged.** A block of the wrong shape fails the load like every other block;
   one rule is easier to teach than a list of blocks that forgive. (`exclude_unmanaged: "yes"`
   inside a mapping stays forgiven: it reads as off and Config Doctor names it. That is a value in
   the right place, not a block in the wrong shape.)
2. **`FleetScope(raw:)`:** when `devices` is present, is not null and is not a mapping, set
   `unreadable = true`. Screens then show the existing "scope unknown" note instead of a
   whole-fleet figure that looks complete. `devices:` with nothing under it (null) stays a
   mapping with no keys: not unreadable.
3. **Config screen:** no new control. The switch shows off (nothing is saved for it), and the
   save note already added for this case names the block. The unreadable note covers the figures.

## Cases and tests

- `devices:` as `false`, `true`, `"x"`, `[]`, `[exclude_unmanaged]`: `FleetScope(raw:)` is whole
  with `unreadable` set; the Overview and the report carry the unknown note and no left-out count.
- `devices:` null or empty: not unreadable, switch off.
- `devices:\n  exclude_unmanaged: true` and `: false`: unchanged.
- `devices: false` and a run: still fails with the decode error, and the same file's screens say
  the scope is unknown.
- A save over `devices: []` keeps the block and writes the note (already covered).

## Left alone

The other blocks keep failing the typed decode and keep whatever raw readers they have; this
spec is about the one block whose raw reader decides what a figure counts.
