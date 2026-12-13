# Jamf Protect settings

`protect-data-forwarding-get.json`, `protect-data-retention-get.json` and
`protect-config-freeze-get.json` are the outputs of `jamf-cli protect data-forwarding get`,
`data-retention get` and `config-freeze get` (`--output json`), captured on jamf-cli 1.38.0
against a Jamf Protect test server on 2026-12-13. Keys and nesting are as captured; every value
is synthetic. The forwarding file carries non-empty values for the S3 bucket and role, the
Sentinel shared key and the Azure IDs, and the S3 destination is on, so a test can check none
reaches disk. The retention file's `updated` was empty on the test server; here it holds a date.
