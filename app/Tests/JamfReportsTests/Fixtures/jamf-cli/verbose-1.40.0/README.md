# jamf-cli 1.40.0 `-v` stderr

`pro-computers-list-paged-retried.txt`: the same capture for `pro computers list --page 1 --page-size 5`, a paged read. The notice names the path without the query, so it cannot be matched on the page.

`pro-classic-list-retried.txt`: `jamf-cli -v --timeout 10s pro classic-restricted-software list`,
captured 2026-12-22 against a local test server that held the first request and answered the
second. The host is rewritten to `jss.example.test`; times and sizes are as measured. `-->` is
printed once and the notice follows the first attempt's silence. `<--` is the last attempt's
alone (20 ms), so a reader that takes its time from the response line sees a fast call. Test
input for `SourceTimingParser`.
