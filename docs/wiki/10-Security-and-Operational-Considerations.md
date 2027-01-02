# Security & Operational Considerations

This page covers secure workspace management, automation integrity, and audit trail
practices for fleet reporting in regulated environments.

## Cloud Sync and Shared Workspaces

Two layouts are supported, and they answer different questions. Pick the
narrower one that does what you need.

| You want | Layout | What syncs |
|---|---|---|
| Teammates to **read the reports** | Publish | Finished workbooks and HTML only |
| Several Macs to **run the reporting** | Shared workspace | Everything, including raw device data |

### Publish: share the reports, keep the workspace local

The narrowest option. Keep the workspace on local disk and point only the
generated reports at the shared folder:

```yaml
output:
  allow_absolute_paths: true    # required for any path outside the workspace
  output_dir: "~/Library/CloudStorage/OneDrive-Contoso/Team/Junco"
```

Raw snapshots, run logs, backups, and `config.yaml` stay local, where their
permissions and single-writer assumptions still hold. Config Doctor confirms this
with a green **"Reports publish to …"** row.

`~` is expanded; a folder the app will not use is named in the run log and
reports go to `Generated Reports` in the workspace.

A symbolic link at the default `Generated Reports` or `archive` folder, such as one another
Mac planted on a shared folder, is refused: the app logs one warning naming the folder and
writes nothing through the link. When the report folder cannot be used at all, the run stops
with an error that names the profile instead of writing somewhere else, and an archive
folder that is refused skips archiving old runs, with one warning.

The Reports screen lists the folder the reports go to, and Reveal in Finder, Open and
Quick Look work there for that profile. Nothing else outside the workspace is opened, and a
system or credentials folder typed as `output_dir` is never used, so it is never opened
either.

`~/Library` is otherwise off-limits to output paths, but `~/Library/CloudStorage`
is deliberately carved out — that is where macOS mounts every modern sync
provider, and it holds user data rather than application state.

### Shared workspace: several Macs, one history

Choose the folder in **Settings → Workspace location**. Every profile, snapshot,
report and trend then lives there, and any Mac pointed at it contributes to one
pooled history rather than keeping a private copy.

That path is per-Mac and is stored in this Mac's preferences, not in
`config.yaml` — a sync provider mounts the same team folder under each user's
home, so `/Users/alice/Library/CloudStorage/…` on one machine is
`/Users/bob/…` on the next. What every machine must agree on lives in the
workspace's own config:

```yaml
shared_workspace:
  enabled: true                  # omit to decide from the folder itself
  claim_ttl_minutes: 45          # how long a run's claim stays valid
  min_collect_interval_hours: 12 # 0 disables the freshness check
```

Coordination turns itself on when the workspace is on a synced volume. Two
guards then run:

- **Freshness.** A scheduled collect stands down when another Mac collected
  inside `min_collect_interval_hours`, naming which one and when. A collect
  you start in the app (such as **Refresh all** or **Collect now**) goes ahead anyway — an explicit request
  wins.
- **Claims.** Each run publishes a short lease at
  `automation/.workspace-claim.json` naming the host, the operation and an
  expiry, so a second machine can see one is already working. A machine that
  sleeps or shuts down mid-run leaves its claim behind; expiry is what lets the
  next run take over rather than waiting forever.

Each Mac also records its own last run under `automation/hosts/<host-id>.json`
— one file per machine, never a shared one, so this state cannot itself produce
conflict copies.

**The claim is advisory, not a lock.** Sync is eventual, so two machines
starting within seconds of each other can both proceed. Snapshots are
written under names that carry the time and read back in filename order, never by
modification date, so you usually get two collects where you wanted one. The time is the
Mac's local time: two Macs that save the same source at the same local time, to the second,
write the same name, and one file can replace the other.

**Coordination covers every product of the environment.** The once-a-day guard and the claim run
before any product, so when a collect stands down for another Mac, or a full, unforced command or
**Run now** skips because today's summary is already written, Jamf Pro, Jamf School and Jamf
Protect all stand down together and the run log says so. Protect has no claim or cadence of its
own. The one exception: a Jamf Pro or Jamf School collect that fails as a whole (for example
rejected credentials) still lets Protect run, since it has its own login.

**Every Mac must reach Jamf the same way under the same profile name.** A
workspace is named for its Jamf Pro or Jamf School profile, and every command runs
as the profile the workspace folder is named for (`jamf_cli.profile` in
`config.yaml` never chooses one). With a `profiles:` block the workspace also names
a Platform API, a Jamf Protect and a Jamf Security Cloud profile. Each Mac looks
those names up in its own jamf-cli
configuration and credential store (the keychain, or the files its profile points to),
which never sync. Give every Mac a jamf-cli
profile of the same name that reaches the same Jamf Pro instance the same way:
all direct, or all through the Jamf Platform API with the same environment
ID. If one Mac's profile points elsewhere, its collects either write another
instance's data into the shared history or fail where the others succeed, and
each screen shows whichever Mac collected last. Compare `jamf-cli config list`
on each Mac when you add it.

### Adding another Mac

Once one Mac has its workspace in the shared folder, do this on each Mac that joins it:

1. Install the same app version the other Macs run.
2. Install `jamf-cli` and create a profile with the same name as the workspace folder (and,
   with a `profiles:` block, the Platform API and Jamf Protect profiles it names),
   reaching the same instance the same way (above), with this Mac's own credential (see
   [Multi-Tenant and Team Access](#multi-tenant-and-team-access)). Give its API client the
   same privileges as the others. Failure counts live in the workspace, so a privilege one
   Mac lacks shows up as a failing source on every Mac. On a Mac that reads a shared workspaces
   folder, keep only the jamf-cli logins whose data everyone with access to that folder may see.
3. Sync the team folder and keep it downloaded (OneDrive's **Always Keep on This Device**,
   or your provider's equivalent). A file that exists only in the cloud is fetched the first
   time the app reads it, which slows Trends and report generation and fails offline.
4. Make sure `config.yaml` holds no absolute path that only exists on the first Mac, such as
   `/Users/alice/…` in `data_dir`, `output_dir` or an archive folder. Use a path relative to
   the workspace, or start it with `~/`.
5. Launch the app. When jamf-cli already has a profile, first launch opens **jamf-cli is
   already set up**. Under **Already have a workspace folder?**, click **Choose workspace
   folder…** and pick the folder that contains the profile folders, not a profile folder
   itself, then confirm the shared-folder notice. Skip **Initialize & run first
   collection**: the workspace already exists. On a Mac that already uses the app,
   **Settings → Workspace location** does the same.
6. Leave automation off. One Mac should run the schedules; see
   [Several Macs, one workspace](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation#several-macs-one-workspace).
7. Open **Health Audit → Config**. It should list the other Macs and raise no version or clock
   warning.

If first launch shows the Welcome chooser (**Connect with Jamf Account**, **Try the demo first**)
instead, the app found no jamf-cli profile. Fix jamf-cli rather than running onboarding,
which creates a separate, empty workspace under `~/Jamf-Reports`.

### What a shared workspace still costs you

**Everyone with folder access can read the fleet's PII.** `jamf-cli-data/`
snapshots and `automation/logs/` hold device serials, hostnames, usernames, real
names, email addresses, job titles, phone numbers and rooms in the clear, and
`config.yaml` holds any webhook URL you have configured. The app writes them
`0600` inside `0700` directories, but POSIX
permissions are enforced by the local kernel — a sync provider does not
replicate them. Whoever can open the SharePoint site can read the files, the
server-side search index can surface their contents, and a Windows client has no
POSIX permission model at all. `.metadata_never_index` suppresses local
Spotlight only; it does nothing server-side.

This is the one thing coordination does not solve. The app asks you to confirm
it when you choose the folder, and Config Doctor repeats it on every shared
workspace — but the decision is yours to make and to justify. In a regulated environment, decide deliberately who the
folder is shared with, and get it reviewed before the first collect. If the
audience for the reports is wider than the audience for device-level inventory,
use the publish layout instead — or both: a private shared workspace plus an
`output_dir` pointing at a wider folder.

**Backups are pruned per-machine.** Each scheduled backup records the Mac that
made it, and each machine prunes only its own — an unscoped prune would spend
one machine's retention budget on everyone's backups. Backups made before this
version carry no ownership record and are never auto-removed, so clear those out
once by hand.

**Jamf Pro backups can hold secrets, so on shared storage your policy decides too.** A
`pro backup` export includes LDAP, SMTP and API-client configuration and scripts with embedded
values, and from jamf-cli 1.40 the action log, with names. On a shared workspace the Jamf Pro part of a backup needs the same decision as the
Protect part: turn on **Back up Jamf Pro in this folder** on the Backups screen, or set
`backup.pro_on_synced_storage: true`. Each Mac confirms a `true` once (the Backups switch or
Config Doctor) before it applies there, and turning it off applies at once. Leave the key out
to be asked: on a Mac where a backup schedule that covers this workspace has succeeded, and
`backups/` still holds a scheduled or command-line backup that this Mac made with its Jamf Pro
part, the next three scheduled or command-line backups that write files there still run, with a Needs attention
item, then Jamf Pro is skipped until you choose. Each Mac counts its own, a `junco backup` you type
(`jamf-reports`, its name before 3.0, works until 4.0)
counts too, **New Backup** does not, and a run stopped hard after it was counted keeps its count.
A run that writes no file gets its turn back if the app can list the run's
folder in full. It keeps its count if another backup was counted meanwhile or the
count cannot be read or saved; its log then says so. Elsewhere, including a
workspace backed up here only by the command, Jamf Pro waits for your choice from the first run.
 Once this Mac has seen a value, deleting it later
does not restart those runs. A skip logs one `[warn]` line naming the setting and the backup
folder records it in its manifest (`products.pro.state: skipped`); a run with no Jamf Protect
part to keep writes no backup folder at all. The run reads as Partial
when nobody has chosen yet or a `true` waits for this Mac's confirmation; an explicit `false`
is your decision and the run is not Partial. A value that is not `true` or `false`, a
`config.yaml` that does not decode on shared storage (also when `shared_workspace.enabled: true`
is the only sign of the share), or a workspace this Mac pinned as shared (even if the file now
says it is not) all keep Jamf Pro off the shared folder. Local storage needs no key.

**Jamf Protect backups hold credentials, so on shared storage your policy decides.** When a
Jamf Pro workspace has Protect connected (a Jamf School workspace with Protect backs up
Protect alone), each backup also holds a `protect/` folder from
`jamf-cli protect backup`. jamf-cli writes the documents that can carry a third-party
credential (HTTP action configs' request headers, data forwarding settings) with mode 0600,
and the app keeps that mode. On a shared workspace (a sync provider, a network volume, a sync
tool's folder, or `shared_workspace.enabled: true`) those files would reach every Mac and
account that can read the folder, so by default the backup skips Protect there. Many
organizations require that kind of storage (it is covered by their DLP, EDR, backups and
sharing audits), so the choice is yours: if your storage and access policy allows it, turn on
**Back up Jamf Protect in this folder** on the Backups screen, or set
`protect.backup_on_synced_storage: true`. Because every Mac sharing the folder can write
`config.yaml`, each Mac confirms the setting once (the Backups switch or Config Doctor) before
it applies there. Turning it off, on any Mac, applies at once; turning it on again needs that
confirm. A backup that does include Protect on such storage logs one line saying where and that
the setting allowed it. The backup also skips
Protect when `protect.profile` changed in the shared `config.yaml` and has not been confirmed
on this Mac. Either way the run logs one `[warn]` line saying why and the Jamf Pro backup is
unaffected. If Protect fails or comes back partial, the Jamf Pro
backup stands, Run History shows the run as Partial, `protect/_failures.yaml` lists the
resources that failed, and that backup is kept from automatic pruning until a later backup's
Protect part completes. Protect is backed up even when the Jamf Pro backup fails: the folder
then holds only Protect, the run still reads as failed, and the Backups screen marks it and
offers no diff for it. Of the scheduled backups that hold only Protect, the clean-up keeps the
newest 10; once there are 10 Jamf Pro backups, one that is older than all of these goes too, unless
it still waits for a later backup with a complete Protect part. After you turn Protect off, a
backup without a Jamf Pro part is removed once 10 newer Jamf Pro backups are kept, unless it still
waits for a later backup with a complete Protect part. Those still waiting, at most 10, stay until
you delete them. If no Jamf Pro backups run either, nothing more is removed and up to 10 stay. The
ones left can hold credentials. That removal is for a backup folder that holds only `protect/`,
`manifest.json` and files whose names start with a dot. One without a Jamf Pro part that holds
anything else takes none of those places and is not removed. Once it no longer waits (a later
backup's Protect part completed, or more than 10 are waiting), each clean-up logs
`[warn] backup <folder>: manifest says the Jamf Pro part failed or was skipped but the folder holds Jamf Pro files — kept`,
whatever the extra item is. Take the item out, and the folder is treated like the others, or delete
the folder. A Jamf School
backup also holds only Protect, but it is not counted with those: it takes one of the 10
places a Jamf Pro backup takes. So after a workspace moves from Jamf Pro to Jamf School, each School
backup can push out the oldest of the 10, and after 10 with a complete Protect part no older
scheduled Jamf Pro backup is left, nor an older one whose Jamf Pro part failed or was skipped. Move
any you want to keep out of `backups/`.
The app never runs
`jamf-cli protect restore`.

Clean-up does not remove the newest scheduled backup with a complete Jamf Pro export, or the
newest with a complete Jamf Protect export; either is kept beside the ten when it is older than
them. A part counts as complete when it succeeded and enough files are still there: for Jamf Pro,
at least as many files in the whole backup, Jamf Protect's included, as the backup recorded in
all, with at least one of them outside the Jamf Protect folder and with a name that does not start
with `_`; for Jamf Protect, at least as many exported objects in its own folder as were recorded
for that part. Clean-up counts files and does not check which ones are there. An empty Jamf
Protect export does not count.
Clean-up also keeps a backup it cannot judge (one an earlier
version made without a Jamf Protect part, or one with fewer files than it counted) while no
complete Jamf Pro backup is newer. There are never more of those than the Mac had before the
upgrade, plus any that were damaged or came out with no files since, and once a complete backup
is made the older ones age out. The
Jamf Pro rules end once the ten newest all record no Jamf Pro, so after a move to Jamf School the
old Jamf Pro backups age out ten School backups later. A backup whose files have not all arrived
yet, as in a folder still syncing, is not removed while it may be the newest complete one. When
the Jamf Pro export is partial (jamf-cli reports it so, or reports success and leaves a list of
what it could not export), the backup's failure card and log name the newest complete Jamf Pro
one, or say that none is known to be complete.

If a backup's record file (`manifest.json`) could not be written, the Backups screen lists it as
**Not finished** and clean-up does not remove it. A backup that is just ending, or still syncing
from another Mac, looks the same, and the files in it may be a whole backup: delete it by hand
only after a newer backup has finished without errors and no backup is running or syncing.

**Config copies.** Before a save or a scaffold drops text from config.yaml, the app copies it to
`config.yaml.bak-<date-time>` beside it (the newest five are kept). The copy holds what the file
holds except web addresses (`http://` and `https://`), the webhook and timestamp authority
addresses among them. After a restore, enter those again: look for `<removed>` and for an empty
`notify.url` or `output.timestamp_authority`. The app's message about the copy names those two
settings only. The copy sits in the same folder, so on a synced workspace it syncs like
config.yaml itself. From 3.0, web addresses are also taken out of older copies in place, once a
day after a collect that finishes. A copy the cleanup could not check, such as a link, a file over
4 MB or one not downloaded to this Mac, keeps its addresses. The run log then has a `[warn]
credential scrub:` line that gives a count but no file names, so look through the
`config.yaml.bak-*` files yourself and delete the ones you do not need.

The same cleanup covers the folders that a workspace merge keeps under `_merged`: `config.yaml`
there, its `config.yaml.bak-*` copies, a `.recovered-<number>` copy of either, and the run logs. It
leaves `config.yaml.broken-*` files and copies under another name, such as `config 2.yaml`, as they
are, so look through those yourself. The `config.yaml` of a workspace in use is not changed. Where a
workspace's folder is a link to a merged one, neither that file nor its `.recovered-` copy is
changed there. Removing an address or a credential does
not cancel it: if someone who should not use it may know it, replace it where it was issued.

When a save, a Replace or a Keep drops a comment or text the app could not read, that text is
kept only in the copy, and web addresses in it are left out of the copy, sometimes without the
screen saying so. Check older config copies before you update: the daily clean-up takes web
addresses out of those too.

**Keep every Mac on the same app version.** Versions before 2.7.0 order
snapshots by modification date and prune backups without checking whose they
are. Config Doctor warns when it sees a peer reporting a different version.

**Clocks matter.** Freshness compares timestamps written by different machines,
so leave "Set date and time automatically" on everywhere. Config Doctor warns when a
peer's timestamps are more than five minutes ahead.

If Macs in different time zones share a workspace, a report made in another time zone than the one
that collected the data can show some Jamf Pro ages a day too low or too high (two at most),
because the data files' names carry no time zone. Reports read the file with the latest time in
its name, so for some hours a collect from a Mac further east can be used in place of a later one
from a Mac further west.

Where a screen or report gives only a day for an enrollment push, a failed enrollment sync, a
server settings change or a Protect alert, it is the day on the Mac that shows the screen or
makes the report, so Macs in different time zones can give different days for the same event.
Times that end in Z are UTC, and so are the days in the HTML report's Mac count history.

**Conflict copies.** When two machines do write the same file at once, providers
keep both as `summary_2026-08-20 2.json` or `computers_… (1).json`. The app
ignores any file whose name is not in canonical form, so no report is ever built
from a duplicate. Config Doctor lists them so you can delete them; if they keep
appearing, raise `min_collect_interval_hours`.

**Per-machine scheduling state is never safe to sync.** The background item is
registered per machine from the app bundle itself — there is no separate file
for it in the workspace to accidentally sync. `~/Library/Application
Support/JamfReports/schedules.json`, which holds hand-built schedules, is also
per machine and must not be synced: launchd-adjacent tooling and the app both
execute whatever a schedule record names without a write-permission check, so
a synced schedules.json turns a cloud-account compromise into arbitrary
scheduled execution on every machine sharing it. Legacy plists imported from a
pre-2.8.0 install stay local too, always — including on a shared workspace,
where only the data moves. Legacy plists the app archives into the workspace
have their webhook URLs scrubbed, precisely because that archive often ends up
on one.

**`jamf_cli.require_manifest` and a shared workspace don't mix well.** If two
Macs happen to write a snapshot with the same filename stamp — the same local
time, to the second — the surviving file after sync may not be the one whose hash was
recorded, leaving a manifest that does not match the file on disk. The workbook, HTML, PDF and
Jamf School reports then stop. A collect that saves a newer snapshot of that kind lets them run
again. An ordinary collect waits until that source is due; **Refresh all** or
`junco collect --profile <name> --force` does not. If the source is turned off in Data Sources,
turn it on first. If a collect does not clear it, look into the failed check, then move the folder
that failed out of the data folder; the message in the run log, in the Generate sheet's log and on
the command line names the folders, five at most. The snapshots saved in that folder move with it,
and the app does not read them there. Leave `require_manifest` off on a shared workspace.

**A scheduled run needs the folder mounted to start at all.** If the shared
folder isn't mounted when the background item's tick fires, the run can't
reach its workspace and nothing is written — no log line, no entry in Run
History. The Automation Health overdue check is what surfaces this: the
schedule simply looks like it stopped firing.

**`retention.snapshot_keep_count` counts files, not days per Mac.** The count
floor keeps the newest N snapshot files in a kind's folder regardless of which
Mac wrote them. With N Macs collecting daily into the same shared folder, that
floor protects roughly `keep_count / N` days of any one machine's history.

**Backup diffs: the Raw view is unredacted.** The Summary, and what **Copy** takes
from either view, hide the common forms of passwords, keys and tokens. This is best
effort: read a copy before you share it. The Raw view shows the full payload as
jamf-cli returned it, and text you select there is copied as it is.

### Check it

**Health Audit → Config** reports the whole picture for the active profile: which
layout is in effect, whether the workspace folder is reachable and writable,
which other Macs write there and when each last collected, whether their clocks
and app versions agree, any live or stale claim, and every conflict copy it can
see — each with what to do about it.

## Configuration Integrity

**A shared `config.yaml` can be edited by any Mac that can write the folder, so each Mac
pins what matters.** On a shared workspace (a sync-provider or `/Volumes` folder, or
`shared_workspace.enabled: true`), every Mac reads the same `config.yaml`, and several things in
it decide where data goes or what runs: the report, archive, data and chart-history folders with
`output.allow_absolute_paths`, the retention switch, `retention.mode` (archive or delete) and
`retention.archive_dir`, the Jamf Protect, Platform API and Jamf Security Cloud profiles this Mac
collects from (`protect.profile`, `profiles.platform`, `profiles.security_cloud`), the
`notify.detail` level, the `notify.heartbeat` switch, the `notify.url` webhook, the
`html.history_file` and `branding.logo_path` files, the `output.timestamp_authority` address, and
the two backup-on-synced-storage choices (`protect.backup_on_synced_storage`,
`backup.pro_on_synced_storage`), `jamf_cli.keep_account_names`, and the two source lists
`jamf_cli.collect_skip` and `jamf_cli.collect_opt_in`, and the `output.file_prefix` that starts every report name, and the workspace's product (Jamf Pro, Jamf School or Jamf Protect only, which `config.yaml` says through its `profiles:` block or `school_cli`). That is every pinned key, 25 in all. Each Mac records the values it was set up with in its own
Application Support folder (for the webhook only the host and port and a SHA-256 of the URL,
never the URL) and compares them with `config.yaml` at the start of every collect and report.
If a value changed, a scheduled run, the background item, an automatic collect in the app or the
`junco` command on that Mac keeps to a safe value for that key: reports go to the
`Generated Reports` folder in the workspace, a changed data or chart-history folder reads as its
default, retention archives and never deletes, a changed Protect, Platform API or Security Cloud profile skips that product, a changed
detail level sends `minimal`, a changed webhook sends nothing, a changed history file or logo
is not used, a changed timestamp authority is not contacted, and a changed backup choice
keeps the safer answer (a change to `false` applies at once, a `true` waits), a changed `jamf_cli.keep_account_names` reads as `false` (account names are not kept), a changed `jamf_cli.collect_skip` keeps the list this Mac confirmed, and a changed `jamf_cli.collect_opt_in` collects only the opt-in sources this Mac confirmed, and a changed `output.file_prefix` leaves report names to follow the file while shared logs and diagnostic bundles keep hiding the prefix this Mac confirmed as well as the new one, and a changed product keeps this Mac on the product it pinned (a Jamf Pro workspace a teammate turns into a Jamf School one stays Jamf Pro here, and Jamf Pro commands are still refused for a login that jamf-cli knows to be Jamf School; a workspace a teammate turns into a Jamf Protect-only one needs two Confirms, the product and the Protect login). The run log gets one
`[warn] shared config changed <key>` line per key, and the run still counts as successful. The
same safe values apply to a collect or report you start yourself in the app, so a changed value
reads as its safe one there too until you confirm it; Config Doctor carries the warning and the
Confirm button. Setting `shared_workspace.enabled: false` in the shared file does not
turn pinning off on a Mac that already pinned, and that setting is itself pinned.

**Treat a share the app cannot detect as shared.** The app recognises a sync provider's folder,
a network volume and the marker files of Syncthing, Nextcloud, ownCloud and Resilio. A folder
other people reach another way, such as File Sharing from this Mac or a sync tool that leaves no
marker, looks local, so nothing is pinned there. Before a second Mac or person writes to it, use
Config Doctor's "Treat as shared…" button, on the row titled "Optional: treat this workspace as shared on this Mac" (or
`junco treat-as-shared --profile <name>`, which lists what would be held and saves only
with `--apply`). If Config Doctor shows that row for a workspace in a synced folder, use the button
before you collect or back up there. It saves this Mac's first pin: `config.yaml` is not changed
and nothing is
confirmed. What it changes on this Mac is listed before you accept it: held values wait for your
Confirm in the app, scheduled runs and the command line; the Jamf Pro backup is held back and the
Jamf Protect backup skipped until you allow them in Backups (where a backup schedule had already
backed the workspace up on this Mac, up to 3 more scheduled or command-line backups run while
`config.yaml` makes no choice); backup pruning deletes only
backups this Mac wrote; account names and purchasing details in snapshots saved before 2.12 are no
longer removed automatically after a collect (Config Doctor's Remove account names still removes
them when you choose it, unless something holds the removal back: see
[What saved snapshots hold](#what-saved-snapshots-hold)). The pin stays until you stop:
Config Doctor's "Stop treating as shared…" button (or `treat-as-shared --undo`, which lists what it
releases and, with `--apply`, removes the pin only when no held value would take effect) shows the
held values that then take effect from `config.yaml`, that backups and pruning treat the folder as
local again
(pruning then deletes the oldest scheduled backups beyond the newest 10, and beyond the newest 10
without a Jamf Pro part, whoever wrote them, except the newest complete Jamf Pro and Jamf Protect
backups and those it cannot judge that no complete one is newer than) and that the next collect can
remove account names and purchasing details from snapshots saved before 2.12 again, those in merged
workspace folders included, when the folders are local, unless something else holds the removal
back (it cannot be undone; to keep those in this workspace, set `jamf_cli.keep_account_names` to
`true` first), and is offered only for a folder the app does not see as shared, since a pin on one
that it does see would come back at the next look. It is also refused while this Mac cannot list the
workspace's folder or the workspaces folder. Each Mac that reaches the folder does this for itself,
and the pin holds that Mac's values; it does not make runs coordinate between Macs (a
`shared_workspace.enabled: true` already in the file does that as well).

The first time a Mac sees a shared workspace it pins what the file holds, but some values
already in the file count as unconfirmed: an absolute folder or file outside the workspace (an
absolute `html.history_file` or `branding.logo_path` included), `retention.mode: delete`, a
`profiles.platform` other than the workspace's own profile, any `profiles.security_cloud`, a
`protect.profile` naming the workspace itself, an `output.timestamp_authority` address, and a
`true` for either backup-on-synced-storage key. Background runs use the safe values for them
until you confirm once. The webhook (with `notify.detail` when it is `full` and `notify.heartbeat` when it is on), a `protect.profile`
other than the workspace's own and a `branding.logo_path` inside the workspace are used from the
first run and listed in Config Doctor as "First-sight values to review on this Mac" until you
confirm them once; the Confirm checks each value against the one shown. If the first time a Mac
sees the workspace is a scheduled run rather than someone using the app or the CLI, the webhook
and a `protect.profile` other than the workspace's own wait for your confirmation like the
others, and the run logs one `[warn]` naming the workspace. The remaining keys are pinned as
found. If the Mac's own pin cannot be read, no key
counts as confirmed: Config Doctor says this Mac cannot read its record, and until you confirm
again each key uses its safe value, except the choice of Jamf Pro, Jamf School or Jamf Protect,
which follows `config.yaml`. The list of skipped sources is different: while this Mac cannot read
its pin, sources you turned off (`jamf_cli.collect_skip`) are collected again and opt-in sources
stay off, until the pin reads. The run log has a `[warn]` line that says "this Mac cannot read its
record of the shared settings it accepted. Every shared setting uses its safe value". Config
Doctor's row titled "This Mac cannot read its record of the shared settings it accepted" says
"the settings a shared file could redirect stay at their safe values on this Mac". **Needs
attention** lists it too. No key is confirmed either when the `config.yaml` itself cannot be read (not valid YAML, not UTF-8, over 4 MB, a link, or a `shared_workspace.enabled` that is neither `true`, `false` nor empty): the workspace then counts as shared until the file reads again. The choice of Jamf Pro, Jamf School or Jamf Protect is then the one this Mac pinned, where it holds a pin it can read. While the file does not load, a collect does not run, and a backup of a Jamf Pro server holds its Jamf Pro part back and reads as Partial. When the file could not be read (not valid YAML, not UTF-8, over 4 MB, a link, missing), Config Doctor shows one row that says why and how to repair it (restore a copy of the file, or use Restore default config in Config), with no Confirm button, and the amber strip says "config.yaml could not be read" instead of asking you to confirm. A file whose own text still reads but fails the full check at one key (a `shared_workspace.enabled` that is neither `true`, `false` nor empty, for one) is named at that key and keeps the usual changed-key rows.

**While a folder cannot be listed.** A Mac can be able to open a folder and still not list what is
in it, for one when a permission is missing. While that is so for the workspaces folder or a
workspace's folder, shared settings that this Mac cannot check use their safe values. Which ones
those are depends on the workspace:

- While the workspaces folder cannot be listed, every workspace's report, archive, data and
  chart-history folders, `output.allow_absolute_paths`, `html.history_file` and
  `branding.logo_path` use their safe values: reports and data go to the workspace's own folders,
  and no old snapshots are cleaned up. The other settings of a workspace that this Mac has a record
  of, or that is marked as shared, are handled as usual. A workspace that this Mac has a record of
  is not held for its own folder alone.
- A workspace that this Mac has no record of, and that neither its `config.yaml` nor its location
  marks as shared, is held when either folder cannot be listed, even if only you use it, since the
  app cannot tell then. Every shared setting other than the webhook's address and heartbeat uses its
  safe value, and nothing is recorded. So the workspace's own folders are used; the Jamf Protect,
  Platform API and Jamf Security Cloud logins that `config.yaml` names are not used; sources you
  turned off (`jamf_cli.collect_skip`) are collected again and opt-in sources stay off; and account
  names are not kept in what is collected meanwhile. The choice of Jamf Pro, Jamf School or Jamf
  Protect follows `config.yaml`. Its webhook cards still go out, with the detail of
  `notify.detail: minimal`. A failed run's card then holds the workspace, the kind of run and the
  status, with no error text, and is that day's one card for that failure: the details do not follow
  once the folder lists again.

Config Doctor and the banner show **The workspace's folder cannot be listed**, and `junco
check` reports it as `shared.folder` and exits `1`. Give your account permission to read both
folders. It ends by itself when the folder lists again, with nothing to confirm for it. A run during
which the permission is lost ends with the folders it checked at its start, and the next one uses
the safe values. When a card about a failed run is not sent because this Mac has not confirmed the
webhook, or cannot check it, the run's log says
`[warn] no card about this is sent for '<profile>': this Mac has not confirmed the webhook in config.yaml, or cannot check it (Config Doctor)`.

While anything waits for a confirmation, an amber strip above every screen says "Shared config
needs confirming on this Mac" and its Review button opens Config Doctor, so reports landing in
`Generated Reports` instead of your own folder are not a silent surprise. Onboarding and
`junco scaffold --out` confirm the keys the file they write sets on that Mac (the report
and data folders), and nothing else. If the app gains a pinned key in an update, a Mac that
pinned before the update pins the new key the first time it sees it (the product included, as it is then).

To accept a change, open Audit, then the Config tab (Config Doctor), read the row of held
settings. It is titled "Shared config changed since this Mac pinned it" where a key did change,
and "Shared settings that this Mac has not confirmed" where keys wait only because this Mac has
no confirmed value for them. It lists each key with its current value and the pinned one, or why there is none. For `output.timestamp_authority` the value is the server's host and port with
a short fingerprint of the address, so read the full address in `config.yaml` before you confirm.
Click Confirm. Confirm re-pins only the values shown, and only while the file still holds
them. Saving the output folders in the Config screen, or the notification settings, on that Mac
also confirms a key, but only one that save actually changed. A local workspace is never pinned.

**`config.yaml` retention settings are honored when synced.** The `retention.mode` setting
(archive or delete) and `retention.snapshot_keep_days` are read from `config.yaml` at collect
time, not stored in the app. A shared workspace pins `retention.enabled` and `retention.mode`
per Mac (above), and with `delete` the limits it deletes by: `snapshot_keep_days`,
`snapshot_keep_count` and `include_summaries`. A peer's change to `delete`, or to one of these
limits while the mode is `delete`, archives on a Mac that has not confirmed it. A Mac that had
accepted `delete`, or found `delete` when it first saw the workspace and has not confirmed it,
archives by the limits it recorded then (by those in `config.yaml` if none were recorded); one
that had accepted `archive` uses the limits in `config.yaml`, a changed one at once. One Confirm
of `retention.mode` in Config Doctor accepts the mode and the limits it shows. Known limit: a
Mac that had confirmed `delete` in 2.12 while retention was off was not shown the limits it now
holds, and the Confirm that turns retention on does not show them either, so read them in
`config.yaml` before you confirm. While a Mac waits for the Confirm, old snapshots collect in
the archive folder (`_archive` in the workspace when none is set), and only that Mac's screens
and run log say so. What was archived meanwhile stays there after the Confirm. If its
`retention.archive_dir` line is refused as mistyped, nothing is cleaned up while it waits. On a
local workspace the file is the only authority. `retention.enabled` is **off by default** — raw
`jamf-cli-data/` snapshots are kept indefinitely until an admin opts in, so this risk only
applies to workspaces that have already turned retention on.

**A peer who can write the shared `config.yaml` steers every Mac.** On a shared workspace
each Mac reads the same file, so whoever can write the folder, or the sync account behind
it, can change the output and archive folders (with `output.allow_absolute_paths`), the
retention mode, and the webhook in `notify.url` for all of them. The app refuses system
and credentials folders as output folders, but a folder it allows is used. Limit write
access to the shared folder to the reporting team, and review changes to `config.yaml`
the way you would review any file that holds a webhook URL. If this matters in your
environment, prefer the publish layout above, where `config.yaml` stays local.

**A mistyped folder line in a shared `config.yaml` reaches every Mac.** Each Mac on 3.0 that uses
the file refuses the line, and a value that Mac confirmed earlier does not stand in for it. A
mistyped `jamf_cli.data_dir` line stops the collects and reports of all of them. Each Mac that posts
failure cards sends its own, and with `notify.detail: full`, the default, the card names the line.
[Upgrading to 3.0](https://github.com/tonyyo11/jamf-reports-community/wiki/16-Upgrading-to-3.0) says what a line for another folder does.

**`jamf_cli.require_manifest` checks snapshots against a recorded checksum. A mismatch can mean tampering, damage or a sync collision.** When set to `true`,
most collected Jamf Pro snapshots get a sibling SHA-256 `manifest.json`, and the workbook, HTML,
PDF and Jamf School reports refuse to run at all if the newest
snapshot in any kind folder fails verification (hash mismatch or a corrupt manifest) —
rather than silently generating a report from it. It does not trigger on
`absent` or `omitted` results, since a snapshot saved without a checksum cannot be
verified afterwards. The check covers most snapshots of a Jamf Pro collect, and none from
Jamf School, Jamf Protect or Jamf Security Cloud. It compares the newest file of each kind only,
not the older files kept for history. Off by default; leave it off on a shared workspace. The
switch is Config › Output › jamf-cli Cache › **Require snapshot manifest**. If a check has
failed, look into it before you turn the switch off, because those reports then run without it.

**jamf-cli's signature is checked before use.** The app runs jamf-cli, and passes it a
client secret during setup, only when the binary carries Jamf's Developer ID signature
(team `483DWKW443`). From 2.9.0 the check asks for a certificate Apple issued to Jamf, so a
binary that merely names Jamf's team in a self-made signature is refused. If Setup says
jamf-cli failed its signature check, reinstall it from Jamf's release package or Homebrew.

**Recommendation:** store `config.yaml` in version control (local git, internal GitHub, etc.)
if your operational security practices require configuration audit trails. Generated reports
themselves do not need version control — only the input config.

## Audit Trail and Log Retention

**Run logs and status files are local and self-pruning.** The app keeps up to 50 per schedule, and 200 in all, of its run
logs in `~/Jamf-Reports/<profile>/automation/logs/` and cleans up older ones automatically. These limits cover the logs it names `<label>.<time>.log`.
The `.out.log` and `.err.log` files that schedules from before 2.8 left there are not counted and
not removed, so the folder can hold more than 200 logs.

**In regulated environments**, collect and ship logs to your SIEM (Splunk, Elastic, etc.)
for a durable audit trail:

```bash
# Example: tail-ship logs to syslog
tail -f ~/Jamf-Reports/<profile>/automation/logs/*.log | nc -q1 siem.example.com 514
```

Logs include timestamps, profile name, command, exit status, and error details. The common forms
of a credential are masked in the log file itself when each line is written, not only when Run
History displays it, so check a sample before you ship logs elsewhere. Logs written before 2.10
were not masked; from 3.0 they are masked in place once a day after a collect that finishes,
keeping each file's date, except a log written in the last six hours, one a run is still writing,
or one an old schedule file still names.

**The unified log hides values.** The app's entries in macOS's unified log (Console.app,
`log show`) show dynamic values such as profile names, paths and hosts as `<private>`. The
bundled logging profile deliberately does not turn private data on; the in-app log viewer and
the redacted export carry the readable text.

**A Jamf Security Cloud login keeps eight fields.** When a Security Cloud login is attached, the
collect keeps only each device's id, external id, risk category, status, connector and
deployment state, last DNS traffic time and OS type. The user, phone number, location, device
name and app data never reach disk.

**A site-limited login says so.** A Jamf Pro user account limited to some sites sees only those
sites through jamf-cli. The app compares what it sees with the server-wide managed count and,
when fewer, warns in the run log, adds a note to the HTML report, every workbook tab and the
Config Doctor, and records the scope per workspace, so a report is never mistaken for the
whole fleet.

## What saved snapshots hold

**New snapshots leave out account names and contact details that no screen or report reads.**
A collect saves what jamf-cli returns as snapshot files in the workspace. Before a snapshot is
saved, these are removed:

- on Macs: local account names, the last-logged-in usernames, the names of FileVault-enabled
  users, and the management account's username
- on Macs and mobile devices: the assigned user's real name, phone, position and room
- on mobile devices: Shared iPad user lists
- the usernames in the device rows of the app status and profile status reports
- the administrator and organization contact fields of an Automated Device Enrollment instance

The script text is also left out of the saved lists of scripts and computer extension attributes,
whatever the account-name setting says. Lists saved by earlier versions keep it until you delete
them: see [Script text in older saved
files](https://github.com/tonyyo11/jamf-reports-community/wiki/16-Upgrading-to-3.0#script-text-in-older-saved-files).

What stays, and why:

- the assigned user's username and email, because Offline Outreach uses them to contact the
  owner of a Mac that has gone quiet
- the username columns of the patch and update failure reports, because the Patch and OS
  Updates screens show them

The copy of a device's server answer kept on disk, which the device page's **Refresh from
server** writes, is reduced the same way; the page itself shows the live answer.

**An organization that wants the names kept sets `jamf_cli.keep_account_names: true`.** On a
shared folder that setting must be confirmed on each Mac in **Health Audit → Config** before it
applies there, so one Mac cannot switch it on for another. Turning it back off applies at once.
Config Doctor says which applies and warns when names are kept on shared storage.

**Snapshots saved before 2.12 are reduced the same way, on this Mac's own disk.** After each
collect that finishes, the app removes the same fields, and purchasing details other than the PO
date, from the computer, mobile device, status report and enrollment snapshots saved earlier, the
copies retention moved to the workspace's own archive, and the saved copies of a device's server
answer, newest first. The default folders, `jamf-cli-data` and `_archive`, stay covered after a
setting names others, and the folders a workspace merge keeps are covered too (see **Merged
workspace folders** below).
It runs on the time left in the run's scan budget (`jamf_cli.scan_budget_minutes`), and a
checked list in the data folder's `state` lets the next collect continue where it stopped. Each
file keeps its date; a link, a second hard link, a file over the read limit and a file that is
not JSON are never written and are counted in the run log. A change to a file that was already
checked can go unnoticed.

It runs only when every folder it would write is on this Mac's own disk: not under a sync
provider, a File Provider folder, a sync tool's folder or a network volume, not when this Mac
pins the workspace's shared config, and not when `shared_workspace.enabled` is set to anything
but `false`. A folder or volume the app cannot check counts as shared. It also needs config.yaml to
load and `jamf_cli.keep_account_names` to be absent or `false`; any other value, or a line the
reader skipped, stops it.

**Another workspace can hold the removal back.** No account names are removed in a workspace while:

- another workspace that keeps account names, or whose `jamf_cli.keep_account_names` is neither
  `true` nor `false`, keeps or archives snapshots in the same folders, whether its `config.yaml`
  names those folders or they are the defaults
- such a workspace's `config.yaml` does not load, or its `retention.archive_dir` cannot be read as
  typed, whichever folders it uses
- any other workspace's `config.yaml` cannot be read, or the app cannot use its data folder
- the workspaces folder cannot be listed

The other workspace's `jamf_cli.keep_account_names` decides the first two cases: `true` keeps the
names, and `false` or a missing key lets the app remove them, from a folder both workspaces use too.
For these two cases a value that is not `true` or `false`, an empty one included, holds the removal
back as `true` does. So does a `config.yaml` with a line the app cannot read, with the key under
`jamf_cli` written with hyphens or capitals (also when the correct key is there too), or with the key
only outside `jamf_cli`.

Config Doctor's row **Earlier snapshots may still hold account names** names the workspace that
holds the removal back and the one reason that applies, and the message when Remove account names is
refused says the same. When more than one workspace holds it back, they name one at a time. When the
workspaces folder cannot be listed, they say that and name none. Except where the workspace they
name keeps account names on purpose, the run log of an automatic removal held back this way has one
`[warn] account names:` line, for that one reason only, that says what to repair.

**Merged workspace folders.** A workspace merge moves the source workspace to
`_merged/<name>-<date>` beside your workspaces. The removal covers the snapshots there too, and it
is final there too. A merged folder keeps its account names while:

- `jamf_cli.keep_account_names` in its own `config.yaml`, or in the copy of it under
  `archive/config` in the merged folder, is set to anything but `false`, or either file cannot be
  read, does not load or holds a line the app cannot read. A merged folder with neither file follows
  the workspace of the same name and the newest other merged folder of it; when there is neither, it
  keeps its names
- a workspace that keeps account names, or may, keeps or archives snapshots inside it
- the `config.yaml` of any workspace in use cannot be read or does not load

Config Doctor then shows **Some merged workspace folders kept their account names**, or, when the
`config.yaml` of another workspace cannot be read, **Earlier snapshots may still hold account
names**. Keep such a folder, or move one that you no longer need and no workspace uses to the Trash;
the names are gone for good once the Trash is emptied.

Merged folders are not checked while another Mac holds a shared claim on a workspace beside them.
One that an unfinished merge names, or all of them when the merge's record cannot be used, wait
until you settle that merge on the Environment card: **Resume** or **Start over**. One that is a
link or cannot be listed waits until that is put right. Where a workspace's own folder is a link to
a merged one, the snapshots in it are left to that workspace's own removal.

**What the removal does not reach.** Look through these yourself:

- Snapshot files directly in the data folder. The app does not change or delete them; see [Account
  names in older loose
  files](https://github.com/tonyyo11/jamf-reports-community/wiki/16-Upgrading-to-3.0#account-names-in-older-loose-files).
- A snapshot archive set outside the workspace.
- A data or archive folder that was in the settings earlier, other than the two defaults, or an
  archive folder the app refuses now. The app does not recognize it as the workspace's own.
- A folder that a merged workspace's settings name and the app cannot find inside the merged folder.
- Snapshots stored only in the cloud, until they are downloaded to the Mac that runs the removal.
- Other files: CSV files, reports, run logs and snapshots of other kinds.
- Files in the Trash, and every backup.

**Lost Mode text in older mobile device snapshots is removed whatever the account-name setting
says.** New snapshots leave out the Lost Mode phone number, location, message and footnote. After
each collect that finishes, on a shared workspace too, the app takes them out of the mobile device
snapshots and saved device lookups from before, in the same folders and in merged folders that keep
their account names. This also covers snapshots a merge copied in. It cannot be undone. The check
stops after half of `jamf_cli.scan_budget_minutes`, and after five minutes at most on a shared
workspace; it saves its progress, and the next collect goes on from there. It downloads no snapshot
that is stored only in the cloud, and checks such a one once it is on the Mac that collects. Of the
files stored only in the cloud it may read three: its own progress list, the workspace's
`config.yaml` and the workspace's claim file. A Jamf Pro collect also checks the newest mobile
device snapshots when it starts, and that check can download them.

Config Doctor's row **Mobile device snapshots not yet checked for Lost Mode text** counts the files
this check had listed and not finished as of the last collect. Each check counts again in every
folder it can list, so a file it has checked, or that you deleted, leaves the count then. A file the
app cannot use (a link, a second hard link, a file over the read limit or one that is not JSON)
stays in it until you replace or delete it. Files an earlier check counted in a folder the check now
leaves out (a merged folder that waits, a folder such as `mobile-devices-list` that is a link or
that it cannot list, or the archive while `retention.archive_dir` cannot be read as typed) stay in
it until a check can list that folder. Files an earlier check counted in a merged folder that you
deleted or moved away, or in a default folder (`jamf-cli-data` or `_archive`) that you deleted or
moved away while your settings name another folder in its place, stay in it until a check leaves no
folder out. Files that no check has listed are not counted, so the number can be too low, or the row
missing. When the check after a collect cannot list a folder it reads, or leaves a merged folder for
later, a `[warn] lost-mode check:` line in the run log says how many folders could not be checked,
or how many merged folders were not checked. An archive outside the workspace is not read and gets
no such line.

**While a workspace's collects fail, its older files can stay as they are.** Apart from the check at
the start of a Jamf Pro collect, the clean-up of older saved files (Lost Mode text, web addresses in
config copies and run logs, account names) runs on its own only after a collect that finishes, and
Config Doctor may not list the files that wait. When a collect that has started stops with an error
or is cancelled, one line in the run log says they were not checked. Fix the collect first.

**The removal cannot be undone.** No copy is kept, on purpose: a copy would keep the names in
the same place. Jamf still holds the current values, but not earlier ones (past users, devices
deleted since), and copies in a sync provider's version history, Time Machine or another backup
are not reached.

**On a shared workspace the removal is an action a person starts.** In a workspace another Mac or a
sync provider can reach, account names are never removed from saved snapshots on their own. Config
Doctor (**Health Audit → Config**) shows **Remove account names…** on its account-name row and asks
for a confirmation that says the removal cannot be undone and that other Macs may read the files. Of
the merged workspace folders, it changes only those that do not keep account names and were ready
when the confirmation opened; one that becomes ready later is left for the next removal. It is
refused while a collect, a report or a scheduled run is running on this Mac, and while another Mac
holds the workspace's shared claim; it then takes that claim itself, so neither starts beside it,
and works through the files with a progress line and a **Stop** button. It stops on its own if this
Mac loses the claim or its lock. What is done stays done; start it again to finish. Run it once
every Mac that collects in the workspace runs 2.12 or later: an older Mac writes the names again,
and the row comes back naming it. The keep setting and another workspace stop it as above. Whether
the removal finished is read from a record this Mac keeps in Application Support, since a record in
the shared folder could have been written by another Mac.

**A snapshot folder that has been replaced by a link is refused.** The readers behind every
screen and report open snapshots only inside the workspace's data folder, so a Mac sharing the
workspace cannot point a report at another folder on this Mac.

## Diagnostic Bundle Redaction Scope

**`diagnostic-bundle` and run history log export hide the credentials, personal data and IPv4
addresses the app recognizes.**

The diagnostic bundle includes:

- Redacted `config.yaml`: keys, booleans, numbers, dates and the fixed vocabularies
  (`provider`, `detail`, `mode`, `type`, `tier`, levels and similar) as written; every other
  text value, such as a sheet, EA, agent, profile or folder name, replaced by
  `<string N chars>`. Comments are removed.
- Recent logs (secrets, private keys, webhook URLs, phone numbers, the Jamf server address and
  the profile's tenant and environment IDs removed)
- Recent daily summaries (`summary_<date>.json`), with PII redacted by stable hash
  placeholders such as `device-<8hex>` and `serial-<8hex>`
- A workspace tree listing (paths visible, but no data)
- Version details for the app, macOS and `jamf-cli`, and the output of `jamf-cli doctor`
  with the server hostname removed

It does not include the raw `jamf-cli-data/` snapshots.

The zip is written to `~/Library/Logs/JamfReports/diagnostics/<profile>/` (folders mode 0700),
on this Mac and outside the workspace, so a bundle is never synced to the Macs that share a
team folder. A workspace folder that is a symbolic link (`automation`, `summaries`) is skipped
and named in the bundle's manifest.

Run History's **Copy log** and **Export log…**, and the export in Settings › Logging, apply
the same redaction before the text reaches the clipboard or a file: secrets, private keys,
webhook URLs (Slack, Teams, Teams Workflows, Power Automate), the Jamf server address and the profile's
tenant and environment IDs are removed. The server address is removed even for an
on-premises host written without `https://` (for example `jss.example.org:8443`); it is read
from the profile's entry in jamf-cli's config file. Phone numbers are masked too, in free
text and under phone-number keys. The log on screen is not changed.
`junco check` and `check --json`, the messages under Needs attention and the last Source
timing result get this redaction too, so a word in them can read as hidden.
This hides the common forms of a secret, not every one: read a log or a bundle before you
share it. `REDACTED_REST` stands where the rest of a text could not be checked and was left out.
Sharing text that was already shared once can give the placeholder for the account name in a
home folder path a new number.

**IP addresses:** IPv4 addresses are redacted wherever they appear in the text, and so are
the values of the last-reported-IP fields (`lastIpAddress`, `lastReportedIp`). That
covers a Jamf Pro instance addressed by IP (e.g., `https://192.168.1.10/`). The IP rule
matches IPv4 addresses only. Hostnames in URLs are redacted, but other infrastructure
details, such as the paths in the workspace tree listing, stay visible.

**Before sharing a bundle or log export**, review it and redact other infrastructure
details if your security policy requires it:

```bash
# Inspect the bundle contents
unzip -l ~/Library/Logs/JamfReports/diagnostics/<profile>/jamf-reports-diagnostic-*.zip
```

## Generated Report Handling

**Reports contain MDM inventory: serials, usernames, OS versions, security posture,
compliance status, and application inventory.** These are the same fields visible in your
Jamf Pro console to authenticated users — but a generated Excel workbook or PDF is a local
file, not access-controlled.

**Recommendation:**

- Handle reports with the same care as your Jamf Pro inventory exports.
- Apply your organization's data classification (confidential, internal-only, etc.) to the
  output format (Excel/PDF watermarks, email DLP, file permissions, etc.).
- Set output permissions: `chmod 600 ~/Jamf-Reports/<profile>/Generated Reports/*.xlsx`
  (owner read/write only, no group or world visibility).
- Use `output.archive_enabled: true` to move older reports into an archive for retention
  governance (they are moved, not deleted, so you can audit/recover them).
- **Every run writes a manifest, and a timestamp is optional.** Beside its files each
  generate run writes `<name>.manifest.json`: the name, size and SHA-256 of the workbook, its
  HTML report, each file of a CSV folder, and the HTML, PDF and CSV exports the run made. It
  holds no device data. `junco verify <manifest>` rechecks every file and reports a
  changed, missing or extra one. With `output.timestamp_authority` set to an `https://`
  RFC 3161 address, the manifest's SHA-256 (nothing else) is sent there, and the authority's
  signed reply is saved as `<name>.tsr` after its signature and imprint are checked; a failed
  request is a warning and the reports stand. The address is treated like the webhook URL:
  confirmed per Mac, masked in config copies and shared logs. See
  [Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line).
- **The HTML report keeps device lists short because it is forwarded:** it lists at most
  100 stale Macs, 25 recent failures and 10 least-compliant Macs, and says how many more
  the workbook has. The workbook's sheets are not capped.

## Multi-Tenant and Team Access

**Credentials belong to one person or one Mac; data can be pooled.** Keep the
two apart.

- **Never share a credential.** Give each administrator, or each reporting
  Mac, its own Jamf Pro API client or Jamf Account integration, with read
  access only (see
  [Permissions & Access](https://github.com/tonyyo11/jamf-reports-community/wiki/13-Permissions-and-Access)).
  Separate credentials keep Jamf's own audit trail attributable and let you
  revoke one without breaking the rest. The jamf-cli configuration
  (`~/.config/jamf-cli/`), its keychain items and any credential files it
  points to stay on each Mac; never sync or copy them.
- **Share data deliberately.** Keep one workspace per person or role (for
  example `prod-ops` and `prod-audit`), or pool several Macs into one
  history with a
  [shared workspace](#shared-workspace-several-macs-one-history). Never copy
  a workspace folder between machines. A shared workspace also needs every
  Mac to use the same profile name and connection, described in that
  section.
- **Schedules are per Mac.** Recreate them on each Mac with
  `junco schedules add` or the Automation screen rather than sharing
  `schedules.json`; it is per-machine state, not something to check into
  version control.

**Scope Platform API integrations narrowly.** One Jamf Account can list
several environments and tenants — test, production, beta, and instances
hosted in different places — and Jamf Account lets one integration apply to
more than one of them. Create each Junco integration for the single
environment its profile reports on, with read permissions only. An
integration spanning every environment, or carrying write permissions, turns
a secret leaked from one Mac into access to all of them.

### Where jamf-cli keeps credentials

jamf-cli's configuration file (`~/.config/jamf-cli/config.yaml`) holds a
reference for each secret, not the secret. A reference is one of:

- `keychain:<ref>`: the macOS system keychain.
- `env:<VAR>`: an environment variable.
- `file:/path`: a file on disk, in plain text.

jamf-cli 1.33.0 rejects a bare secret in the configuration file. Its
environment variables (`JAMF_CLIENT_ID`, `JAMF_CLIENT_SECRET`, `JAMF_TENANT_ID`
and the `JAMFSCHOOL_*` set) can also supply credentials directly. See the
[jamf-cli Setup Guide](https://github.com/Jamf-Concepts/jamf-cli/wiki/Setup-Guide).

- **Junco's own setup uses the keychain.** Onboarding and Update
  credentials have jamf-cli write `keychain:` references, passing the secret
  over a pseudo-terminal. The app stores no secret itself.
- **Environment-variable credentials do not reach jamf-cli from Jamf
  Reports.** It starts jamf-cli with a cleaned environment that keeps only
  `PATH`, `HOME`, `LANG`, `TMPDIR` and the proxy variables (`HTTP_PROXY`,
  `HTTPS_PROXY`, `NO_PROXY`, in either case). A credential supplied by a
  variable, or by an `env:` reference in jamf-cli's configuration, is not seen
  by the app, the included command-line tool or scheduled runs (the background
  item starts from launchd, which loads no shell profile). Use `keychain:` or
  `file:` references for a profile Junco runs.
- **Keep a `file:` credential readable by you alone.** The secret sits in plain
  text on disk, so set its mode to 0600 (`chmod 600 <file>`).

## External Network Calls

By default, apart from your Jamf servers, the app reaches three hosts. None of them receives
anything about your fleet. Two more hosts are contacted only when you turn the feature on.

| Host | When | How to turn it off |
|------|------|--------------------|
| `sofafeed.macadmins.io` | Each collect, for macOS, iOS, tvOS, watchOS, visionOS and XProtect release dates | `jamf_cli.collect_skip: [sofa]` (below) |
| `api.github.com` (this project) | Once a day while the app is open: one GET for the latest stable release | Settings → App updates, or the profile below |
| `api.github.com` (jamf-cli) and `github.com` | Only when you check for or install a jamf-cli update, or turn on Auto-update jamf-cli | Leave Auto-update jamf-cli off (the default) |
| Your time-stamp authority | Only when `output.timestamp_authority` is set (and confirmed on this Mac): each run sends the manifest's SHA-256, a random number and fixed request headers | Leave `output.timestamp_authority` empty (the default) |
| Your `notify.url` host (Teams or Slack) | Only when `notify` is enabled: digest, failure, alert and heartbeat cards (see Webhook Egress) | Leave `notify.enabled` off (the default) |

**App update check.** The app reads only the latest stable release of this project, never a
beta or release candidate, and shows a notice when it is newer than the installed version. It
downloads and installs nothing, so a release that changes behaviour you rely on is never
applied without you. The scheduled runs and the `junco` command never check. To turn it
off on every Mac, deploy a configuration profile (in Jamf Pro: Application & Custom Settings)
for the preference domain `com.tonyyo.jamfreports` with:

```xml
<key>checkForAppUpdates</key>
<false/>
```

Settings then shows the switch as set by your organization, and the app makes no request.

**SOFA feed.** When collecting, the app fetches macOS, iOS, tvOS, watchOS, visionOS and XProtect release dates from
`sofafeed.macadmins.io` to score currency in your security posture metrics. If your network
must not reach third-party hosts, disable this fetch by adding it to `jamf_cli.collect_skip`
in `config.yaml`:

```yaml
jamf_cli:
  collect_skip: [sofa]   # or: ["sofa", "other", "kinds"]
```

The last feed fetched stays in use. With none, the macOS-current and XProtect-current
factors have no data and are left out of the Security Score (never scored as 0). Jamf Pro and Platform API calls are always to your configured
Jamf Pro server, not a third-party host.

## Webhook Egress

**The opt-in `notify:` webhook digest never carries report files or device-level rows —
only aggregate metrics, statuses, and operational names** (profile, schedule label, run
status, counts). It requires `notify.url` to be `https://`; an `http://` URL is treated as
not usable and no send is attempted.

**Scope note — the overdue digest is routed per profile.** One headless tick evaluates
*every* schedule on the machine and sends each profile's overdue schedules to that profile's
own `notify:` webhook. A fleet-wide schedule (managed automation for all profiles) goes to
every configured webhook. A profile with no usable webhook gets a warning in the run log and
its schedules are never posted to another profile's channel. Profiles that share one webhook
URL get a single card; if those profiles map to different audiences, set `notify.detail:
minimal` on any of them and the shared card carries only counts. Excluded profiles are
omitted. Each workspace sends at most one digest a day.

- **`notify.detail: minimal`** reduces every card to event facts only — counts and
  statuses ("2 alert rules tripped", "1 schedule overdue") with no metric values, no
  error text, and no schedule names. Use it for headless or high-security hosts where the
  webhook should act as a doorbell rather than a data channel. `full` (the default) sends
  metric names/values, error text, and schedule names.
- **Failure-card error text is redacted before it leaves the Mac** — the same secret and
  PII redaction used elsewhere in the app (server hostnames included) is applied to a run's
  error description before it is placed in a card fact.
- **Webhook redirects stay on one host.** A webhook request follows a redirect only to the same
  host, so a hijacked endpoint cannot bounce a card elsewhere.
- **Slack/Teams mention and link injection is escaped.** Every fact label and value is
  HTML-entity-escaped (`&`, `<`, `>`) before it enters a payload, and Teams cards also escape
  Markdown characters, which structurally
  destroys Slack's mention/directive syntax (`<!channel>`, `<@U123>`, `<https://…|…>`) —
  untrusted text in a fact value can never trigger a broadcast ping or a disguised link.

See [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust) for the dead-man switch, metric alerts, and
notification setup this webhook serves.

## Managed Automation Policy and Validation

**The app's "Automation" policy is declarative, not scriptable.** Setting the master toggle
registers or unregisters the one bundled background item and re-evaluates the policy at
once — nothing else on disk changes.

- **On enable:** up to four schedules (freshness, scan, reports, backup) are derived from
  the policy on every wake of the background item — nothing is written for them — and the
  item is registered if it wasn't already.
- **On disable:** the derived schedules stop being derived immediately; the background item
  stays registered only if a hand-built schedule still needs it, and unregisters itself
  otherwise.
- **On change:** the next wake simply derives a different set of schedules from the new
  policy. There is nothing to diff or apply, and a hand-built schedule (exact label match
  required for ownership) is never touched.

The policy JSON is stored in macOS AppStorage (not visible from the CLI, and there is no
export/import affordance in Settings). To move an automation policy to another Mac,
re-create the same settings on the **Automation** screen — the same four schedules are
derived on any host running the app, so there is nothing else to migrate.

The same Automation screen that hosts this policy also drives the opt-in Notifications
webhook and shows Automation Health (the dead-man switch for overdue or failing
schedules) — see [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

**Collecting and writing reports never overlap on one Mac.** The app, the background item
and the command line share one lock. Generate, Export PDF, Export Inventory CSV and Trends'
archive are refused while a collect runs ("A refresh is already running"), and a Refresh, an
automatic collect or a scheduled run asked for while a report is being written waits ("A
report is being generated — try again when it finishes"). The lock is per Mac: Macs sharing
a workspace coordinate through the shared-workspace claim described above.

## Known Issues

**`pro report security` on jamf-cli 1.24.0 through 1.27.0 needed a Jamf Security Cloud
subscription.** Fixed in jamf-cli 1.28.0. Junco now needs 1.29.0 or later, so no
supported jamf-cli has this problem; the CHANGELOG's Known Issues entry has the history.
