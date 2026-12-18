# fleet-scope fixture

Agreement fixture for the unmanaged-device scope: 30 Macs and 10 mobile devices, copied from
the committed captures next to it (`computers-v4`, `device-compliance`, `security`, `ea-results`
and the mobile-devices-list section capture), with these edits:

- Macs 1-4 are unmanaged (managed false in `computers` and `device-compliance`); Mac 5 has no
  managed flag; Mac 6 has unparseable text ("pending"); the rest are managed.
- Macs 3 and 10 have never checked in: Mac 3 is unmanaged, Mac 10 is managed and was never
  inventoried, so exactly two Macs are Jamf binary missing.
- Macs 7 and 8 share a serial; the `security` row for Mac 9 has no serial.
- The unmanaged Macs run macOS 12.0.1, read FileVault, SIP and Gatekeeper off and the managed
  ones mostly on, so a share that ignores the scope prints a different number.
- Mobile devices 4 and 8 are unmanaged.
- Serials, IDs, names, dates and security values are synthetic (`FXTR02NNFS`, 201-230,
  `Fleet-Mac-NN`); the committed captures carry empty serials in `device-compliance` and
  `security`, so they cannot be joined. The `security` summary percentages are derived from the
  device rows.
- `ea-results` rows keep the committed shape (device name, EA name, value; no ID or serial).

`summary-default-off.golden.json` is the summary the engine wrote over this fleet with the
setting absent, recorded before the scope reached the engine (`FleetScopeDefaultOffTests`).
