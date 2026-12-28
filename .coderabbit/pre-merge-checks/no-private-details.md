---
id: no-private-details
name: No private details
mode: warning
---
This repository is public, and the app is for any organization. Read the lines this pull request
adds, in every file, and its title and description.

Fail if any of them holds a detail that looks real rather than made up:

- the name of an organization that uses the app, or the name of its server, tenant, workspace or
  jamf-cli profile;
- a person's name, email address or username, or a device name or serial number;
- a path in someone's home folder, or the name of an external drive or virtual machine;
- a password, token, client secret, private key or webhook address.

Pass these:

- obvious placeholders and test data: `example`, `acme`, `dummy`, `jdoe`, `/Users/x`,
  `/Volumes/TeamShare`, the app's demo data and the test fixtures' invented values;
- `/Users/Shared`, `~/Jamf-Reports` and other paths every Mac or every install has;
- vendor and product names, and vendor addresses such as `us.api.jamfcloud.com`;
- this project's own GitHub owner, repository name, bundle identifiers and public links.

When it fails, give the file, the line and the kind of detail. Never repeat the value itself. If
you cannot tell whether a value is real, pass and say which file and line to look at.
