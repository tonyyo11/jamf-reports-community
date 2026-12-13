# Per-Mac inventory sections

`computer-certificates-list.json` and `computer-local-accounts-list.json` are the outputs of
`jamf-cli pro computers list --section CERTIFICATES` and `--section LOCAL_USER_ACCOUNTS`
(`--output json`), captured on jamf-cli 1.38.0 against a Jamf Pro test server on 2026-12-13.
Keys and nesting are as captured; every value is synthetic. Values changed for coverage: the
computer IDs are 1 to 5 in all three files, so they join one test fleet; Mac 1 holds an expired
identity certificate and Mac 2 one expiring on 2027-01-20. Macs 1 and 5 have two admins, one of
them without FileVault access, as captured.

`computer-storage-list.json` is not captured: the test server returned
`{"bootDriveAvailableSpaceMegabytes": null, "disks": []}` for every Mac. Each row's other
sections are as captured; its `storage` object is built from the Jamf Pro API `ComputerStorage`,
`ComputerDisk` and `ComputerPartition` schemas, with a boot disk (a `BOOT` and a `RECOVERY`
partition) and an external disk per Mac. The boot volumes are 79, 80, 89 and 90 percent used;
Mac 5's `percentUsed` is null, so its 95 percent comes from the free space and the size. Disk
models, revisions, serial numbers and partition names are "synthetic-…" so a test can check none
reaches disk.
