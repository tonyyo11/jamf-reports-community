# The Devices list takes its left-out Macs from the summary's keys

Status: design, not built. The inventory merge (`DeviceInventoryService`) and `FleetScope` are
held by an open round, so this waits for that merge.

## Problem

The summary, the Fleet Drift tab, the change counts and the Protect inventory decide which Macs
`devices.exclude_unmanaged` leaves out with one rule: `UnmanagedKeys`, built from the `computers`
rows and the newest `device-compliance` rows. The Devices list does not use it. Each Mac record
carries a managed text that the inventory merge made (`DeviceRecordMerger`: the `computers` flag,
else the compliance one), and `FleetScope.keeps(managedText:)` reads that.

The two agree when the merge can place a compliance row. They differ when it cannot: two Macs on
one serial, neither with a flag of its own, and a compliance row that marks the serial unmanaged.
`UnmanagedKeys` gives the flag to both Macs (it looks the flag up by serial for each row without
one, and places the Macs by Jamf ID). The merge sees two candidate records, no name to choose
between them, and leaves the row out (`leaveOut`); both Macs keep a blank flag and stay in the
list.

Checked with a test over five never-inventoried Macs plus this pair (not committed, as it fails):
the summary's membership kept 2, the list's no-binary count kept 4.

## Decision

Build the scope's membership once per load in the store, from the same files the merge read,
with `scope.unmanagedKeys(computers:compliance:)`, and make the list's keep test and the two
no-binary counts ask `scope.keeps(jamfID:serial:keys:)` for each Mac record, as
`cachedComputerRecordsSplit` already does. The managed text stays what a row's own cell shows;
only the membership moves.

- One read: the inventory loader already reads both files, so it returns the rows' keys with the
  records instead of the store reading them again.
- A load that cannot read the compliance file keys the Macs by `computers` alone and says so
  (`UnmanagedKeys.unreadable`), as the drift does.

## Cases and tests

- A Mac whose flag only the compliance list carries: left out (passes today).
- Two Macs on one serial, each with its own flag: placed by Jamf ID (passes today).
- Two Macs on one serial, no flag of their own, compliance marks the serial unmanaged: both left
  out, as the summary does (fails today).
- The same pair with the switch off: both kept.
- A compliance file that cannot be read: the Macs are placed by `computers` alone and the list's
  scope note says the count is not complete.
- The list's count and the summary's kept total agree on the fleet-scope fixture and on each
  case above.
