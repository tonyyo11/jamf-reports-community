# Jamf Protect set lists

The keys and value types of `jamf-cli protect analytic-sets list`,
`removable-storage-control-sets list` and `prevent-list-sets list` (`--output json`), captured on
jamf-cli 1.38.0 (2026-12-06). Every value is invented. What the shapes show: `plans` joins the
names of the plans that use a set with commas, and is either left out or `""` for a set no plan
uses (both appear in the capture, within one list and across lists). Not tenant data.
