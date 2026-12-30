# Deploy with Jamf Pro

This page deploys Junco to the Macs of the people who run reports, using Jamf Pro: the
app, jamf-cli, the app's managed settings and its background item. Each person then signs in
to Jamf once, in the app.

Junco is for administrators' Macs, not the whole fleet. Scope everything here to the
Macs of the people who build reports.

## Requirements

| Component | Requirement |
|---|---|
| Mac | macOS Sequoia 15 or later, Apple silicon. The `.pkg` is arm64 only. |
| Junco | 3.0.0 or later, from [Releases](https://github.com/tonyyo11/jamf-reports-community/releases/latest) |
| jamf-cli | 1.29.0 or later, from [jamf-cli releases](https://github.com/Jamf-Concepts/jamf-cli/releases). 2.12.0 was tested with jamf-cli 1.38.0. |
| Jamf Pro | Jamf Cloud or on-premises. A direct connection uses an API role and client. The Jamf Platform API is Jamf Cloud only. This guide was tested on Jamf Pro 11.34 (Jamf Cloud), deploying to a Mac running macOS Sequoia 15.7. |
| Jamf School | Optional, instead of Jamf Pro: an API key with read methods. See [Jamf School](https://github.com/tonyyo11/jamf-reports-community/wiki/08-Jamf-School). |
| Jamf Protect | Optional: an API client with a read-only role. |

Junco reads from Jamf and never writes to it. The credential needs read access only.

## 1. Create a read-only credential

Create one of these before deploying, so each person can sign in on first launch:

- **Jamf Cloud:** a Jamf Account integration for the Jamf Platform API, at the environment
  level. jamf-cli recommends it.
- **On-premises or GovCloud:** a Jamf Pro API role and client (**Settings › System › API roles
  and clients**).

Grant **Read** only, for the report areas you want.
[Permissions & Access](https://github.com/tonyyo11/jamf-reports-community/wiki/13-Permissions-and-Access)
lists the privilege for each area, and gives step-by-step instructions for both credentials.

For a direct connection, the role and client look like this:

![A Jamf Pro API role with Read privileges only, shown under the app's earlier name](images/deploy/api-role.png)

![A Jamf Pro API client using that role, with no client secret generated yet, shown under the app's earlier name](images/deploy/api-client.png)

Generate the client secret when the person who will connect is ready to enter it, and give it
to them directly. The app hands it to jamf-cli, which stores it in the keychain.

## 2. Upload the packages

Download both installers. Both are signed with a Developer ID and notarized by Apple.

- `Junco-3.0.0.pkg`, from the Junco release. It installs `Junco.app` to
  `/Applications`, and renames an installed `JamfReports.app` first when that copy passes the signature
  check and nothing is at the new name. The package identifier is
  `com.tonyyo.jamfreports.pkg`.
- `jamf-cli-<version>.pkg`, from the jamf-cli release.

Check each download against the release's checksum file (`SHA256SUMS` for Junco,
`checksums.txt` for jamf-cli):

```bash
shasum -a 256 Junco-3.0.0.pkg
```

In Jamf Pro, go to **Settings › Computer management › Packages**, choose **New**, and upload
each package. The package's SHA-256 hash in Jamf Pro should match the release's checksum file.

![The 2.12.0 package in Jamf Pro with its SHA-256 hash, under the app's earlier name](images/deploy/package.png)

## 3. Install them with a policy

1. Go to **Computers › Policies** and choose **New**.
2. **General:** name it, for example `Install Junco`. Choose a trigger: **Recurring
   Check-in** with **Once per computer**, or no trigger and make it available in Self Service.
3. **Packages:** add `jamf-cli-<version>.pkg` and `Junco-3.0.0.pkg`, both with the
   **Install** action.
4. **Scope:** the Macs of the people who build reports.
5. **Self Service** (optional): turn it on, and give it a display name such as
   `Junco`.
6. Save.

The Junco package does not replace a newer version that is already installed: the policy
reports success and the newer app stays.

![A policy's Packages payload installing jamf-cli and then the app's 2.12.0 package, under the earlier name](images/deploy/policy-packages.png)

## 4. Set the app's settings (optional)

A configuration profile can set the app's per-user settings: where workspaces live, the
daily update check, the AI policy, and jamf-cli auto-update.

1. Go to **Computers › Configuration Profiles** and choose **New**.
2. Choose the **Level**:
   - **User Level** reaches only accounts that are MDM-enabled, such as one created during
     enrollment. A plain local account gets nothing.
   - **Computer Level** gives every account on the Mac the same values. Use it when the
     people who run reports have plain local accounts.
3. Add the **Application & Custom Settings** payload and choose **Upload**.
4. Set **Preference Domain** to `com.tonyyo.jamfreports`.
5. Upload a `.plist` from
   [`application_management/`](https://github.com/tonyyo11/jamf-reports-community/tree/main/application_management),
   or your own with the keys you want. For example, `jamf-reports-disable-update-check.plist`
   turns the update check off; the profile below sets three keys.
6. Scope it like the policy, and save.

Every key, its default and what it does is on
[Managed Preferences](https://github.com/tonyyo11/jamf-reports-community/wiki/14-Managed-Preferences).
A managed value shows in the app as "Set by your organization's configuration profile".

![A configuration profile's Application & Custom Settings payload for com.tonyyo.jamfreports, with an uploaded plist](images/deploy/profile-settings.png)

## 5. Pre-approve the background item (optional)

Scheduled runs use one background item inside the app. The first time someone turns on
automation, macOS shows a "Background Items Added" notification, and the item can be turned
off in **System Settings › General › Login Items & Extensions**. To approve it ahead of time
and keep it on, deploy a Managed Login Items rule (macOS 13 or later):

1. Go to **Computers › Configuration Profiles** and choose **New**. Leave **Level** at
   **Computer Level**.
2. Add the **Managed Login Items** payload and turn on **Include** for **Managed Login Item
   rules**.
3. Set **Rule type** to **Label**, **Rule value** to
   `com.github.tonyyo11.jamf-reports-community.tick`, and **Team identifier** to `HH6NWGU4G8`,
   the Developer ID the app is signed with. The label approves only this one item, and the Team
   identifier stops a look-alike item with the same label from being approved. Add a comment if
   you like.
4. Scope it to the same Macs as the policy, and save.

![The Managed Login Items payload with a rule for the app's background item](images/deploy/managed-login-items.png)

Do not use a label rule without the Team identifier: it would also approve any other item that
uses the same label.

The same rule is in
[`jamf-reports-background-item.mobileconfig`](https://github.com/tonyyo11/jamf-reports-community/blob/main/application_management/jamf-reports-background-item.mobileconfig),
for **Upload** in Jamf Pro or for another MDM.

The background item is registered only while something is scheduled. With managed automation
off and no schedules, the app registers nothing.

The background item is a per-user launch agent, so it runs only while someone is logged in to
that Mac. A Mac at the login window runs no schedule and reports nothing. Turn on
`notify.heartbeat: true` (daily heartbeat card) and alert in the receiver when a day's card is
missing. If you run your own agent that calls
`/Applications/Junco.app/Contents/MacOS/Junco --tick`, make it a per-user
LaunchAgent, not a LaunchDaemon.

A Jamf policy script runs as root, and the `junco` command (`jamf-reports`, its name before 3.0,
works until 4.0) refuses root (exit 1, except `--help` and `--version`). Run it as the logged-in
user, by the program's full path, since a Mac that got only the package may have no `junco`
command: `launchctl asuser <uid> sudo -H -u <user>
/Applications/Junco.app/Contents/MacOS/Junco …`.

## 6. First launch on each Mac

Each person does this once:

1. Open the app from `/Applications`, where the file is `Junco.app`, or from Self Service.
2. Choose how to connect:
   - **Connect with Jamf Account** for the Platform API,
   - **Connect a Jamf Pro server** for an API client,
   - **Connect Jamf School**,
   - or **Try the demo first**.
3. Enter the credential from step 1. jamf-cli saves it in that person's login keychain; the
   app never stores a secret.
4. The app checks the connection, collects a first snapshot and builds a first report.

[App Onboarding](https://github.com/tonyyo11/jamf-reports-community/wiki/02-App-Onboarding)
covers each screen.

## Verify

On a Mac the policy ran on:

```bash
ls -d /Applications/Junco.app
```

```bash
jamf-cli --version
```

```bash
cat "/Library/Managed Preferences/com.tonyyo.jamfreports.plist"
```

```bash
sudo sfltool dumpbtm | grep -A6 "jamf-reports-community.tick"
```

The first command shows the app is installed and the second that jamf-cli is 1.29.0 or
later. The third shows the values a computer-level profile sets; for a user-level profile, use
`/Library/Managed Preferences/<username>/com.tonyyo.jamfreports.plist`. `defaults read
com.tonyyo.jamfreports` does not show them. The fourth, once automation is on, shows the
background item with `Flags: [ managed ]` and `Disposition: [enabled, allowed, …]` when the
Managed Login Items profile has arrived.

In the app:

- **Data Sources › Connection health** shows whether the credential works.
- **Run History** lists each collect and scheduled run.
- **Health Audit › Config Doctor** reports configuration problems.
- When automation is on and the background item is off, the app shows **Background item
  disabled** with an **Open Login Items** button.

**On a shared Mac, do this before you deploy the script below.** Run in an
administrator's account, `check` can remove the link at the old app name, as opening Junco
there does, and other accounts' scheduled runs may still use that link. The app does not
see every such account, for example one that keeps its workspaces in a folder of its own,
and that account's scheduled runs then stop. First open Junco in each account with
scheduled runs, starting with any account of that kind
([Upgrading to 3.0](https://github.com/tonyyo11/jamf-reports-community/wiki/16-Upgrading-to-3.0#before-you-upgrade)),
and check that each one's background item has moved: the `defaults read` of
`tickerRecordPath` under [Updating](#updating).

To find Macs whose scheduled runs have stopped, run this from a management script as the signed-in
user (the command refuses to run as root, and the background item is per user), and look for the
finding `automation.background_item`:

```bash
/Applications/Junco.app/Contents/MacOS/Junco check --profile <profile> --json
```

The finding's `severity` is `warn` and it does not change the exit status. Its `reason` says which
of these it is:

| `reason` | What it means | Act on it |
|---|---|---|
| `not_starting` | The item is on but has not run | Yes: restart the Mac, then open Junco |
| `not_allowed` | It is off under Login Items | Yes: turn Junco on there, or deploy the Login Items profile |
| `not_registered` | It is not set up | Yes: open Junco in that account |
| `record_unreadable` | The record of the last background run cannot be read | Look at the file; runs may be fine |
| `record_not_writable` | A file of that record cannot be written | Look at the file named; runs are not recorded |
| `schedules_unreadable` | `schedules.json` cannot be read | Look at the file; hand-built schedules do not run |
| `login_items_no_answer` | Login Items did not answer | Run the check again later |

Run the check on a schedule, and act when two runs at least fifteen minutes apart both report the
same reason. A run in the first minutes after a Mac starts or wakes can report before the first
scheduled wake, and for ten minutes after the background item is first set up a stuck one is not
reported. A script that still runs the app's own path under the old name makes the next command set
the item up again.

## Updating

- **Junco:** upload the new `.pkg`, replace it in the policy, and flush the policy's
  logs, or use a separate update policy. While the app is open it checks GitHub once a day and
  shows a notice when a newer release is out; nothing is downloaded. Turn this off with
  `checkForAppUpdates`.
- **jamf-cli:** upload the new `.pkg` the same way. Or set `autoUpdateJamfCLI` to `true`, so
  the app installs jamf-cli updates at launch.

Each person's workspaces, history and credentials are kept across updates.

**Stop installing 2.12.0 when you deploy 3.0.** Installing `JamfReports-2.12.0.pkg` on a Mac
that has 3.0 is not refused. It brings the old app back beside `Junco.app`, and the package
receipt then says 2.12.0. Installing a 3.0 package again removes the old app, unless the old app
may be running, either copy fails the signature check or no link can be left, and a copy you put
back on purpose goes too. Retire or re-scope the policy, patch title or
anything else that still installs 2.12.0, before or together with the 3.0 deployment.

**A Mac where the install left no link.** First look: `ls -l /Applications/JamfReports.app` ends with
`-> Junco.app` when the link is there. If it is not, and the installer log says
`junco-rename: no link left, moved back to /Applications/JamfReports.app`, the old app is where it
was and its scheduled runs go on; both apps are installed, and the next 3.0 package install tries
again. If the line ends `left in` and a path, the old app did not go back: move away anything at
the old name that is not a link to `Junco.app`, install the
package again before you restart the Mac, then check that `/Applications/JamfReports.app` is a link
that leads to `Junco.app`. The install can succeed without
making the link. If it is not there, or the Mac has already been restarted, open `Junco.app` and
then restart the Mac. Opening `Junco.app` alone is not always enough.

**A Mac that has both apps.** A 2.12.0 reinstall leaves both, and so does dragging `Junco.app`
in beside the old app. A 3.0 package installed on such a Mac removes the old copy and leaves a
link at the old name. It leaves the old copy when that copy or `Junco.app` fails the signature
check, or when the old app may be running: quit it, let any run finish, and install the package
again. When it cannot leave the link, it does not delete the old copy either: the copy goes back to
its name unless something else has taken it. The installer log (`/var/log/install.log`) says why,
on a line beginning `junco-rename:`.
With an old
copy still installed, either copy can start the scheduled runs, and both can, so one workspace can
get two runs (seen on macOS 26). Removing the old copy ends that. To find these Macs, use an extension attribute like this
one. After a normal upgrade the old name is only a link, so it reports `none`:

```zsh
#!/bin/zsh
app=/Applications/JamfReports.app
if [[ -d $app && ! -L $app ]]; then echo "<result>old copy</result>"
else echo "<result>none</result>"; fi
```

**Leave the link until each account has opened Junco once.** Do not remove
`/Applications/JamfReports.app` by hand or from a script before then: scheduled runs stop, and
nothing says so until Junco is opened. Open it, then restart the Mac.

**Removing the old copy stops scheduled runs unless a link is left at the old name.** The script
below leaves one, and scheduled runs then go on from `Junco.app`, before and after a restart, with
nobody opening it. Without the link they stop: the scheduled start fails, and a restart alone does
not bring them back. Each person then opens `Junco.app` and restarts the Mac (seen on macOS 26).

The app removes the link when an administrator who has had scheduled runs set up opens it, or
runs a `junco` or `jamf-reports` command other than `verify`, help and `--version` from the new path. Either
one moves only that account's background item. So it keeps the link where another account
has used the app (its home holds a `Jamf-Reports` folder), where a home folder cannot be looked
into, or where a configuration profile sets the workspace folder and there is a second account. An
account left over from someone who has gone counts too.

It also keeps the link while that account still uses the old name: a file in its
`~/Library/LaunchAgents` that names `JamfReports.app` (a schedule file from before 2.8, which Config
Doctor lists, or a job you wrote), a file there that cannot be read, or a
`/usr/local/bin/jamf-reports` that still points into `JamfReports.app`. Once none of those is left,
opening the app, or such a command, removes the link. The app reads only that command link's own text, and does not see
a job or script kept anywhere else. It does not read a `junco` link either: one made by hand
into `JamfReports.app` stops working when the old name goes, and **Install command-line tool**
points it at the app again. Before you open 3.0 or run a command from it, change `JamfReports.app` to `Junco.app` in a
link, job or script of your own, keep the rest of the path, and check that the new path is there.

Before you remove the link, check each account that had scheduled runs. In that account, quit
`Junco.app` if it is open, open it again, and then run:

```zsh
defaults read com.tonyyo.jamfreports tickerRecordPath
```

It prints `/Applications/Junco.app` once that account's background item has moved. Anything else,
an error included, means it has not: the move waits while a run is under way, while the item is
switched off in Login Items, or when the registration fails, and is tried again the next time the
app opens. Once every such account prints that path, check that nothing else names the old one. In
each of those accounts the first command prints nothing, and no line from the loop shows
`JamfReports.app`. The loop prints where each link on the way from the command points, a link on a
folder in the path included, since a link of your own in between hides the old name from one
`readlink`:

```zsh
grep -rl 'JamfReports\.app' ~/Library/LaunchAgents
for p in /usr/local/bin/jamf-reports /usr/local/bin/junco; do
  n=0
  while (( n++ < 40 )); do
    p=/${(j:/:)${(s:/:)p}}
    q= link=
    for c in ${(s:/:)p}; do
      q+=/$c
      if [[ -L $q ]]; then link=$q; break; fi
    done
    [[ -n $link ]] || break
    t=$(/usr/bin/readlink $link); echo $t
    rest=${p#$link}
    [[ $t == /* ]] && p=$t$rest || p=${link:h}/$t$rest
  done
done
```

A line that names `JamfReports.app` means the command still goes through the old name and stops
working once the link is removed. In a link of your own that leads there, change `JamfReports.app`
to `Junco.app`, keep the rest of the path, and check that the new path is there. Or install the
command again from **Settings**: it points `junco` and `jamf-reports` in `/usr/local/bin`
straight at the app, or, where your account cannot write there, shows the `sudo` commands that do. It never changes a link
of your own that has another name or sits in another folder, or a job or script. It handles
each name on its own, so one can be left as it was: check both afterwards with
`ls -l /usr/local/bin/junco /usr/local/bin/jamf-reports`.

A file the first command lists may run at times the app's schedule does not: add the runs you still
want to the app, or decide to drop them, before you delete it. Then an administrator may remove the
link:

```zsh
app=/Applications/JamfReports.app
if [[ -L $app && $(/usr/bin/readlink $app) == Junco.app ]]; then /bin/rm $app; fi
```

The app does not see an account that keeps its workspaces in a folder of its own choosing (from
Settings, `JRC_WORKSPACES_ROOT` or a configuration profile scoped to that user alone), that has
moved or deleted its `Jamf-Reports` folder, or whose home is outside `/Users`. There the link goes,
and that account's scheduled runs stop: the next scheduled start fails. Open `Junco.app` in that
account, then restart the Mac.

A 3.0 package removes a leftover old copy at its next install, unless the old app may be running,
a copy fails its signature check or no link can be left, so this script is for Macs that get no new
package. To remove the old copy, run this from a policy scoped to the Macs that had it, such as a static
group of those that reported `old copy`, not to every Mac. It acts only where `Junco.app` is
installed as a folder and passes its signature check, and it makes the link wherever nothing is at
the old name:

```zsh
#!/bin/zsh
app=/Applications/JamfReports.app
new=/Applications/Junco.app
[[ -d $new && ! -L $new ]] || exit 0
ours='identifier "com.tonyyo.jamfreports" and anchor apple generic and certificate leaf[subject.OU] = "HH6NWGU4G8"'
if ! /usr/bin/codesign --verify --deep --strict -R="$ours" "$new"; then
  echo "Junco.app failed its signature check; nothing was removed"
  exit 1
fi
if [[ -d $app && ! -L $app ]]; then rm -rf "$app" || exit 1; fi
if [[ ! -e $app && ! -L $app ]]; then ln -s Junco.app "$app"; fi
```

If the signature check, the removal or the link fails, the policy shows as failed. A failed check
removes nothing: install 3.0 again, then run it. After another failure, run it again. A static group keeps
the Mac in scope for that, where a smart group on this attribute drops it once the folder is gone.
A second run tries the link again.
Scheduled runs go on again if the Mac has not restarted since the old copy went; after a restart,
each person opens `Junco.app`, then restarts the Mac (seen on macOS 26).

Where `Junco.app` is not installed yet, the script does nothing and the policy still reports
success: run it on Macs that already have `Junco.app`, or run it again after the install.

Do not run the `ln` line on its own where the old name is still there: it then puts a link inside
the app.

If someone installed the command-line tool and `/usr/local/bin/jamf-reports` still points into
`JamfReports.app`, it works only through that link: have them install it again from **Settings**,
then check both names with the `ls -l` line above.

## Removing it

1. In the app, turn managed automation off and delete any schedules (**Automation**), so the
   background item is unregistered.
2. Remove the app. The second path is the old name: a link, or a copy from before 3.0.

```bash
sudo rm -rf /Applications/Junco.app /Applications/JamfReports.app
```

```bash
sudo pkgutil --forget com.tonyyo.jamfreports.pkg
```

jamf-cli's package receipt is `com.jamf.concepts.jamf-cli`; leave jamf-cli installed if other
tools use it.

3. Remove the command links, `junco` and `jamf-reports`, where someone installed the
   command-line tool from Settings or a package added them. Check each first:
   `ls -l /usr/local/bin/junco /usr/local/bin/jamf-reports` should show it pointing into
   `Junco.app`, or into `JamfReports.app` for a copy from before 3.0. Run the line for each name
   that does.

```bash
sudo rm /usr/local/bin/junco
```

```bash
sudo rm /usr/local/bin/jamf-reports
```

4. Per person, only if their data should go too:
   - Workspaces: `~/Jamf-Reports`, or the folder `workspacesRootPath` names.
   - App state: `~/Library/Application Support/JamfReports`.
   - Logs and diagnostic bundles: `~/Library/Logs/JamfReports`.
   - jamf-cli profiles and their keychain items: `jamf-cli config remove-profile <name>`.

## Support

- Bugs and questions:
  [GitHub Issues](https://github.com/tonyyo11/jamf-reports-community/issues). The bug form asks
  for the app and jamf-cli versions.
- How-to and ideas:
  [Discussions](https://github.com/tonyyo11/jamf-reports-community/discussions).
- Attach a diagnostic bundle (**Settings › Generate diagnostic bundle now**). It removes the
  credentials and device details the app recognizes. Read it before you post it; see
  [Diagnostics & Troubleshooting](https://github.com/tonyyo11/jamf-reports-community/wiki/09-Diagnostics-and-Troubleshooting).
- Security problems: report them privately, as
  [SECURITY.md](https://github.com/tonyyo11/jamf-reports-community/blob/main/SECURITY.md)
  describes.

Junco is a community project, not a Jamf product. Jamf Support does not support it.
