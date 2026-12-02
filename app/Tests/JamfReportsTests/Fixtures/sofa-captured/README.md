# Captured SOFA v2 feeds

`tvos_data_feed.json` and `visionos_data_feed.json` are SOFA's public feeds, fetched once on
2026-12-02 with a plain GET from `https://sofafeed.macadmins.io/v2/<platform>_data_feed.json`.
They hold no tenant data.

They were reduced mechanically, values verbatim: the top-level `SchemaVersion`, `OSName`,
`Version`, `UpdateHash` and `LastCheck`, and for each `OSVersions` entry its `OSVersion` and the
`Latest` keys the app decodes (`ProductVersion`, `Build`, `ReleaseDate`, `SecurityInfo`,
`ActivelyExploitedCVEs`). `SecurityReleases`, `Devices`, `CVEDetails` and the other keys were
dropped. Both feeds name a major by its family ("tvOS 27", "visionOS 2") and date a release as a
full timestamp.

The hand-made `../sofa/` feeds stay as they are; other tests copy them by name.
