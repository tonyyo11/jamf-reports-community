# account-names

Inputs for the account-name pass's reducer table (`AccountNameReducerTableTests`). Each
`*.input.json` uses the key layouts the reducers already read from captured jamf-cli rows
(`computers`, `mobile-devices-list`, `device-enrollment-instances`, the Device Lookup cache);
the `device_failures`/`device_pending` username rows follow the reducer's own table, since no
captured row carries one. Values are placeholders.

Each `*.reduced.json` is the reducer's sorted output for its input, written once by the code.
A test compares a fresh run with it byte for byte, so a change in how the bytes are written
shows here. Regenerate only on purpose.
