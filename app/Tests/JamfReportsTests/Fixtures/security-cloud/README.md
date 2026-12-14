# Security Cloud fixtures

`risk-list.json` follows the row shape of `jamf-cli security risk list --output json` in
jamf-cli 1.36.0 (a bare array). Every value is invented: the GUIDs, user, location, device name
and connector payload are fabricated (nested objects and nulls as jamf-cli prints them) so the allow-list test can see them dropped. It is not tenant data.

The `osType` spellings the Apple-share tests use are invented too, until a tenant capture
replaces them: `macOS`, `iOS`, `iPadOS`, `tvOS` and `visionOS` (the platforms counted), `MAC_OS`
(which reads as macOS), `ANDROID` (a platform that is not counted) and `ZEPHYR` (a value the app
has never seen, counted as another platform).
