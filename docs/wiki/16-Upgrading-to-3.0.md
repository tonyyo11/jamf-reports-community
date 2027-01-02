# Upgrading to 3.0

For anyone who runs 2.12 today. It says what changed, what to do and what to expect. The
other wiki pages have the full detail.

The command is `junco` from 3.0; `jamf-reports`, its name before, keeps working until 4.0.
If `junco` is not found, use **Settings → Command-line tool → Install command-line tool**. Until
you have, a `jamf-reports` you already had runs 3.0 where the package pointed it at `Junco.app`
and could not add `junco`. After a drag install, or where the package left the old app in place,
it can still start the 2.12 copy, or nothing once that copy is gone.

The requirements did not change: macOS 15 or later on Apple silicon, and jamf-cli 1.29.0 or
later. Some new features need a newer jamf-cli; action logs need 1.40.0.

## Before you upgrade

- **Copy your workspaces folder** (`Jamf-Reports` in your home folder, unless you chose
  another). The first collects change files in it. Some of those changes cannot be undone: the app
  removes the old names, Lost Mode text and old secrets it recognizes.
- **Decide about names in old snapshots.** 3.0 removes account names, real names, phone
  numbers, rooms and purchasing details (the PO date stays) from snapshots saved before 2.12,
  on folders that are on the Mac's own disk. To keep them, set
  `jamf_cli.keep_account_names: true` in `config.yaml` before the first 3.0 collect. Folders that
  a workspace merge left in `_merged` are included, and each follows the `config.yaml` inside it
  (`_merged/<name>-<date>/workspace/config.yaml`). To keep the names there, set it in that file
  too, before the first 3.0 collect of any workspace.
- **Check your policies and scripts.** See [What can break automation](#what-can-break-automation).
- **Expect a new file name.** The app is now `/Applications/Junco.app`. The package renames
  `/Applications/JamfReports.app`, so one app remains. Where `Junco.app` is already installed,
  the package removes the old copy instead and leaves a link at the old name, so scheduled runs
  go on. It leaves the old copy when that copy or `Junco.app` fails the signature check, as a
  damaged copy or one you built yourself does, or when the old app may be running: quit it, let
  any run finish, and install the package again. When it cannot leave the link, it does not
  delete the old app either: the app goes back to its name unless something else has taken it, so
  its scheduled runs go on beside Junco. The installer log says why, on a line beginning
  `junco-rename:`. If a restart interrupts the install, install the package again; that finishes
  the rename.
  If the installer log says `junco-rename: no link left` and the old app is not back at its name,
  the move back failed too. Move away anything at the old name that is not a link to `Junco.app`,
  install the package again before you restart the Mac, then check that
  `/Applications/JamfReports.app` is a link that leads to `Junco.app`; the install can succeed
  without making it. If it is not there, or the Mac has already been restarted, open Junco and
  then restart the Mac. Opening Junco alone is not always enough. A normal upgrade leaves the link.
- **Open Junco once after installing.** After a package install, scheduled runs go on through
  the link at the old name, across a restart too, while that link is in place. Opening Junco
  finishes the move, and so does any `junco` or `jamf-reports` command other than `verify`, help and
  `--version`, run from the new path. If you
  dragged Junco in from the disk image and removed the old app, open Junco before you restart the
  Mac: a restart first can leave scheduled runs stopped. Leave
  `/Applications/JamfReports.app` where it is until Junco has been opened once in each account
  with scheduled runs; Junco removes it when it can. If it is removed first, those runs stop and
  nothing says so until Junco is opened; open it, then restart the Mac.
  Junco does not see an account that keeps its workspaces in a folder of its own ([What changes
  on first launch](#what-changes-on-first-launch)), so the link can go when an administrator
  opens Junco or runs a command in another account before that account has opened it. Open
  Junco in that account first and check that its background item has moved
  ([Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro)
  shows how).
  After installing by dragging from the disk image, the old copy stays, until a
  3.0 package is installed. Until it is removed, either copy can start the scheduled runs, and both
  can, so one workspace can get two runs. The
  **Automation** screen names it and says so, with **Manage automation** on or off.
  It names only a copy that passes the signature check and is signed as the new app is: a damaged
  copy or one you built yourself is never offered, so remove that one yourself. The health strip
  names another copy too when it has nothing else to show, and says whether that copy can still
  start the runs.
  **Move to Trash** there removes a copy you dragged in and can then make the background item
  again from the new app, though not while the item is switched off in Login Items. The app cannot move a copy that a package installed, such as 2.12.0's (refused in
  a test run on macOS 26, for an administrator account too): an administrator removes
  `/Applications/JamfReports.app`, for example with the management tool that installed it, or with
  the script in
  [Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro),
  which leaves a link at the old name. Where the old copy goes and no link is left there, open
  `Junco.app` after the removal, then restart the Mac: scheduled runs can stay stopped until both
  are done (seen on macOS 26). If you use `jamf-reports` in Terminal, install the command-line tool
  again in **Settings** after the old copy is gone; that also makes `junco`. It handles each
  name on its own, so check both with `ls -l /usr/local/bin/junco /usr/local/bin/jamf-reports`:
  each should point into `Junco.app`.
- **Remove an older copy soon.** Runs from a 2.12 copy use the same workspace and can change
  what 3.0 shows. 2.12 does not know the settings 3.0 added, so its figures can include
  unmanaged Macs that you leave out. The daily summaries it writes lack what 3.0 added, and it
  can drop what 3.0 recorded about a split device scan or a backup's second try.
- **What was tested.** The package upgrade from 2.12.0 was run on macOS 26 and 15 with a debug
  build of the 3.0 package, not the signed release. The new app was complete and passed the
  signature check, the package receipt listed only it, the old name was a link to it and the
  Terminal command pointed at it.
- **Stop installing 2.12.0.** Installing the 2.12.0 package on a Mac that has 3.0 is not
  refused. It brings the old app back beside `Junco.app`, and the package receipt then says
  2.12.0. Installing a 3.0 package again removes the old app, unless the old app may be running,
  either copy fails the signature check or no link can be left; a copy you put back on purpose
  goes too. Before or with the 3.0 deployment,
  retire or re-scope whatever still installs 2.12.0, such as a Jamf Pro policy or patch title.
- **Check that `config.yaml` is a real file.** A `config.yaml` that is a symbolic link, or a
  file with a second hard link, is no longer read. Replace the link with a copy of the file.
- **Check that `config.yaml` loads.** A file that cannot be read now stops the run with the
  error. 2.12 could carry on with default settings. `jamf-reports check --profile <name>` says
  what to fix.
- **Check your dates.** A date with a two-digit year, such as `13/01/26` or `13-Jan-26`, is no
  longer read, and no century is guessed. Look at custom date fields and at imported CSV files,
  where a spreadsheet can shorten years when it saves. Write an exception's `expires_date` as
  `yyyy-MM-dd`.

## What changes on first launch

- **A warning when scheduled runs are not starting.** When the background item is off, not set up,
  or has not woken for more than ten minutes, the app's health strip and Automation screen say so,
  Config Doctor lists it, and `junco schedules list` prints a
  `[warn] ticker:` line. The app says at once that an item is off or not registered in Login
  Items; for one that is on but not waking it first watches for ten minutes, which
  `schedules list` and `check` do not. The advice is to restart the Mac and then open Junco, to turn Junco on
  under Login Items, or to open Junco, depending on which it is. `junco check` reports it as a warning with the finding id
  `automation.background_item`; its exit status does not change. A line without `[warn]` does not show that runs work: for ten minutes after
  the item is first set up, a stuck one reads the same as a working one. With nobody
  opening the app or running a command, nothing can report a stuck item except a receiver that
  alerts when the daily heartbeat is missing (`notify.heartbeat`, off by default).
- **The old name.** After the package upgrade, `/Applications/JamfReports.app` is a link to
  the new file, so scheduled runs can go on with nobody
  at the Mac. The first time an administrator
  who has had scheduled runs set up opens the app, or runs a `junco` or `jamf-reports` command other than
  `verify`, help and `--version` from the new path,
  the app can register the background item again and then removes the link, unless it sees
  that another account on the Mac has used the app, or your `~/Library/LaunchAgents` or the
  `jamf-reports` command still uses the old name.
  This waits for a later launch while a run is under way, while the background item is switched
  off in Login Items, or when the registration fails. On a Mac with several accounts,
  open the app once in each account after the upgrade. Before an administrator removes the link,
  check that each account's background item has moved and that nothing else names the old path
  ([Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro) shows how).
  An account with a workspace folder of its own, or a home outside `/Users`, is not seen, and its
  scheduled runs stop when the link goes: open Junco in that account, then restart the Mac.
- **Permissions.** Workspace folders become readable only by you. So does the default
  `Jamf-Reports` folder. A folder you chose yourself keeps its permissions. A workspace that
  links into shared storage is left alone. Another account, or a job that reads a workspace
  through group permissions, loses access.
- **Old names.** After each collect that finishes, the app removes the details listed above from
  older snapshots, newest first, until all are done. No copy is kept. It does not reach Time
  Machine, a sync provider's version history or other backups, or files that sit directly in the
  data folder ([Account names in older loose files](#account-names-in-older-loose-files)). It never
  runs by itself on a shared workspace. It also removes nothing while another workspace that keeps
  or archives snapshots in the same folders has `jamf_cli.keep_account_names: true` in its
  `config.yaml`. No log line says so. Config Doctor shows **Earlier snapshots may still hold
  account names**. [What saved snapshots hold](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#what-saved-snapshots-hold)
  lists what else holds the removal back and what it does not reach.
- **Old Lost Mode text.** After each collect that finishes, the app also removes the Lost Mode
  phone number, location, message and footnote from older mobile device snapshots, on a shared
  workspace too and whatever `jamf_cli.keep_account_names` says. It stops at a time limit, and the
  next collect goes on from there. Config Doctor shows **Mobile device snapshots not yet checked
  for Lost Mode text** while some that a check has listed are left. Files that no check has listed
  are not counted. When the check could not list a folder, a `[warn] lost-mode check:` line in the
  run log says so.
- **Old secrets.** The first collect that finishes also removes the secrets it recognizes from old
  run logs and old `config.yaml` backup copies, which releases before 2.10 could leave there. A
  `[warn]` line in the run log counts files it could not check. The `config.yaml` of a workspace in
  use is not changed; the one in a folder that a workspace merge left is cleaned too. If other
  people could read those files, change the secrets they held.
- **Old schedule files.** Archived schedule files left by earlier releases move out of the
  workspaces folder, unless that folder is on shared storage. After the background item
  has run a schedule from before 2.8 to the end, it removes the old file, so that the schedule
  does not run twice. A file that runs at other times than the app's schedule is kept, as are a
  few others; Config Doctor names each and says why. Junco keeps the link at the old name
  while such a file in your account names the old app, so that file can still run, even for a
  schedule the app says it will not run. Its times may differ from the app's: before you delete
  it, add the runs you still want to the app's schedules, or decide to drop them. Then delete
  the file and open Junco to let the link go.
  A schedule file the app wrote for managed automation before 2.8 is removed whatever its
  times.
- **Stale device history.** Upgrading does not move the stale counts of past days. After the
  first collect, the app writes the stale rule into older daily summaries, so a later change
  of the rule can recount them. See [What to expect](#what-to-expect).
- **The sidebar.** Computers, Device Lookup, Mobile Devices and Jamf School Devices are now one
  **Devices** screen. Security, Compliance, Patch & OS Updates and Report History are each one
  row with a switcher. Fleet Overview is now **Fleet**. A managed or saved setting that hid
  Mobile Devices or Device Lookup no longer has an effect, because Devices cannot be hidden.

- **A workspace nothing runs for.** **Needs attention** may say "Nothing runs for ..." about a
  workspace that a schedule on this Mac covers. The `profiles` block in its `config.yaml` names no
  login, another workspace's login, or both a Jamf Pro and a Jamf School one. In 2.12,
  disconnecting or reconnecting a Protect only workspace could leave such a block. Open Config
  Doctor from the banner; it says what to change. For a Protect only workspace, connect Protect
  again in Data Sources under the workspace's own name, which the form fills in.

### Going back to 2.12.0

What 2.12.0 does with workspace data that 3.0 wrote was not measured.

Installing 2.12.0 over 3.0 is not enough. The background item can still start `Junco.app`, even
if nobody opened 3.0, since a restart alone can move it there. Scheduled runs then stay on 3.0,
and once `Junco.app` is removed none starts, also after another restart. Do all of these steps:

1. Stop or re-scope whatever still deploys 3.0 to these Macs, and the old-copy removal policy from
   [Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro),
   and keep them off these Macs afterwards. A 3.0 package removes or replaces the 2.12.0 app, and
   the removal policy deletes it while `Junco.app` is there. The `old copy` extension attribute
   reports these Macs again once 2.12.0 is on them, so a smart group on it would take them back in.
2. In each account that had scheduled runs, write down your own schedules: step 6 removes them.
3. Install the 2.12.0 package.
4. Change what you set up for 3.0:
   - Every script, policy, extension attribute, launchd job or link of your own that names
     `Junco.app` or a path inside it, those written from item 6 or the two examples under
     [What can break automation](#what-can-break-automation) included. A program path becomes
     `/Applications/JamfReports.app/Contents/MacOS/JamfReports`, in full: 2.12.0
     has no `Junco`, so changing only the app's name is not enough. Any other path takes
     `JamfReports.app` in place of `Junco.app`. `grep -rl 'Junco\.app' ~/Library/LaunchAgents`
     finds an account's own jobs; a changed job takes effect at the restart in step 7. The
     `jamf-reports` command has its own check below.
   - Every rule that finds the program by name (item 8), back to `JamfReports`.
   - Every rule or filter you changed for the new name (items 9 and 10): 2.12.0 writes and sends
     the old text. While other Macs stay on 3.0, match both.
   - Every extension attribute that runs `--version`: 2.12.0 has no such flag and exits 64. Read
     `CFBundleShortVersionString` from the `Info.plist` of whichever app is there instead; both
     versions have it.

   Where a policy also runs on Macs that stay on 3.0, make the change in a copy scoped to the Macs
   you take back. An extension attribute runs on every Mac, so write it to work with both versions.
   Then check on a Mac that has done step 3. This prints `ok`; if it prints nothing, stop here:

   ```zsh
   app=/Applications/JamfReports.app
   [[ -d $app && ! -L $app && -x $app/Contents/MacOS/JamfReports ]] && echo ok
   ```

5. Remove `/Applications/Junco.app`. Until it is gone, a `junco` or `jamf-reports` command moves scheduled
   runs to 3.0 again. `verify`, `help` or `--version` as the first word, a mistyped word and a run
   as root do not.
6. In each of those accounts, open the app, turn off **Manage automation** and remove your own
   schedules. Quit the app and open it again.
7. Set the schedules up again in each account, then restart the Mac. Runs do not start before
   the restart.
8. In each account, check what the background item starts. The line must name
   `Contents/MacOS/JamfReports`, not `Contents/MacOS/Junco`. It shows the registered path, not
   which app starts, so it is a check only once `Junco.app` is removed:

   ```zsh
   launchctl print gui/$(id -u)/com.github.tonyyo11.jamf-reports-community.tick \
     | grep 'program identifier'
   ```

A `jamf-reports` command that points into `Junco.app` fails once that is removed. Look at yours
before you change it:

```zsh
ls -l /usr/local/bin/jamf-reports
```

Go on only if the line ends `-> /Applications/Junco.app/Contents/MacOS/JamfReports` (set by the
package) or `-> /Applications/Junco.app/Contents/MacOS/Junco` (set from **Settings**). If it ends
`-> /Applications/JamfReports.app/Contents/MacOS/JamfReports`
it is already right, and if nothing is there you have no command: change nothing in either case.
For anything else, a file or a link to another place, stop and leave it. To point the link at the app again:

```zsh
sudo ln -sfn /Applications/JamfReports.app/Contents/MacOS/JamfReports /usr/local/bin/jamf-reports
```

2.12.0 has no `junco` command, so `/usr/local/bin/junco`, where you have it, leads nowhere once
`Junco.app` is gone. Look with `ls -l /usr/local/bin/junco`; if it ends in a path inside
`Junco.app`, remove it with `sudo rm /usr/local/bin/junco`.

### Script text in older saved files

From 3.0, the saved lists of scripts and computer extension attributes no longer include script
text. Files saved by earlier versions are not changed. To remove them:

1. Update every Mac that collects in the workspace to 3.0.
2. Run a collect, and check that both folders below have a file dated after the update. If a source
   is turned off in Data Sources, delete all its `.json` files in step 3.
3. In `scripts` and `computer-extension-attributes`, delete the older `.json` files and keep the
   new one and `manifest.json`. Do this in the data folder (`jamf-cli-data`, or your
   `jamf_cli.data_dir`). If `.json` files whose names start with `scripts_` or
   `computer-extension-attributes_` sit directly in the data folder, delete those too.
4. Delete the same two folders under `jamf-cli-data` in the snapshot archive (`_archive`, or your
   `retention.archive_dir`).

Copies in a sync provider's version history, Time Machine or another backup are not reached. If a
script held a password or token and other people could read the folder, change that password or
token. Jamf Pro backups still include scripts.

### Account names in older loose files

Some older snapshot files sit directly in the data folder (`jamf-cli-data`, or your
`jamf_cli.data_dir`) and not in a folder of their own. They can hold account names and, for mobile
devices, Lost Mode text. The app does not change or delete them. If your `jamf_cli.data_dir` names
another folder, look in `jamf-cli-data` too. To remove them:

1. Update every Mac that collects in the workspace to 3.0.
2. Run a collect, and check that `computers`, `mobile-devices-list`, `app-status`,
   `profile-status` and `device-enrollment-instances` in the data folder have a file dated after the
   update. Where one has none, its source is turned off or has nothing to save, and the app may
   still read the loose file: delete it only if you can do without it.
3. Directly in the data folder, delete the `.json` files whose names start with one of these:
   - `computers_` or `computers-list_`
   - `mobile-devices-list_` or `mobile_devices_list_`
   - `mobile-device-inventory-details_` or `mobile_device_inventory_details_`
   - `app-status_` or `app_status_`
   - `profile-status_` or `profile_status_`
   - `device-enrollment-instances_`, `classic-device-enrollments_` or `device-enrollments_`
   - `computers.json` or `computers-list.json` (the whole name)
4. Do step 3 in each folder that a workspace merge left, too: in
   `_merged/<name>-<date>/workspace/jamf-cli-data`, and in the data folder its own `config.yaml`
   names when that folder is inside `_merged/<name>-<date>/workspace`. If that `config.yaml` gives a
   full path that starts with `<workspaces folder>/<name>/`, the folder is the one at the rest of the
   path inside `_merged/<name>-<date>/workspace`: for `<workspaces folder>/<name>/raw`, it is
   `_merged/<name>-<date>/workspace/raw`. Do not use the path as written. Leave a link, and any other
   data folder outside the merged folder, alone: another workspace may use it. If a workspace still
   uses the merged folder, do step 2 in that workspace first.

This cannot be undone. The `computers_` and `computers-list_` files are also history: once they are
gone, the device Timeline and the Devices Changed menu lose the days before the oldest computer
snapshot that is left, and Trends may not be able to count an earlier day's stale Macs again. Leave
the folders beside those files alone: they hold the snapshots the app uses, and its own removal
covers the older ones of these kinds unless something holds it back. [What saved snapshots
hold](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#what-saved-snapshots-hold)
lists the other places it does not reach.

## What can break automation

**Do this before you upgrade a fleet:**

1. A job that runs `jamf-reports` as root now fails (exit 1). Run it as the logged-in user.
2. A run where something did not arrive now exits **7**. Handle 7.
3. A `collect` where nothing arrived exits **1**, now also in the few cases where 2.12 exited 0.
4. `generate` on a workspace where nothing has been collected now exits **1** and saves no file.
   With the default template, among others, and for Jamf School, 2.12 saved an empty report
   and exited 0.
5. A webhook card for a run that ends Partial now says **Status: Partial**. 2.12 said Success
   unless tabs had failed. Change a rule that matches on Success. (A run that stood down for
   another Mac reads Partial in Run History, and its card can still say Success.)
6. In a script or policy that names `/Applications/JamfReports.app`, change `JamfReports.app` to
   `Junco.app`, keep the rest of the path, and check that the new path is there. The
   link at the old name does not last: it goes when an administrator who has had scheduled runs
   set up opens Junco, or runs a `junco` or `jamf-reports` command other than `verify`, help and
   `--version` from the new path. From then on a call to the old path fails. It stays on a Mac
   where the app
   sees that another account has used it, cannot look into a home folder, or finds a second account
   where a configuration profile sets the workspace folder. There it stays until an administrator
   removes it, which is safe once the background item of every account that had scheduled runs has
   moved ([how to check](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro)).
   It also stays while the account that opens Junco still uses the old name: the `jamf-reports`
   command link points into `JamfReports.app`, or a file in its `~/Library/LaunchAgents` names it
   or cannot be read. Once none of those is left, opening Junco, or such a command, removes the
   link.
7. A folder line in `config.yaml` that is typed and not read as typed is now refused. 2.12 did not
   refuse it. For most of these it counted the line as not set and used the default folder. With
   quotes that do not match, or a number in `retention.archive_dir`, it used a folder named after
   what it read. Examples of what is refused are a tab or a wrong indentation, a missing colon,
   quotes that do not match, a number without quotes, the folder on the line below its key, and a
   second block of the same name further down. A line that is empty or only repeats the default
   changes nothing. What happens until you correct it depends on the key:
   - `jamf_cli.data_dir`: nothing is collected, and no workbook, HTML report or inventory CSV is
     made, so scheduled collects and reports fail. No old snapshots are cleaned up. Account names
     are not removed from saved snapshots in your other workspaces either.
   - `output.output_dir`: reports go to `Generated Reports` in the workspace.
   - `output.archive_dir`: older reports are not moved to an archive. They stay in the reports
     folder.
   - `retention.archive_dir`: with `retention.mode: archive`, or a `delete` this Mac has not
     confirmed, no old snapshots are cleaned up. The removal of Lost Mode text and account names from
     saved files does not count as finished.
   - `charts.historical_csv_dir`: the daily summaries are written to and read from
     `snapshots/summaries` in the workspace, and none of them are cleaned up. Days written there do
     not move when you correct the line. The app lists no saved CSV snapshots meanwhile.

   The run log says which line it is, in a `[warn]` or an `[error]`. Correct that line in
   `config.yaml` before you save anything on the Config screen. A save there can remove the line, or
   keep a stray quote as part of the folder name, and the app then no longer reports it.

8. The program inside the app is now `Junco`, so that is the name it runs under. Change a rule
   that finds it by name: `pgrep`, `pkill`, a log filter, or an allow-list keyed on the file name
   or path. The old path, `Contents/MacOS/JamfReports`, is a link to the program and keeps working,
   and the signing identity is unchanged.

9. The app is now called Junco, on screen and in what it writes. Change a rule or filter that
   matches the old text:
   - the title cell of the workbook's **Cover** sheet (`Jamf Reports · Fleet Posture Report`) and
     the workbook's application property (`JamfReports`);
   - the HTML report's footer, and its title where no organization name is set (`Jamf Reports`). The
     footer also showed `tonyyo11/jamf-reports-community` as text; now the name is the link and the
     address is not written out, so a printed copy or a PDF shows only the name;
   - `generator` in a run manifest and the `generator:` line of a `.manifest.txt`
     (`JamfReports <version>`);
   - webhook cards: the name above the title (`JAMF REPORTS` in Teams, `Jamf Reports` in Slack) and
     the footer (`Jamf Reports application notification`);
   - the **Automation** fact of the "Automation is off" card at full detail:
     in 2.12.0 it began `JamfReports is not allowed to run in the background`; it now begins with
     the new name and ends by saying what Login Items may list;
   - lines of the run log that name the app, and the first line of a crash log
     (`Jamf Reports — Uncaught Exception`).

   While Macs on 2.12 and 3.0 report to the same place, match both. Identifiers, folders and
   `jamf_report_` file names are as they were, and the `jamf-reports` command keeps working
   until 4.0, with `junco` new beside it. On a Mac that ran 2.12,
   Login Items may still list the background item as `JamfReports`.

   The example settings profile and the debug logging profile have new display names:
   `Jamf Reports settings` is now `Junco settings`, and `JamfReports — Debug Logging` is now
   `Junco — Debug Logging`. Their identifiers are the same. If you deploy the new file, a group or
   search keyed on the old profile name can miss it.

10. The app's own requests now send `Junco` as their `User-Agent` and `*` as `Accept-Language`.
    Change a proxy or gateway rule keyed on the old text, and allow both while Macs on 2.12
    remain. In 2.12 the update check, the jamf-cli release check and download and the timestamp
    request sent `JamfReports`. Webhook and heartbeat posts and the SOFA feed set no `User-Agent`
    of their own, so they carried the system's default. The timestamp request already sent `*` as
    `Accept-Language`; the others left that header to the system, which names the Mac's languages.
    None does now. What jamf-cli sends is not part of this.

### The app no longer runs as root

The app and the command line refuse to run as root and exit 1. Jamf policies run as root, so
change the command:

```bash
user=$(stat -f %Su /dev/console)
[ "$user" != root ] || { echo "No one is logged in."; exit 1; }
launchctl asuser "$(id -u "$user")" sudo -H -u "$user" \
  /Applications/Junco.app/Contents/MacOS/Junco collect --profile <profile>
```

A Mac has `/usr/local/bin/jamf-reports` only where someone installed the command-line tool in
**Settings** or made the link by hand; the package does not create it. A package that updates such a
link also tries to add `/usr/local/bin/junco`. It does so only where nothing has that name
and `/usr/local` and `/usr/local/bin` are owned by root, with no write permission for group or
others. Where
`jamf-reports` is there, these two examples can call it by that full path in place of the path inside the app. Such a script stays as
it is on a way back to 2.12.0, once the link is pointed at the app again
([Going back to 2.12.0](#going-back-to-2120)).

The installer log (`/var/log/install.log`) says what the package did, on lines that begin
`junco-rename:`. Where `junco` is missing after an install, choose **Settings → Command-line
tool → Install command-line tool**.

`junco help`, `--help`, `-h` and `--version` work as root. `--version` is new in 3.0 (it
exited 64 before), so a version extension attribute can use it once every Mac is on 3.0. Until then,
read `CFBundleShortVersionString` from the `Info.plist` of whichever app is there. `sudo
junco schedules --help` is refused.

### Exit codes

| What happened | 2.12 | 3.0 |
|---|---|---|
| `collect`: some sources did not arrive | 0 | 7 |
| `collect`: nothing arrived | 1, or 0 in a few cases | 1 |
| `generate`: some tabs failed | 1 | 7 |
| `generate`: nothing has been collected yet | 0 | 1 |
| `generate` with `html.with_workbook`: the HTML beside the workbook left out a source that counts (see **"Could not be read"**) | 0 | 7 |
| `generate --csv-folder`: the CSV folder could not be written (the workbook is there) | 0 | 7 |
| `backup`: the Jamf Protect part fell short, or Jamf Pro was held back with no choice made | 0 | 7 |
| `backup`: jamf-cli reports success but lists what it could not export | 0 | 7 |
| A scheduled run stopped with sources left and nothing will continue it | 0 | 7 |
| Unknown `--tiers` word | ignored | 64 |
| A mistyped `--` option first, or `--scheduled-run` without `--profile` | opened the app window | 64 |
| `--version` | 64 | 0 |

75 (another run is busy) is unchanged.

**What `generate` leaves behind.** Exit 0 and 7 mean this run wrote a workbook. With 7 it is
short of something. Check the exit code before a script picks up the newest file. One collected
source, an empty list included, is enough to generate. `junco html` differs: with nothing
collected it still writes its page, which says so, and exits 0. A scheduled run's code covers its
collect too, so read its record in Run History to see whether it wrote a file.

Some new sources may need a permission that your login does not have:

- App Installers deployments (*Read Mac Applications*) and patch policies (*Read Patch
  Policies*), collected with jamf-cli 1.35.0 or later.
- The Protect signature versions (the *Threat definition versions* read permission on the Protect
  API client's role).
- The Jamf School user groups (allow the method on the School API key).

A source that your API role cannot read counts as not arrived, so a limited role can exit 7 on
every run that tries it. The server health sources are the exception until they have been read
once. You can turn most sources off in Data Sources, or with
`jamf_cli.collect_skip`.

**Backups on shared or synced storage.** `backup` also exits 7 when the workspace is on storage
other Macs can reach and Jamf Pro is held back because nobody has chosen whether to back it up
there. 2.12 exited 0. Choose before you upgrade a Mac that backs up on a schedule:

| `backup.pro_on_synced_storage` | Jamf Pro | Exit code |
|---|---|---|
| `false` | Not backed up there | 0 |
| `true`, confirmed on that Mac | Backed up there | 0 when the backup works |
| `true`, not confirmed | Not backed up | 7 |
| Not set; a backup schedule that covers that workspace has succeeded on that Mac, and `backups/` still holds a scheduled or command-line backup it made, Jamf Pro part included | Backed up for three runs in all, then not | 0, then 7 |
| Not set, any other Mac | Not backed up | 7 |

Each workspace has three such runs on each Mac. A run uses one when jamf-cli wrote a file to that
storage, whether the backup was kept, failed or was stopped. A run that does not start for lack of
room, or fails without writing a file there, uses none. Such a run still
uses one of the three if another backup was counted meanwhile or the count cannot be read or saved
(the run log says so), or if the app cannot list the run's folder in full. A run stopped hard after it was counted
keeps its count. The log and **Needs attention** say how
many are left. 2.12 already counted them, so a workspace that used them on a Mac has none left
there. They count scheduled backups and `junco backup`, not **New Backup**. The switch on
the Backups screen writes the choice and confirms it on that Mac. A `true` that you type into
`config.yaml` waits for that Confirm, and the command line cannot give it.

A script that runs `collect` and then `generate` should let 7 through, and still report it. From
a Jamf policy, run both as the logged-in user:

```bash
user=$(stat -f %Su /dev/console)
[ "$user" != root ] || { echo "No one is logged in."; exit 1; }
jr() {
  launchctl asuser "$(id -u "$user")" sudo -H -u "$user" \
    /Applications/Junco.app/Contents/MacOS/Junco "$@"
}
jr collect --profile my-tenant
rc=$?
[ "$rc" -eq 0 ] || [ "$rc" -eq 7 ] || exit "$rc"
jr generate --profile my-tenant || exit $?
exit "$rc"
```

In a Jamf policy, a 7 from `collect` or `generate` shows as a failed policy with a `[partial]`
line in its log. To count partial as success for those two, turn 7 into 0 in your script. Do not
do that for `backup`: its 7 can be jamf-cli's partial export, which the app records as Failed.

A wrapper that runs `--scheduled-run` or `junco schedules run` and treats any exit but 0 as a
failure now reports one when the run stops with sources left, for instance when a large fleet's
collect does not fit in `jamf_cli.run_budget_minutes` (45 by default). Let 7 through and still
report it. The next run collects what is still due.

## What changed in reports and workbooks

If a script or dashboard reads tabs or columns by position, check it against this table.

| Where | What changed |
|---|---|
| New tabs | Patch Version History, Protect Settings, Server and Admin Health, Deployment Health, Management Settings and Action Logs, where their data has been collected. Action Logs is off until you turn it on. Tabs that come after a new one, the custom attribute and Charts tabs included, sit further right. |
| Check-in Health | **Checked In** now counts only the Macs in contact within the overdue days. A new "Not counted" row follows "Overdue" when there is one. |
| Sheet subtitles | **Check-in Health**, **Mobile Inventory**, **Mobile Fleet Summary**, **Management Health** and the Jamf School **Stale Devices** tab name the day their ages are counted to, as `Ages counted to <day>` when the collect date is known; the two mobile sheets print the mobile data's day. When `thresholds.stale_basis` counts inventory or contact, **Active Devices**, **Compliance Posture**, **Patch Summary Dashboard**, **Executive Summary** and **Device Compliance** do too; on the default basis (check-in alone) those five name no day. They also name none when there is no `computers` data to read, since their counts then use check-in alone. **Mobile Fleet Summary** names none when it lists profiles and the data holds no mobile device, and **Management Health** none when it holds only the enrollment safety net. When the collect date is unknown, the subtitle includes `Ages: collect date unknown, counted to the report's date`; the HTML report says "Collect date unknown, ages counted to the report's date." No row or column moved. |
| Devices CSV export | Replaces the Computers export. It writes every column that applies to your devices, not only those the table has room for. It has no Email column and ends lines with CRLF. |
| Jamf School workbook | A new **User Groups** tab after Users. Later tabs move one place right. |
| Jamf School **Device Health** tab | Also written when a per-device scan is all there is to show. 2.12 reported nothing cached. |
| A tab that cannot be built | It is left out, and one new row below the Cover's list of tabs names it: "Not in this workbook: ...". The Jamf School workbook has the row below the School Overview table. No other row moves. If your sheet settings leave the Cover or School Overview out, only the exit code and the run log say so. It also names a failed tab that has no tab of its own to say so, such as one whose saved data holds only `null`. Read this row first when a tab you expect is missing. |
| Every tab fails | No workbook, companion HTML or Latest copy is written. The run names the tabs and exits 1. The Cover counts as a tab: a workbook that still has its Cover is saved, and the run is Partial. |
| Hardware Models | **Count** holds a dash, which is text, where a model's count could not be read. It held 0 or a sum that was too small. A computer model with a dash stands first in its list, which still holds 20 models. |
| HTML report, **Mac count history** | A run that could not read a macOS version count adds no point, and a saved point with such a count is left out. The date is missing from the chart only when no other point for that day can be read. The run log says which day, or how many saved points are left out. |
| HTML report, **Protect alerts** | An alert's date is the day on the Mac that makes the report. It was the UTC day. |
| Jamf Protect only workspace | The workbook is now the Cover and Protect tabs. With the Custom template it holds the Protect tabs you tick; when none of them has anything to list, no workbook is written and the run says so. With no Protect data collected yet, the run asks you to collect, even where old Jamf Pro files are on disk. The HTML report and PDF hold the Protect sections only, whatever template you choose. Old Jamf Pro files in the data folder are no longer reported, so there is no inventory CSV, Period report or AI summary. |
| Protect only, **Needs attention** in the HTML report | Counts open Protect alerts. Says which files were not collected or could not be read, which checks could not run, and how many Macs a check could not judge. |
| Protect Computers | Three new columns at the end: Signatures Behind, Agent Behind, Disconnected Over 24 h. |
| Protect Plans | New rows below the plans. |
| Protect Overview | A new **Protect agents** block below the existing rows. |
| OS Currency **Actively Exploited CVEs** (workbook) and **CVEs Exploited** (HTML) | A dash where the SOFA feed gives no list for that release. It read 0 before. Anything that reads the column as numbers must allow for the dash. |
| Mobile sheets with a damaged mobile device list | No rows with empty names and serial numbers. The list counts as not read, so **Mobile Inventory** and **Mobile Supervision Status** are left out when no other file gives device rows. |
| Jamf School **Overview** screen | Shows what was collected when only users, groups or classes were. It said there was no data. |
| A Jamf Protect computers file that cannot be read | A Jamf Pro or Jamf School workbook run that uses Protect is now Partial and names it. |
| Management Health | Up to six new finding rows, where their data has been collected. After the existing rows, **Enrollment safety net** rows: the Macs the check flags, then counts. The rows above do not move. |
| Device counts | "Active (non-stale)" is now "Active (in contact)". A new "Not counted" row holds Macs that are neither active nor stale, such as a Mac with no usable date. |
| Compliance Posture | A security row reads "Not counted" when most Macs did not report the control. Under the default security policy a new line under "Compliance bands" then says what that means, and the rows below it, the table included, move down one. |
| Update Status | A new **Total Plans** row under Total Devices: the plan count, or a dash. The rows below it move down one. |
| Patch Summary Dashboard | **Total Patch Titles** adds "N with devices" beside the count. Active and Inactive Computers, and the ratio that scales each title's totals, count the Macs in contact, so a Mac with no usable date, a date in the future or no Jamf binary is now inactive. With no Mac in contact, a line under the ratio says so, the adjusted totals read 0 and **Top 10 Critical Patches** is empty. |
| OS Currency (workbook and HTML) | New visionOS rows. Apple TV devices now count against the tvOS rows and Apple Vision Pro against the visionOS rows, not iOS / iPadOS. Both count in the share of mobile devices on a current OS, so its Trends line and a `mobile_os_current_pct` alert can move with no device changed. |
| Offline Outreach CSV | The Stale Tier can be "Not counted". |
| Fleet Drift | Up to three new sections: FileVault changes, patch policy failures and benchmark rules newly failing. |
| Backup diff | The Summary and both copies hide passwords, keys and tokens in more forms. This is best effort: read a copy before you share it. |
| Shared logs and diagnostic bundles | They hide more passwords and tokens, and private keys. `REDACTED_REST` stands where the rest of a text was left out. This is best effort: read them before you share them. |
| Period report | A "Measured differently" column marks figures whose rule changed. "Managed Macs" is now "Macs". An extension attribute's start and end values now come from that day's collect. 2.12 almost always left them empty. It says when an extension attribute results file could not be read whole: the window explains why no attribute is offered, and the **About** sheet names the date of a file whose values are blank. |
| Fleet workbook and fleet CSV | They say when a workspace's newest daily summary or summaries folder could not be read, and which day its figures are from instead or that it is left out, or that a workspace is Protect only and has none. A run that writes no fleet CSV for a group says why. Compliance chart titles number baselines whose names read alike. |
| Security Score | A run that writes a workbook with an **Executive Summary** tab now says when the cached SOFA feed cannot give the macOS or XProtect currency figure. A later run on the same day no longer replaces that day's score with one that could not measure a factor it had counted, unless a change to **Leave unmanaged devices out** between them changed which Macs it counts. The kept score is the one in that day's saved history, which Trends reads. The Security Posture screen and the workbook's **Executive Summary** work the score out again from what they can read, so they can show a different one. |
| Chart images | The footnote starts with "As of" and a date. |
| Custom date fields | A value with a two-digit year keeps its text. "Days Until" is blank and "Status" is blank, or "Unknown" when the value names the month. The run log counts the numeric ones per field. |
| HTML report exceptions | An expiry date the app cannot read is marked "Not valid". Config Doctor names the exception and the date. |
| Order of rows | The patch velocity, fleet drift, security agent and security gap lists sort names the same way whatever the Mac's region. A Mac set to the US region sees no change. |
| HTML report | New sections for deployments and patch policies, patch version history and Protect agents. Existing section links still work. It says when no Protect alerts were collected, instead of that there are none. |

With `notify.detail: full`, the webhook success card can carry three more facts: "Sources not
read", "Jamf Pro backup" and "Changes". At either level, the card of a run that left sources
uncollected also carries "Sources not collected" with the count.

## Command line, files and new settings

- New command: `junco treat-as-shared`.
- `junco check --json` findings have a sixth key, `reason`. It is `null` except on the background
  item's finding, where it names why. A script that expects exactly five keys needs the sixth.
- Every backup's `manifest.json` now records the Jamf Pro result under `products.pro`.
- `junco schedules list` gains a status column: the fifth tab-separated field, in capitals, with
  `-` where no run has finished, ahead of `(disabled)`. A script that splits the line gets one more
  field.
- A backup whose Jamf Protect part was skipped now logs `[warn] backup written without a Jamf
  Protect part:` where 2.12 logged `[ok] backup written:`. Change a script that matches the old
  line.
- The CSV folder has new text a script or filter may meet. The run log can say `[info] moved the
  earlier <name> to the Trash. Files only it holds:` or `[warn] what is left of the earlier <name>
  was kept as` (for a copy in the archive, `in the archive folder` comes before `was kept as`). A webhook card can carry `CSV folder: Not written`. The reports folder or the
  archive can hold folders named `<name>_csv.recovered-<number>`, and files named
  `<name>.recovered-<number>`, which the app kept rather than lose what was in them.
- `junco check` now tells apart two security agents, or two mSCP baselines, whose long
  names read alike once cut: the later one ends with ` (2)`, as on the screens. A script that
  matches a check line by name sees the new ending.
- `junco check`, `check --json` and `school-check` now hide hosts, tenant and environment IDs,
  the workspace's other logins, other workspaces' and Macs' names, home folder user names,
  synced and warned folder names, email and IPv4 addresses, phone numbers, serial numbers and
  the sentences macOS writes for file errors in what they print. 2.12 did not hide them.
  A script that matches a line by one of these no longer finds it. See
  [what is hidden](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line#gating-a-job-on-config-health).
  **Names that could not be hidden**, under [What to expect](#what-to-expect), says when some
  names may not be.
- `junco check` has new finding ids. Four are failures, so the command exits `1`:
  `environment.no_login`, `environment.other_login`, `backups.folder_unusable` (a backup
  schedule on this Mac covers the workspace, a Jamf Pro backup is expected, and `backups` is a
  link, is not a folder or cannot be read) and `shared.folder` (the workspace's folder, or the one it
  is in, cannot be listed, and shared settings are held for that). See
  [New check finding ids](#new-check-finding-ids) for all of them.
- A Protect only workspace no longer offers **Remove** or **Disconnect** for its login. Setting up
  a login under a name that jamf-cli already has for a different Jamf service is refused.
- Connecting Jamf Pro, Jamf School or Jamf Protect under a jamf-cli login name that another
  workspace uses is now refused, unless the workspace you are connecting already uses that login. To
  connect the same tenant to two workspaces, give each its own login name.
- `html` and `backup` now write a Run History record and post the `notify:` cards, as
  `collect` and `generate` do.
- Error messages printed by the command line are redacted, as Run History already was.
- A `config.yaml` that cannot be read stops the command line, scheduled runs and the app's own
  Jamf Pro commands. **New Backup** still runs, but holds back the Jamf Pro part and is marked
  Partial.
- A collect, a report or setup in the app, and `junco collect`, no longer rewrite a `jamf_cli`
  section that holds something the app could not read. When no login could be read, they go on,
  and a collect or a report says so in a `[warn]` line. When another login is named, they stop
  with an error, setup at its first collect at the latest. A mistyped `data_dir` in that
  section, or a `config.yaml` that does not load, stops them all.
- A relative `branding.logo_path` that leaves the workspace with `..` is no longer read. Use a
  full path.
- A `schedules.json` or `connections.json` that cannot be read is no longer taken for an empty
  list. That includes one that is a link to a missing file, for example on a disk that is not
  connected. Connect the disk, or restore a copy of the file.
- While `schedules.json` cannot be read, the managed schedules still run, the hand-built ones do
  not, and the Schedules screen says so. If it is not valid data, the next save keeps the old file
  beside it and starts a new list.
- While `connections.json` cannot be read, the Connection card on Data Sources says so for a
  Platform API profile, and the file stays as it is. If it is damaged, **Start a connection**
  there begins a new list and first keeps the old file beside it, named `connections.json.broken-`
  followed by the date, time and a short id. The `schedules.json` copy is named the same way. The
  app does not delete these copies. A script that looks for one should match
  `schedules.json.broken-*`.
- When a run reuses a file name (`output.timestamp_outputs` off, or `--output` naming the same
  file) and the earlier CSV folder holds a CSV the new one does not have, that folder goes to the
  Trash and the run log names the files. A CSV of yours named like a workbook tab is replaced, so
  keep your own files elsewhere. A volume with no Trash, and the room archiving now needs, are
  described in
  [Configuration](https://github.com/tonyyo11/jamf-reports-community/wiki/04-Configuration-and-Templates).

New settings, all optional:

| Setting | Default | What it does |
|---|---|---|
| `jamf_cli.collect_opt_in` | empty | Turns on extra counts that are off by default (LAPS rotations, admin accounts, API integrations, action logs). |
| `devices.exclude_unmanaged` | `false` | Leaves unmanaged devices out of the figures. |
| `thresholds.deployment_failure_warning_percent` | `10` | Warning level for failed deployments. |
| `thresholds.deployment_failure_critical_percent` | `25` | Critical level for failed deployments. |
| `output.latest_copy` | `false` | Keeps a fixed-name copy of the newest reports. |
| `charts.story` | `guided` | How much a chart says besides its data: `plain`, `guided` or `annotated`. |
| `charts.palette` | `standard` | Chart colors: `standard` or `colour_blind_safe`. |

See `config.example.yaml` for each one.

### New check finding ids

These `junco check` ids are new since 2.12.0. Only `check --json` prints ids, with the level
as `severity`. The text output prints `fail` findings as `[error]` and `suggest` findings as
`[info]`. `<n>` stands for a number.

| Finding id | Level | Changes the exit code |
|---|---|---|
| `environment.no_login` | `fail` | Yes, exits `1` |
| `environment.other_login` | `fail` | Yes, exits `1` |
| `backups.folder_unusable` | `fail` | Yes, exits `1` |
| `shared.folder` | `fail` | Yes, exits `1` |
| `automation.legacy_plist.<n>` | `warn` | No |
| `automation.legacy_plist.more` | `warn` | No |
| `backup.pro_on_shared_storage` | `warn` | No |
| `config.value.charts.historical_csv_dir` | `warn` | No |
| `config.value.charts.palette` | `warn` | No |
| `config.value.charts.story` | `warn` | No |
| `config.value.custom_eas[<n>].current_versions.dropped` | `warn` | No |
| `config.value.custom_eas[<n>].current_versions.notList` | `warn` | No |
| `config.value.devices.exclude_unmanaged` | `warn` | No |
| `config.value.jamf_cli.collect_skip.notList` | `warn` | No |
| `config.value.jamf_cli.collect_skip.optIn` | `warn` | No |
| `config.value.jamf_cli.data_dir` | `warn` | No |
| `config.value.output.archive_dir` | `warn` | No |
| `config.value.output.latest_copy` | `warn` | No |
| `config.value.output.output_dir` | `warn` | No |
| `config.value.platform.compliance_benchmarks.dropped` | `warn` | No |
| `config.value.platform.compliance_benchmarks.notList` | `warn` | No |
| `config.value.retention.archive_dir` | `warn` | No |
| `config.value.sheets.only.dropped` | `warn` | No |
| `config.value.sheets.only.notList` | `warn` | No |
| `config.value.sheets.order.dropped` | `warn` | No |
| `config.value.sheets.order.notList` | `warn` | No |
| `config.value.sheets.skip.dropped` | `warn` | No |
| `config.value.sheets.skip.notList` | `warn` | No |
| `config.value.textLists.more` | `warn` | No |
| `config.value.thresholds.deployment_failure_critical_percent` | `warn` | No |
| `config.value.thresholds.deployment_failure_critical_percent.number` | `warn` | No |
| `config.value.thresholds.deployment_failure_warning_percent` | `warn` | No |
| `config.value.thresholds.deployment_failure_warning_percent.number` | `warn` | No |
| `config.value.thresholds.deployment_failure_warning_percent.order` | `warn` | No |
| `ea_results.unread` | `warn` | No |
| `environment.profile_shared_unchecked` | `warn` | No |
| `server_health.laps_privilege` | `warn` | No |
| `server_health.opt_in_unknown` | `warn` | No |
| `workspace.linked_folder` | `warn` | No |
| `workspace.linked_root` | `warn` | No |
| `snapshots.csv_exports` | `warn` on shared storage, else `suggest` | No |
| `workspace.old_diagnostics` | `warn` on shared storage, else `suggest` | No |
| `server_health.not_permitted` | `suggest` | No |
| `shared_config.first_sight_review` | `suggest` | No |
| `workspace.half_copied_backups` | `suggest` | No |

`snapshots.account_names` and `workspace.csv_inbox` are not new, but can now be `warn` where 2.12.0
only suggested.

## Shared workspaces

A workspace is shared when another Mac or a sync provider can reach it.

- A scheduled collect stands down if another Mac collected within the last 12 hours
  (`shared_workspace.min_collect_interval_hours`). The claim between Macs is a courtesy, not a
  lock: two Macs can still run at once.
- Some settings that a teammate changes in the shared `config.yaml` are held at a safe value on
  your Mac until you confirm them in Config Doctor: those that name a folder or file, a login, the
  webhook or the time-stamp server, what is collected or kept, whether backups go to shared
  storage, and whether the workspace is shared. Column mappings and thresholds apply at once. The
  command line cannot confirm. A logo outside the workspace now waits for a Confirm too.
- A mistyped folder line in the shared `config.yaml` is refused on every Mac on 3.0 that uses the
  file. A value the Mac confirmed earlier does not stand in for it. For `jamf_cli.data_dir` that
  stops the collects and reports of all of them. Each Mac that posts failure cards sends its own,
  and with `notify.detail: full`, the default, the card names the line.
- A shared workspace with only Jamf Protect does not run on a Mac until someone confirms its
  Protect login there, in Config Doctor. Every Mac asks for itself. Run History says that it is
  waiting. Leave the schedule as it is. A Mac that had accepted the workspace as Protect only
  still writes Protect only reports while it waits.
- If a Mac cannot read its record of the settings it accepted, **Needs attention** lists it. Until
  you confirm them again in Config Doctor, which replaces the record, shared settings stay at their
  safe values, but which Jamf services the workspace uses still follows the shared `config.yaml`.
  Until then, sources you turned off are collected again and opt-in sources stay off.
- While this Mac cannot list a workspace's folder or the workspaces folder, shared settings it
  cannot check use their safe values, and Config Doctor and the banner show **The workspace's folder
  cannot be listed**. Give your account permission to read both folders. This can hold for a
  workspace that only you use. See [Security](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations).
- A failed run's log says `no card about this is sent` when this Mac has not confirmed the webhook
  in `config.yaml`, or cannot check it.
- When a shared network folder is not mounted, a scheduled run fails and keeps nothing: no run
  log, no Run History entry and no webhook card. A schedule that collects is tried again the same
  day. A backup, or a report from saved data, waits for its next time.
- If the app cannot tell that a folder is shared, use **Treat as shared** in Config Doctor or
  `junco treat-as-shared --profile <name>`. The command only lists what would change
  until you add `--apply`.
- If this Mac saves newly accepted settings while you choose **Stop treating as shared**, the
  stop does not go through and the workspace stays treated as shared. Reload Config Doctor and
  try again.
- Jamf Pro and Jamf Protect backups need your choice before they write to shared storage. See
  [Exit codes](#exit-codes) for the Jamf Pro backups that still run while you decide.
- The app does not save settings when the workspaces folder is a link into shared or synced
  storage.
- A **Needs attention** list saved by a Mac whose clock is more than a day ahead is still shown.
  The next run that raises or clears an item saves the list with the right date, so it cannot
  replace newer items later. A list dated more than a year ahead ranks behind the others, and
  its items are still shown. A Mac that is days fast and was offline still replaces, when it
  syncs, what was raised meanwhile, until the checks run again. A Mac whose clock is days slow
  writes its list into the other Macs' run records too, and with a sync client that can put
  back an older record of their run.
- If a Mac may not rewrite a run record dated more than a year ahead, the items in it stay
  listed until you dismiss them. Once that date is less than a year away, the record counts as
  the newest again, over what was raised until then. In this case a Mac whose clock is more
  than a year slow can lose warnings.

The app makes a best effort at security, informed consent and alerting for a team. A
compromised Mac or a badly set up repository is outside what it can handle, so limit who can
read and write the shared location.

## Best practices

**After you upgrade.** Run `junco check --profile <name>` for each workspace, or open Config
Doctor. Correct each line it says is not used, in `config.yaml`, before you save anything on the
Config screen, and run it again. A mistyped folder line shows as a warning, so `check` does not exit
`1` for it: read what it prints. A folder key
spelt with other capitals or with a hyphen, or placed under another section, is not found and still
counts as not set. `html.history_file` and `branding.logo_path` are not checked in this way.

**Shared storage.** Give the folder only to people who may see the fleet's data. Upgrade every
Mac together, run the same app version on each, and use the same jamf-cli profile name. Sync providers and open
files can leave conflict copies that the app cannot prevent.

**Schedules.** One background item wakes about every five minutes and runs every schedule.
Allow it under **Login Items**, or deploy the Managed Login Items profile. It runs only while
you are logged in. A run that has started keeps the Mac from idle sleep until it ends; the
display may sleep, and closing a laptop's lid still sleeps it. A Mac that was asleep catches up
**Refresh data only** and **Refresh + Generate** schedules at its next wake. The other schedule
types run only if the Mac wakes within 15 minutes of their time. To start on a sleeping Mac,
set a wake time with `pmset`.

**Backups.** A backup from a schedule or `junco backup` that fails posts the failure card, where a
webhook is set up, and exits with jamf-cli's code, or 1 when the app stopped it itself. **New
Backup** in the app shows the failure on screen and posts no card. When jamf-cli reports its own
export as partial (exit 7), or reports success but leaves a list of what it could not export, the
backup is Failed and exits 7: the files it returned are kept, but it is no restore point. A backup
whose Jamf Protect part falls short beside a stored Jamf Pro backup, or whose Jamf Pro part waits
for your answer, is Partial. A backup that keeps nothing by your own choice is recorded as
skipped. A scheduled backup that keeps nothing because Jamf Pro still waits for your choice is
Partial and posts the failure card. A backup that was kept without its Jamf Protect or Jamf Pro
part posts a "Backup is missing a part" card with the reason, from a schedule or from `junco
backup`. When a setting or an open choice holds the part back, the card comes once, and again when
the reason changes or comes back; for a Protect part that failed, once a day. The choice is under
**Backups**, or in Config Doctor for a setting this Mac has not confirmed. A backup whose Protect
part was skipped still exits 0. With Jamf Pro backups turned off on that Mac and the Protect part
held back or Jamf Protect not connected, every backup keeps nothing: one card, "Scheduled run
failed", says so and why. 3.0 does not remove the newest complete Jamf Pro or Jamf Protect backup,
however many partial ones follow, and keeps backups it cannot judge while no complete Jamf Pro one
is newer (see
[Security](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations)).
The app keeps the newest 10 scheduled Jamf Pro backups that hold files and are not dated in the
future; an empty or unfinished folder takes none of those places. Of the scheduled backups without
a Jamf Pro part, where you declined it or it failed, it keeps the newest 10 beside them; once
there are 10 Jamf Pro backups, one that is older than all of these goes too, unless it still waits
for a later backup with a complete Protect part. After you turn Protect off, a backup without a
Jamf Pro part is removed once 10 newer Jamf Pro backups are kept, unless it still waits for a
later backup with a complete Protect part. Those still waiting, at most 10, stay until you delete
them. If no Jamf Pro backups run either, nothing more is removed and up to 10 stay. The ones left
can hold credentials. That removal is for a backup folder that holds only `protect/`,
`manifest.json` and files whose names start with a dot. One without a Jamf Pro part that holds
anything else takes none of those places and is not removed. Once it no longer waits (a later
backup's Protect part completed, or more than 10 are waiting), each clean-up logs `[warn] backup
<folder>: manifest says the Jamf Pro part failed or was skipped but the folder holds Jamf Pro
files — kept`, whatever the extra item is. Take the item out, and the folder is treated like the
others, or delete the folder. A Jamf School backup has no Jamf Pro part either, but it is not
counted with those: it takes one of the 10 places a Jamf Pro backup takes. So after a workspace
moves from Jamf Pro to Jamf School, each School backup can push out the oldest of the 10, and
after 10 with a complete Protect part no older scheduled Jamf Pro backup is left, nor an older one
whose Jamf Pro part failed or was skipped. Move any you want to keep out of `backups/`. The newest
complete Jamf Pro backup is kept until the ten newest are all School backups. On shared storage
the clean-up deletes only the ones this Mac made. Backups can contain secrets, so protect the
folder. With jamf-cli 1.40.0 or later, a Jamf Pro backup also holds the action log, with names. A
workspace with only Jamf Protect has no backup in this version.

**Backup labels and rows.** **New Backup** now refuses a label that begins with `scheduled-`
(in lower case): the clean-up of old scheduled backups goes by that start. A backup already
saved with such a label, in 2.12 for example, still counts as a scheduled one, so the clean-up rule applies to it and can delete it; move it out of `backups/` if you want to keep it. A
backup that is dated more than a day ahead, was not finished or has a record file that does not
read says so under its name, is listed after the others (a sort by Backup, Files or Size can place it higher) and is
never the latest one.

**Backups that stop.** **Needs attention** lists a scheduled Jamf Pro backup when the newest one
kept is older than two of the schedule's intervals (14 days for weekly, 2 for daily), or when
none is kept four hours after the schedule last started. Monthly schedules are not checked. With
a `notify` webhook, the background item also posts one "No recent backup" card each time backups
stop, not one a day. A card that this Mac cannot record as sent, or that the webhook takes but
does not answer in time, can come again on later days. To clear it, get a backup kept: check the Backups screen and the last backup
run in Run History. It covers the Jamf Pro workspaces that a backup schedule on this Mac backs
up. A workspace added after that schedule last started, with no backup yet, waits for its next
run. A workspace where you chose not to back up Jamf Pro on shared storage is not listed. An old
schedule file that 3.0 did not import, for example one limited to a list of workspaces or picked by
a group filter, is not watched either. Config Doctor lists it as **Old LaunchAgent plist**: build
the schedule again in the app if you still need it, then remove the file with the command that
row gives. While the app's background item is off the row gives none: turn the item on under
Login Items first.

**A schedule time the app cannot read.** Such a schedule never runs on its schedule. When backup schedules cover a
workspace and none of them has a time the app can read, **Needs attention** says so, and with a
`notify` webhook one "Backup schedule not running" card is posted. Delete the schedule and add
it again. An old schedule file from before 2.8 that is still on the Mac may go on running it;
Config Doctor lists that file.

**One more try.** A scheduled backup that fails because jamf-cli timed out, the login keychain was
locked or the server could not be reached is tried once more the same day, at least an hour later,
by the Mac where it failed, if that Mac is on. With a `notify` webhook, the failure card of a
schedule for one workspace says that a second try follows. When that card does not say so, no
second try is coming and someone has to act. A schedule that covers several workspaces posts each
card at once, and none mentions a second try, though one may follow: check Run History later that
day. There is none when that hour runs past midnight, and a try the Mac misses is not made up the
next day. A rejected sign-in or a full disk is not tried again. When jamf-cli reports both a
rejected sign-in and a network failure, the backup counts as a rejected sign-in. A second try that
fails the same way posts no second card, so check Run History before you count on that day's
backup. Run History shows both runs.

**Disk space.** A Jamf Pro backup does not start when the disk has less free space than the newest
finished Jamf Pro backup takes, plus 100 MB. It ends as Failed and says how much is free and how
much is needed, and the Jamf Protect part of that run is not made either. If the free space cannot
be read, the backup runs and its log says it was not checked. A backup folder dated more than a
day ahead, by its name or by the record inside it, as a Mac with a wrong clock makes, is not
counted and not removed. The clean-up of old backups after a backup says so in the log: check that
Mac's date and move the folder yourself.

**Schedules the app cannot read.** A schedule whose time the app cannot read, such as one imported
from before 2.8 or edited by hand, is now reported as failing. The strip at the top of every
screen names it. The Overview's collecting line, and the **Automation** screen with
**Manage automation** on or off, say that it will not run on schedule. **Run now** still runs it.
Delete it and add it again. Such a
schedule, or one that is switched off, no longer ticks **Set up a schedule** on the Overview. A
schedule that has not run yet shows no status.

**Command line only.** `collect` creates a workspace that does not exist yet. `schedules add`
registers the background item, so your schedules get the missed-run checks. A `cron` job or
launchd job you write yourself does not. Handle exit 7, and never run as root. A `--scheduled-run`
after a manual collect the same day now collects what is due, where a schedule that collects every
tier was skipped.

**A fixed file name for dashboards.** Set `output.latest_copy: true`. Each run copies its
reports into a `Latest` folder inside the reports folder, without the date in the name, such as
`jamf_report_<profile>.xlsx`. The dated files stay. If a copy fails, the run logs a `[warn]` line
and still succeeds.

**Installing across a fleet.** Install the `.pkg`, then jamf-cli. Set options with a
configuration profile and pre-approve the background item. See
[Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro).

## What to expect

**Translations.** The app's screens are in English, French, Spanish, German, Brazilian
Portuguese, Italian and Japanese, following your Mac's language. The translations are made by
machine and no fluent speaker has reviewed them. Reports, workbooks, CSV files, command line
output, logs and webhook cards stay in English.

**Values that now match.** A value with a Turkish dotted or dotless i now matches what you typed
in `config.yaml`, such as the security policy's on and off words or a yes-or-no custom attribute's
true value. A space typed before or after such a true value, or a current version, no longer
counts. Those attributes' counts can change on the next report.

**Dates on screen.** Dates and times on the app's screens follow your Mac's region: "22 Dec 2026
at 14:05" in the United Kingdom, "Dec 22, 2026 at 2:05 PM" in the United States. A schedule's
cadence reads as a sentence, such as "Every Monday at 07:30". Reports, logs, file names and
command line output keep their fixed English form.

**Messages that stay.** A toast that warns, reports a failure or carries a button now stays
until you dismiss it or switch workspace or demo mode; a newer warning or failure takes its
place. VoiceOver reads each toast as it appears, and more of the app's controls
can be reached by keyboard and VoiceOver. It reads a result, such as a save, a connection test,
an export or a check, once, and again when the next attempt repeats it. Warnings that
show together on Compliance, Audit, Devices and Schedules are read as one.

**Dismiss in Needs attention.** It now hides only the items the strip names, three at most. The
others are named next. 2.12 hid them all.

**Scheduled runs after a manual collect.** A collect you ran earlier no longer makes that day's
scheduled run or catch-up skip, so expect them to reach Jamf again for what is due.

**Runs that stop early.** The background item continues a stopped collect for up to 24 hours. A
stopped run that nothing will continue reads Partial, and its card says how many sources were not
collected.

**Partial runs.** A run ends as OK, Partial, Failed or Skipped. Partial means something did
not arrive, and what did arrive is written. A collect where nothing arrives is Failed.
A Jamf School or Jamf Protect collect that can read nothing (a refused key or password, or no
connection) does not save its overview, so the last one and its date stay.

**"Could not be read".** This means the file or its folder is there, but the app could not open
it or make sense of it. It is not the same as "not collected yet".

- **Patch Compliance** and **OS Updates** show a card, "Patch status could not be read" or "Update
  status could not be read", with the command that collects it again. When a scan listed failing
  plans or devices, **OS Updates** shows those lists instead of the card, even when its totals are
  zero.
- **Devices** says which inventory could not be read, and why. It does not show an older file in its
  place.
- **Offline Outreach** names each list it could not read, instead of showing that nothing was
  collected.
- **Health Audit** warns when a saved audit or group analysis could not be read, instead of
  saying there are no findings or no unused groups.
- A file that did not read gives no figure and no freshness date to a report, a sheet or a page
  heading, which can then be older than before, or missing. Its date can still appear to say which
  file it was, as on the period workbook's **About** sheet. **Audit** says "Last audit: not read" or "Last analysis:
  not read" instead of "Never". A screen's age label for a source, and the stale-data banner on
  **Trends**, can still show when the unread file was collected or written. With only a damaged
  Jamf Protect file, the **Protect** page shows that age label and the "Could not be read"
  notice, and no data. The HTML and PDF report also name a mobile configuration profile file
  they could not read.
- The Jamf School **Overview** says so too when the device list or the school overview did not
  read: a **Devices** or **In Jamf School** card reads "could not be read" where the tiles or
  counts were, and collecting again brings them back. The School workbook writes its **Device
  Health** tab even when every figure is unread. The **Automated Device Enrollment** card stays
  when its list could not be read. Where a device scan was collected and the
  device list did not read, the line about the scan says so too.
- In a report, what comes from that file is left out. The report and the run log usually say so,
  but not for every file. Whether the run ends Partial (exit 7) depends on the file. A file is
  **refused** when it is a link, has a folder in its place or is larger than 64 MB (256 MB for
  computer, mobile device and extension attribute lists, and for the DDM status, MDM command
  and School device detail scans). It is
  **damaged** when it is cut off or is not a list.
  A list may be bare, or under `results` beside a `totalCount`. When that count is higher than
  the rows, or is not a count, the file holds one page of a longer list and is not read; the run
  log and the reports say so.
  - **Computers list:** damaged exits 7. Refused exits 0.
  - **Audit, its Platform API checks, and the patch and update device failure scans:** refused
    or damaged exits 7, where
    the report shows them. An HTML or PDF report shows the Platform API checks only in its **Audit
    findings** section (Full Instance, Compliance, Security Posture, and Custom with the Audit
    Summary tab), so an Executive report does not end Partial for them; a workbook's Audit
    Summary tab counts them in any template.
  - **Other files,** such as the security or patch status file: an HTML or PDF report exits 0. A
    workbook exits 7 if a tab fails.
  - **Protect files in a Protect only workspace:** an HTML or PDF report exits 7 if one is refused
    or damaged.
  - Exit 0 alone does not prove that every source was read. Check the **Not included in this
    report** list in the HTML report's **Audit appendix**. It also names a daily summary, SOFA feed
    cache, server health file, enrollment safety net file or ADE token file that could not be read.
    A server health, Mac section or patch title file dated too far ahead is passed over for an
    older one, and is named only when there is no other file of its kind. These leave a run at
    exit 0. The list does not cover every file.
- When the newest daily summary cannot be read, the HTML report does not put an older day's
  figure in its place. The Overview, Trends, Jamf School and fleet screens and the period report
  do show the newest day that can be read, and do not say that a newer one was not.
- For the exit 7 cases of an HTML or PDF report made on its own, the Generate sheet names each
  missing source, and so does the webhook card of `junco html` with `notify.detail: full`.
- With `html.with_workbook` on, the HTML written beside a workbook counts too. There are three
  cases:
  - The HTML is written and leaves no such source out. It does not change the run's result.
  - The HTML has to leave out a source for one of those reasons. The run is Partial (exit 7),
    even when every tab of the workbook is whole, and the workbook is still written. A script
    that reads exit 7 as "no report" will reject it. With `notify.detail: full`, the success
    card of a scheduled run or of `junco generate` names the source under "Sources not
    read". The Generate sheet, the Overview and Trends name it too, and mention tabs only when one
    failed.
  - The HTML cannot be written at all. That alone does not change the run's result; the run
    log gets one `[warn] HTML report not written` line.
- **A cut-off extension attribute results file** is not left out whole: the rows before the cut
  are still shown. The HTML report and the workbook's custom extension attribute, **EA Coverage**,
  **mSCP Compliance**, **Charts** and **Compliance Trend** tabs say that the file was cut off. The
  daily summary and the period report take no figure from it. In the app, the mSCP Compliance
  cards on **Compliance Posture**, **Extension Attributes**, risk scores and the Overview cards
  **Top Failing Rules** and **Security Agents** take no figure from it either. Where custom
  extension attributes or baselines are configured, Config Doctor says in one row that they were
  not checked.
- Most data files a report could not read, or could read only in part, also raise a **Needs
  attention** item. It goes away when a later report reads that data and finds it readable, or
  finds no file. Data that only one kind of report reads is cleared by that kind of report.

To fix it, collect again. If it still happens, check that the data folder holds an ordinary folder
for that data, with a file this Mac can open. A leftover link or file under an old folder name
(such as `computers-list`, `patch_status` or `audit-findings`) is ignored when the current folder
has data, and you can delete it. A link or a file in place of the current folder (`computers`,
`patch-status`, `audit`) is never ignored.

**Failed scheduled runs.** Run History records the failure. If the profile has a `notify`
webhook, a failure card is posted to it. The app also reports schedules that are overdue. When
the app finds the disk full, the message says so: free up space. When a folder or file is refused
for another reason, check the workspace folder, the folders set in `config.yaml` and their
permissions. A report that cannot be written names the file, its folder and the system's reason
in Run History. A failure card with `notify.detail: full` names the file, hides the folder's
name and leaves macOS's reason out. For a CSV folder, a run
manifest or the Latest folder it is a warning, and the report itself is there. When it is the CSV
folder that could not be written, `generate --csv-folder` also exits 7, and the **Generate** sheet
lists the CSV folder as failed. A server that
cannot be reached is named as such in the run's log and on a backup's Run History row, not as a
rejected sign-in. A certificate the Mac cannot verify counts as this too, so check certificates
and any proxy before you change a secret. So does a sign-in request that gets no answer. The
**Generate** sheet and the token line in **Settings** then say that the server could not be
reached and do not send you to your credentials. The setup check for Jamf School and Jamf
Protect does the same for a DNS, connection or certificate failure, and records no connection:
run the step again once the server answers. It waits 60 seconds, so there a sign-in that gets no
answer ends as "not checked", and the connection is recorded. It also tells apart a server that
is throttling and credentials that were accepted but lack a permission. It cannot tell a refused
key or password from other failures, and asks you to check the credentials for those.

**Names that could not be hidden.** The app hides names, such as those of your other
workspaces, in text that is made to be shared. It now tells you when something that lists such
names cannot be read, or when there are more than 200 workspaces, and in some places leaves the
text out. With more than 200 workspaces the app gives that as the reason, also when a list could
not be read as well.

- In **Needs attention** items and in **Explain this run**, you see "Not shown: something that
  lists names to hide could not be read." in place of the text, or, with more than 200 workspaces,
  "Not shown: more than 200 workspaces, too many to hide every name." Items in the app's own
  fixed words still read in full. A stored item keeps the sentence it was written with.
- When a list of a workspace's logins cannot be read, each line of a run's log in Run History
  reads that sentence after its marker. The run's result does not change.
- With `notify.detail: full`, the failure card and the "No recent backup" card say "Not sent" in
  place of the error. Read the error in the app on that Mac.
- `check`, `school-check`, `treat-as-shared` and `diagnostic-bundle` warn that some names may
  not be hidden.
- **Copy** and **Export** say the same, and the diagnostic bundle carries a note. Read what you
  share before you send it.

**File errors in shared text.** When macOS gives an error about a file, the app's English
text puts "[macOS error]" before macOS's sentence. Text that is made to leave the Mac, such as
a diagnostic bundle, a webhook card, a copied or exported line, a **Needs attention** item kept
in the workspace and the input to the on-device AI, leaves the sentence out and keeps the code:
"[macOS error] (NSCocoaErrorDomain 513)". The app and its run logs still show the sentence. A
script that matched macOS's words in shared text no longer matches. Lines that 2.12 wrote do
not mark the sentence, so a copy or a bundle that holds them still holds it. Read it before
you share it.

**Stand-downs.** A scheduled collect that stands down for another Mac is recorded as skipped and
exits 0. It is not a failure, but its Run History row reads Partial, because nothing was collected
on this Mac. A split collect that is being continued stands down too. After a stand-down for a
recent collect it then checks each source it had left. If another Mac collected them all, the run
reads OK (Skipped while another Mac is writing the report); if not, it reads Partial, names them
in Run History and counts them on its card. After a stand-down for a live claim it makes no such
check and is recorded as partial, like any other.

**Stale devices.** "Active" now means in contact within the stale days, so a Mac without a
usable date or without a Jamf binary no longer counts as active. Your first 3.0 figures can
differ from 2.12 for this reason. When you change `thresholds.stale_device_days` or `stale_basis`,
past days are now counted again under the new rule, where the saved data allows. A day that
cannot be counted again keeps its number, and Trends marks where the rule changed. Change the
rule after your first 3.0 collect, not before: days saved by 2.12 are read under the rule in
force at that collect. The Security Score can step once, because a Mac with no usable date,
a date in the future or no Jamf binary no longer counts as checked in; past scores are not
recounted.

**The date a screen judges from.** The Devices list, the Overview's Recent Activity, Offline
Outreach, Management health on Health Audit, and the HTML report's follow-up list, contact-gap
counts and management findings count days since check-in, inventory or contact to the date of the
newer of the two files that list the Macs (for mobile devices and Jamf School, their own file's
date), never later than the time the report or screen is made. The stale and active counts in the
workbook and the daily summary, and the Checked in share on Security Posture and Scoring, count
inventory and contact the same way, but take days since check-in from the device compliance
report, as of that report's date. The HTML report's At a glance stale count and its security score
come from the newest daily summary. Needs attention and the Devices heading show that stale count
too, and count the Macs in the `computers` data instead when the summary gives none. The summary's
count can differ from the follow-up list below it. When either file that supplied Macs has no
usable date, ages count to the time the report or screen is made. MDM profile and identity
certificate expiry on Macs are judged against today.

**A report describes the collect day:** days since check-in, inventory or contact are counted to
the day the data was collected, and the HTML follow-up list and the sheets that count to it print
that day. A report made later from the same data can show fewer stale Macs, and can show more
contact gaps, than one counted to today. When two files supplied Macs, the newer file's day is
used, except for the device compliance report's own check-in day counts, which stay as of that
report.

Ages are full 24-hour days up to the time the data was collected, so a device can show one day
less than the difference between the two dates, and can become stale a day later than the dates
suggest.

## Known limits

- On Security Posture and Scoring, **macOS current** and **XProtect current** are still judged against
  today, not the date the data was collected.
- The Overview's collecting line checks for another process's run once a minute, so **Collecting
  now** can be up to a minute late.
- The jamf-cli warning dot still pulses; its glow no longer moves.
- Apart from a check of the newest mobile device snapshots at the start of a Jamf Pro collect, the
  clean-up of older saved files (Lost Mode text, web addresses in config copies and run logs,
  account names) runs on its own only after a collect that finishes. While a workspace's collects
  fail, for example because its sign-in expired, those files can stay as they are, and Config Doctor
  may not list them. When a collect that has started stops with an error or is cancelled, one line
  in the run log says they were not checked. Fix the collect first.
- In a Jamf Pro workspace, a day's point on Trends can be built from data saved
  earlier. A summary written today from older data can make Overview report a recent collection
  although nothing was collected then. See
  [Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data).
- In a shared workspace, a Mac still on 2.12 does not show the **Needs attention** items that
  are new in 3.0, such as a data file that could not be read or was read only in part. Its next
  run that saves the list leaves them out, so the 3.0 Macs lose the warning too, until one of
  their runs finds the same thing again. Upgrade every Mac that shares a workspace together.
- In a shared workspace, a Mac on an older version may show an extra backslash in some rare values
  that 3.0 wrote, and keeps it if it saves the settings. Upgrade every Mac that shares a workspace
  together.
- While this Mac cannot list a workspace's folder or the workspaces folder, a workspace that is not
  shared, and that this Mac has no record of, uses its default folders too, whatever its
  `config.yaml` names, and its other held settings use their safe values. Sources you turned off are
  collected again, for one. See [Security](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations).
- A run during which that permission is lost ends with the folders it checked at its start. The
  next one uses the safe values.
- When a fleet report fails in an unattended run, `fleet-reports.log` keeps only the error's
  domain and code.
- The HTML report can show the Security Score with no mention when the SOFA feed reads but
  answers nothing. A run that only collects says it in its log alone.
- A schedule whose time the app cannot read is not in the overdue webhook card, and `junco
  schedules list` does not mark it.
- When a workspace's log folder cannot be read, its schedules read as never run.
- Slash dates such as `03/04/2026` are read month-first. When a custom date field holds values
  that look day-first, the run log warns: those dates are dropped, and others can be read as a
  different day.
- On network volumes such as SMB and NFS the app cannot swap a file in one step. A file another
  Mac adds in that moment can be lost, and two Macs that write the same file in the same moment
  can replace one another's copy.
- If the background item's record of when each schedule last ran is damaged or cannot be read,
  each **Refresh data only** and **Refresh + Generate** schedule runs once more at the next wake,
  weekly and monthly ones too. The other schedule types run only if they were due in the last 15
  minutes. A damaged record is first copied to `tick-state.json.broken-` followed by the date,
  time and a short id, in the app's support folder, and Run History shows one "Background item"
  record that day in each workspace.
- A Jamf Pro login limited to some sites sees a server-wide overview, so the app may keep
  collecting a list that is empty for those sites.
- Action logs need a full administrator. A login limited to sites is refused.
- Failing Macs are counted per software title by the patch policy's name. A policy whose name
  does not start with the title is counted for none.
- **Retire** on the **Automation** screen checks a schedule's name, that it is on and its times,
  not what the old job did. Do not edit schedules while it runs.
- From a Jamf Protect only workspace, **Open Backups** on the health strip, for a workspace with
  Jamf Pro, can open Overview instead. Choose **Backups** in the sidebar.
- A diagnostic bundle can take longer to build when one log line holds many unclosed quoted folder
  names.
- **Move to Trash** for another copy of the app has no time limit on the move itself. A move that
  does not end keeps scheduled runs turned away, and they show as overdue an hour after their time.
- In rare cases an install finishes without the link at the old app name; open Junco in each account
  with scheduled runs, then restart the Mac. Scheduled runs can stop until you do both;
  [Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro)
  shows how to check.
- On a network share where the app cannot swap a file in one step, the clean-up of old run logs,
  `config.yaml` backup copies and saved snapshots can overwrite a change another Mac makes to the
  same file at the same instant.
- After you install by dragging, or move the app yourself, scheduled runs can stay stopped until
  you open Junco and then restart the Mac.
- While another workspace's `config.yaml` does not load, connecting Jamf Pro, Jamf School or Jamf
  Protect is refused until you repair that file, unless the workspace you are connecting already
  uses that login.
- After midnight, the **Continuing today's collect** card can still say "today" for a collect that
  started the day before.
- While a workspace's `config.yaml` is not valid YAML, no webhook card is posted for it, whether a
  scheduled run failed or is overdue: the app cannot read the address. Check **Run History** and
  the **Automation** screen.
- With the background item off, a schedule whose collect stopped early can read **In progress**
  for up to 24 hours, although nothing is continuing it.
- **Add environments**, and connecting a new Platform API profile to an existing workspace, check
  the jamf-cli logins on this Mac but not the names other workspaces use.
- The Devices list and device pages judge MDM profile and certificate expiry again when you
  refresh the list, when new data is collected, or when the list next reloads on a later day. A
  list left open does not change just because the date does.
- If a backup's record file (`manifest.json`) could not be written, the Backups screen lists it as
  **Not finished** and clean-up does not remove it. A backup that is just ending, or still syncing
  from another Mac, looks the same, and the files in it may be a whole backup: delete it by hand
  only after a newer backup has finished without errors and no backup is running or syncing.
- If a data file is stamped later than this Mac's clock, a Devices list loaded earlier can sit up
  to 26 hours behind a screen loaded now, until the next collect. Refresh does not change it;
  switching workspace or restarting the app does.
- When the two Mac files are from different days, ages counted from a date use the newer file's
  day and may read high; the workbook's stale counts, the daily summary and the Checked in share
  take days since check-in from the device compliance report, so when that file is the older one a
  silent Mac can read low by the gap (at most a day within one collect) and be missed as stale, as
  today.
- On **Device Compliance**, **Active Devices**, **Compliance Posture**, **Patch Summary
  Dashboard** and **Executive Summary**, when `thresholds.stale_basis` lists inventory or contact
  and the device compliance report is dated an earlier calendar day than the computer inventory,
  **Ages counted to** names the newer day, but days since check-in are as of the report's date.
  The **Days Since Check-in** columns on Device Compliance and Compliance Posture can then read
  low by the gap. If `stale_basis` also lists check-in, a Mac that has stopped checking in while
  its other listed dates are recent can be missed as stale on all five sheets.
- A mistyped level in `config.yaml`, under `security_policy.controls` (`filevault`, `sip`,
  `firewall`, `gatekeeper`) or in `security_policy.filevault_off_hardware_encrypted`, does not
  stop a report or a scheduled run, and neither mentions it. For example, `firewall: warnign`
  counts as `fail`, so Macs with the firewall off count as gaps and the score can differ from what
  you meant. The hardware-encrypted setting uses the FileVault level instead. The Security Policy
  card on **Config → Scoring** and **Config Doctor** show a warning with the text you typed and
  the level in use. Pick the level you want on the card, or use the button beside the warning to
  accept the level in use. Until then, saving another level leaves the mistyped one as it is.
- Ages are full 24-hour days up to the time the data was collected, so a device can show one day
  less than the difference between the two dates, and can become stale a day later than the dates
  suggest.
- If Macs in different time zones share a workspace, a report made in another time zone than the
  one that collected the data can show some Jamf Pro ages a day too low or too high (two at most),
  because the data files' names carry no time zone.
- If another Mac saves a new mobile device list to a shared workspace while a workbook is being
  made, the Mobile Inventory sheet can show inventory ages too low and miss stale devices, by up
  to the number of days between the two lists. Make the workbook again.
- After `thresholds.stale_basis` is changed, a past day in Historical Trends can count as active a
  Mac whose dates were later than the time that day was saved. Stale counts do not change.
- If a list in config.yaml is empty and the name of the list below it has no colon, the app reads
  the lower entries as part of the empty list, and reports stop. This can happen after Replace, or
  after you delete the last entry. The Config screen shows the problem. To fix it, add an entry to
  the empty list on that screen, then save, or use Replace on that list if it is offered.
- When a save, a Replace or a Keep drops a comment or text the app could not read, that text is kept
  only in the copy, and web addresses in it are left out of the copy, sometimes without the screen
  saying so.
- If two Macs save a shared config.yaml at the same moment, one change can be lost. Check your
  change after saving.
- A change you type while Keep is running can be lost. Check the screen before you save.
- Finish or close an open sheet before you switch to another workspace or turn on Demo Mode.
