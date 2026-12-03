# upgrade-chain

Files that real older app versions left on disk, captured from a VM that was upgraded in
steps (2.4, 2.8, 2.9, 2.10.1, 2.12) and read by `UpgradeChainFixtureTests`. `home/` mirrors
a user's home folder after 2.12, before the 2.13 cleanup passes. All values are invented: the
workspace is `examplecorp` and the webhook is an `example.invalid` address.

- `Library/LaunchAgents`: the hand-built schedule plist 2.4 wrote. launchd still loads it on a
  real Mac; 2.8 imported the schedule into `schedules.json` and left the plist.
- `Jamf-Reports/_archived-launchagents`: the managed plists 2.8 archived there.
- `Library/Logs/JamfReports/<label>`: launchd output from 2.4.
- `Jamf-Reports/examplecorp/config.yaml.bak-*`: a 2.9 Config-save backup that still holds the
  webhook URL in clear. `config.yaml.fixture` is the live `config.yaml`, which keeps the URL
  on purpose; the repo ignores every `config.yaml`, so the test renames it when it copies the tree.

The plists write the home folder as `__HOME__`; the test swaps in its temp home when it copies
them. Git keeps no empty folder, so the test creates the three empty log folders the VM also
had (`multi.managed-backup`, `managed-reports`, `managed-scan`). The backup's file mode is not
kept by git; the test sets 0600 on its copy.

Do not regenerate or edit these files by hand. Capture a new chain on a VM instead.
