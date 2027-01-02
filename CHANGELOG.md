# Changelog <!-- markdownlint-disable MD024 -->

All notable user-visible changes to this project should be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
versions in this repository map to git tags.

## [Unreleased]

### Added

- Needs attention now lists a workspace nothing can run for because of the `profiles` block in its `config.yaml` (it names no login, another workspace's login, or both a Jamf Pro and a Jamf School one), when a schedule on this Mac covers it, whichever workspace is open. Config Doctor has a row for each case that says what to change, and an all-workspaces run says in its log why it leaves the workspace out. Such a workspace now stays in the workspace menu, so it can be opened and put right. A workspace with only Jamf Protect could get such a block from Disconnect or Reconnect in 2.12.
- Action logs: with jamf-cli 1.40.0 or later, the workbook has a new Action Logs tab (after Management Settings) that counts the mass actions Jamf Pro logged in the last 30 days (delete, wipe, lock, unmanage) by type and status, with actions still waiting counted at any age. It is off until you switch it on in Data Sources (or list `action-logs` in `jamf_cli.collect_opt_in`) and needs the View Event Logs privilege on a full administrator login; only counts are saved, never a requestor, device or target name. When it cannot show counts, the tab says why: not collected yet, not permitted, a login limited to some sites, or not set up on the server.
- Jamf School user groups: the Device health card on the School Overview says how many user groups have no members, and the workbook has a User Groups tab (name, user count and location) after Users. It needs jamf-cli 1.38.0 or later; with an older one the source is skipped and Data Sources says why. A School API key that does not allow the user-groups method fails that one source while the others still collect: allow the method on the key, or turn the source off in Data Sources. A School list that jamf-cli saves as `null` reads as an empty list on the Device health card, in the workbook's tabs, in the device scan and in the blueprint count; an answer that is not a list (an error object, say) is reported as unreadable on the card, and the workbook's tab for it fails with a message instead of drawing empty.
- A device's page has a Timeline below Now, for a Mac, a mobile device or a Jamf School device: what changed on that device and when, newest first and grouped by day (name, OS version, user, groups, managed, supervised, security controls and stale). A day built from kept snapshots is marked "rebuilt", a day the app could not compare says why, a change seen in only one collect so far is marked, and a change on 20 or more devices of one kind that day reads "one of 461 Macs that day". A change that goes back the next day is left out of the list and dated in a note, because the server often reports one value two ways. The Timeline starts with the first day of history and shows 60 lines before "Show all".
- Devices has a Changed menu: the last 7 or 30 days, for any change or one kind (OS version, FileVault, name, user, managed, stale or newly recorded). A window that starts before the first recorded day is disabled and says so; under the bar the list says where history starts and names the rollouts in the window.
- The app now keeps a change log per Mac: for each device, what changed from one collected day to the next, read from the snapshots the workspace already keeps. It is written after each collect and, in scheduled runs, built backwards from older kept snapshots until the scan budget (`jamf_cli.scan_budget_minutes`, 30 minutes by default) is used or the run is asked to stop; Jamf School's build runs after its device scan, and a collect started in the app or with the included CLI records today only. It stays on this Mac, outside the workspace, diagnostic bundles and backups, and holds only what the Devices list shows. Expect about 10 bytes per device per day (150 KB a month for 500 devices, 7.5 MB for 25,000); history reaches back no further than the snapshots the workspace keeps.
- Security is one sidebar row with Security Posture, Jamf Protect and a new Jamf Security Cloud part; a workspace with one of them sees that page alone.
- The Jamf Security Cloud part lists devices by the risk category Jamf reports, how many match your inventory, and the other collected fields as Jamf writes them.
- Security shows how many Macs have each layer (management, Jamf Protect, Jamf Security Cloud) with each match rate and snapshot date, and every count opens Devices.
- Devices can filter by Security Cloud risk, and a device page shows its Security Cloud record or says why it has none.
- Jamf Protect shows open alerts by age, a Rule column on alerts, agent versions for everyone and a linked count of Macs with no Protect record.
- Trends can chart Security Cloud Medium-risk devices.
- Trends says where a figure was not recorded. A figure that began later than the first snapshot reads "History starts on Nov 12", a run of snapshots that lack it reads "Not recorded between Nov 3 and Nov 5" (or "on" one day, "since" a run that reaches the newest), and the line breaks there instead of joining across the missing days. "No snapshots between" now means only days with no snapshot at all. The same breaks show in View › Present, Export PNG and Save image for slide.
- Management Health reads three more lists from Jamf Pro with jamf-cli 1.38.0 or later, collected with the weekly device scan (Read Computers): each Mac's certificates, local accounts and storage. Six new findings come from them: Identity certificate expired, Identity certificate expiring (inside `thresholds.cert_warning_days`), More than one local admin (a count, not a gap), Admin without FileVault access, Boot volume at warning and Boot volume at critical (`thresholds.warning_disk_percent` and `critical_disk_percent`, 80 and 90). They show on the Health Audit's Management health card, as reasons in Devices and in the workbook. Only certificate expiry dates and statuses, account counts and the boot drive's size and use are saved, never a certificate name, subject, serial number or fingerprint, a username, full name or home folder, or a disk's model or serial number. A Mac a list did not report is not counted, never counted as clear. Jamf School workspaces have none of this.
- The daily summary records how many Macs have an identity certificate expiring, more than one local admin and a boot volume at the warning or critical level, the same counts as the Management Health findings. Each is left out until its list has been collected, and on Jamf School.
- Trends can chart four management shares for a Jamf Pro workspace: MDM profile not expired, user-approved MDM, Automated Device Enrollment and attested, each over the managed Macs that report the field (Macs that cannot attest are left out of attested), with the count behind the figure ("3 of 4 reporting managed Macs"). The daily summary records them from the newest Jamf Pro computer list, counting a Mac with two rows of one Jamf ID once, as the Management Health tab, the HTML report and the Health Audit's Management health card now do too; a Mac whose two rows disagree about its management facts is left out of the shares and shows as "Not reported" in the tab's on and off counts. Four alert keys read them, and an alert names the Macs behind the share ("0 of 1 reporting managed Mac"): `mdm_profile_not_expired_pct`, `user_approved_mdm_pct`, `automated_enrollment_pct` and `attested_pct`. Days before this release have no point, not zero, and Jamf School, Jamf Protect only and Security Cloud only workspaces have none. The unmanaged-Macs setting does not change them, because they only count managed Macs. A day counted without the device-compliance report (not collected, empty, unreadable or past the cache limit) is marked as measured differently from a day that read it, so Trends breaks the line there and a drop alert does not fire on the change.
- Jamf Protect's data forwarding destinations (Amazon S3, Microsoft Sentinel, Sentinel v2: on or off), data retention (days for the database log, database alerts and cold alerts, with record counts and when it was last updated) and configuration freeze are collected with jamf-cli 1.38.0 or later and shown on the new Protect Settings workbook tab. Only on or off, whole numbers and the update date are saved, never a bucket, role, key, customer or Azure ID.
- The Health Audit's Server and admin health card and the workbook's Server and Admin Health tab read the expiry of the Jamf Pro SSO signing certificate (jamf-cli 1.38.0 or later, read with Read SSO Settings when your role has it). Only the expiry date is saved, never the certificate, its keys, subject, issuer or serial number. A server with no certificate uploaded says so, and the daily summary and the credential alerts follow it.
- Devices lists every device in the workspace, on every platform, in one list: search by name, serial, user, asset tag or ID, filter by platform, Needs attention and one attention reason (each with its device count), group by reason, department, building, site or location, sort by any column (a device with no contact date sorts last either way), and export the list to CSV. Lines above the list say which sources could not be read and what reading the Mac inventory skipped. Double-click a device for its page (readings with their source and date, attention reasons, groups, Jamf Protect, Open in Jamf Pro, and Refresh from server for Jamf Pro devices). A Jamf Pro Mac's page also has What to do (each risk factor with its points and remediation, the steps for a Mac without the Jamf binary, and management fields with certificate and contact-gap steps), the failed patch titles, and DDM and MDM command lines from the device scan. Jamf School workspaces have it too.
- The Overview's Devices tile shows one bar of the fleet by platform (Macs, iPad, iPhone, Apple TV, Vision Pro) with a count for each, and a share for any platform with a tenth of the fleet or more. A fleet with one platform shows no bar.
- "Since last collect" on the Overview now covers mobile devices. Where two days carry mobile figures, a Mobile devices part names both days and says how the managed count (and each of iPhones, iPads, Apple TVs and Vision Pros), stale devices, jailbroken devices and the share on a current OS moved between them. A figure only one day has reads "Not measured", and one counted under a different rule on each day reads "Not comparable". A Jamf Pro workspace with mobile devices and no Macs now gets the section, and the Jamf School Overview shows it with the figures School has. View › Present still shows Macs only.
- The Overview lists what is over its level, and for how long. Each row names the figure, its value against its level, and since when ("since Nov 7 · 3 measured days", "since at least Nov 8", or "measured differently before" where a setting changed how it is counted), with a link to the screen that shows it. A figure the latest day did not measure is listed as not measured, and one this workspace never collected is named in one line (mobile figures are named only when some day collected a mobile device), so a quiet block is never mistaken for an all clear.
- Each daily summary now records how many devices are on each exact OS version (macOS 26.3.1, iPadOS 18.6 and so on), from the next collect on, for Jamf Pro and Jamf School. Earlier days have none, and nothing in the app draws it yet.
- Each daily summary now records the mobile figures for each platform as well as for all mobile devices together (iOS, iPadOS, tvOS and visionOS; a device nothing places counts as Other), from the next collect on, for Jamf Pro and Jamf School. Update errors stay a single count for all mobile devices. Earlier days have none. Trends draws them as each platform's own lines.
- **View › Present** shows where the fleet stands in a meeting, in a window of its own, in three steps: Where we stand (devices, your score cards and macOS adoption, or the tile counts a Jamf Protect-only, Security Cloud-only, Platform-only or Jamf School workspace has), What changed since the last collect, and Over time (the Trends chart, with its own metric and range). It shows figures only, never a device, user, serial number, host name or credential, and nothing in it opens a device list. A collect that lands while you present does not change it. While it runs, every main window is covered and minimized, and workspace switching and demo mode are off; the cover stays when the Present window closes, until you click Stop presenting. A step this workspace can't show is left out with the reason, under "Not shown here". Demo mode presents the demo fleet.
- Present has **Save image for slide** and **Copy description** under the macOS adoption chart and the Over time chart. The image is the chart on screen, drawn as the workbook draws its charts, in English whatever the app's language, with "As of" and the date of the data it was drawn from, and a "Measured differently" note where the figure changed in range. The default file name is the chart's name and that date, never the workspace's. Copy description copies the chart's title, its takeaway at Guided and Annotated, and the "As of" line, in English, for a slide's alt text.
- The Overview says which sections it leaves out, and why. Under the last section, a "Not shown here" list gives one line for each section the page does not draw, with the reason ("Mobile Devices: No mobile devices in the latest daily summary."). A section your layout hides reads "Your layout turns it off."
- Security Posture has an Actively Exploited Vulnerabilities card. It counts the Macs on a macOS release that a later release of the same version fixed a vulnerability in that Apple says may have been actively exploited, using the SOFA feed the app already caches, and lists each version with its Macs, the CVE IDs and the newest release of that macOS version to update to ("Update to macOS 26.7.3 or later"), never an in-between release that may carry exploited vulnerabilities of its own. Macs on a macOS version the feed no longer lists are counted apart, not judged.
- Changing the stale threshold (`thresholds.stale_device_days`) or which dates count (`stale_basis`) now changes past days too: Trends, the HTML report, the workbook's charts, the alerts and the period report count every day under today's rule. Each daily summary now records the rule it was counted under and how many Macs had each stale age (and how many have no usable date, a date in the future or no Jamf binary, which the Active card does not count), so a new threshold recounts a day from the summary itself; a new set of dates, and any day written before this release, is measured again from the `device-compliance` snapshot that day's summary read, while it is kept and only when it gives back the count the day recorded. Days are counted again from the newest back; the first day that cannot be, and every day before it, keeps its number, and Trends marks the one place the rule changed. Mobile devices' stale counts from before this release keep the threshold they were counted at and are marked the same way. Days written before this release count as measured under the rule in force at your first collect after upgrading, so upgrading moves no day's stale count; a rule changed before that first collect is not seen. After the first collect, each day written before this release that can be counted again also gets its rule and stale ages written into its summary once, so a later threshold change still recounts it after retention has removed its snapshot. Each summary also records which snapshot its stale count came from and when, so a change of dates measures exactly that file. Mobile devices' stale count follows the threshold too. Not counted again: the Security Score's checked-in factor, the last-seen buckets and the day-to-day stale changes. A Mac on an earlier release that shares the workspace drops the new summary fields when it rewrites a summary.
- The Trends "Security Posture · Compared" chart is no longer fixed to FileVault, Compliance and macOS current. Its **Figures** menu picks up to four percentage figures; the default is FileVault, Firewall, macOS current and patch compliance. The choice is kept on this Mac and does not change reports. Each line has its own colour and point shape, the four colours stay apart for colour-blind readers in both colour sets, a figure with no snapshots in range is left out rather than drawn at 0, and each line breaks where its figure started being measured differently.
- Customize has a Chart style card. **Story** (`charts.story`) sets how much each chart says: Plain (the data and a legend), Guided (the default: a one-line takeaway, shading past an alert level, each line named at its end) or Annotated (also each line's high, low and largest change, and how much of all failures the Overview's top failing rules hold). Definition-change markers stay at every level. **Colours** (`charts.palette`) switches multi-series charts to a colour-blind-safe set of six hues, and the compliance bands to a scale from blue (Pass) to orange (High). The workbook's charts follow both settings, except that they keep their legend instead of line-end names, and the HTML report's bars follow the colours.
- Settings › Data & Charts has two display switches. **Group small macOS versions** (on by default) shows the six versions with the most Macs, and the newest release, on the macOS donuts of Overview and Security Posture, with the rest in one grey Other slice; the details still list every version. **Show trend lines on cards** (on by default) turns off the small line on each Overview card and in each Trends metric button, leaving the figure and its change. Both can be set by a configuration profile (`groupSmallOSVersions`, `cardTrendLines`).
- The Trends chart keeps its words out of the plot. Inside it are only shapes: a triangle on the high, a square on the low, a highlighted stretch of line for the largest change, and the dashed alert line. A row above the chart names each one with its date ("High 88%, Apr 20", "Largest change +5.7 pp, Mar 9 to Mar 16") and says how many snapshots fell past an alert level ("Alert below 79% · below it on 7 of 13 snapshots"). At Annotated that row replaces Min · Max · Avg. Labels no longer collide on a flat line or clip at the plot's edge.
- Where a figure started being measured differently, Trends says from which day, what it was before, what it is now and why (patch compliance weighted by device since 2.9, compliance moving between the benchmark and the four-control estimate, mobile OS currency judged per platform since 3.0, Security Score factors changed in Config › Scoring), and the workbook's chart footnote adds the same sentence. A break in the line because no snapshots were taken is named in the row above the chart ("No snapshots between Feb 16 and Mar 9"), so it is not mistaken for a change in measurement.
- At Guided and Annotated, a percentage chart's axis fits its values (at least 20 points tall, in steps of 5, inside 0–100) so a move from 66% to 71% shows, and the area under the line is filled only when the axis starts at 0. Plain and the metric buttons keep 0–100.
- Trends draws your own alert levels. When `alerts:` is enabled and a `below` or `above` rule names a figure Trends charts, its chart shows the level as a dashed line ("Alert below 90%") and shades the stretch of the line past it. With no rule there is no line; `drops_more_than` rules have no fixed level and draw nothing.
- The Trends chart says what the line did, in one sentence under the figure ("FileVault rose from 88.0% to 90.0% since Nov 4."), over the days measured the same way. The PNG export leads with the same sentence, and draws what the chart draws: each "Measured differently" line with the line broken there, and an alert level with the stretch past it shaded. A count's axis steps in whole numbers (it read 2, 2, 1, 1, 0 on a small count), and the latest value's label and dot stay inside the chart.
- The Patch velocity chart marks where each title first reached 50% and 90% with a diamond on faint 50% and 90% guides, the crossings its rows count in days.
- The Health Audit shows Jamf's Platform checks (Compliance Benchmarks in monitor mode, an empty platform scope, undeployed blueprints) for a Jamf Pro workspace that has its own Platform API profile. They come from `pro audit --checks platform` run as that profile, with the daily refresh and whenever the audit runs, and the workbook's Audit Summary and the HTML report list them too. A Platform API workspace already had them in its own audit. Data Sources lists the new source under Platform API, with a switch, and turning it off stops it everywhere, the Health Audit's own runs included. When the Platform checks' snapshot is missing or can't be read, the Health Audit, the workbook and the HTML report say so instead of reading it as no findings, and none of their earlier rows is marked resolved, the same as while the source is turned off.
- A cross-platform overview on Fleet (Jamf Pro) and on the School Overview (Jamf School): one section for each platform the daily summaries name (macOS, iOS, iPadOS, tvOS), with its device count, OS version breakdown (the newest four versions, then one "macOS 11 or older" bar for the rest), version adoption over the last 12 weeks and a button that opens that platform's device list. It reads the daily summaries the app already writes, so it works on-prem and needs no new collect. macOS also shows how many model families it has, its share on the current release and its FileVault, SIP and firewall gaps (the Security Posture P0 count); a figure the summaries do not hold for a platform is left out.
- Apple Vision Pro shows as its own device type in Devices, the Overview's mobile card, the daily summary (`visionOS` in the OS map) and the HTML report, instead of "Other". It counts in the managed, supervised, passcode and data protection shares. Vision Pro rows in OS Updates and its failure tables are kept like any other device.
- Apple TV and Apple Vision Pro count toward the mobile "OS current" share, each judged against SOFA's tvOS or visionOS feed for its own major version, on Jamf Pro and Jamf School. The app now fetches SOFA's visionOS feed beside the others. A device on a major the feed does not list is left out of the share, never counted as behind, and so is one whose feed is not cached yet. The Health Audit's "OS behind the current release" finding, the Mobile Devices filter and the HTML report's Needs attention line count the same devices.
- The Health Audit has a "Server and admin health" card that shows when the Jamf Pro server's built-in certificate authority expires, from jamf-cli 1.38.0. A login without the privilege, or a server without the feature, is shown as such and checked again weekly, never as a failed run. The HTML report's Needs attention list names an expired or expiring certificate.
- The same card, the "Server and Admin Health" tab and the HTML report's Needs attention list show the Jamf Pro notifications the login can see, counted by the type Jamf gives them. Jamf filters notifications by user and site, so zero reads "None visible to this login".
- The daily summary records when the built-in certificate authority and each ADE token expire, and how many Jamf Pro notifications the login sees. An alert rule `server_credential_days_left` with `below` posts one webhook card the first time a credential comes within the threshold and once more when it expires; a renewed credential starts over. A rule `jamf_pro_notification_count` alerts on the count. Trends gains "Days to the soonest server credential expiry" and "Jamf Pro notifications" for a Jamf Pro workspace. A 2.12 Mac sharing the workspace drops the new summary fields when it rewrites a summary.
- The "Server and admin health" card, the workbook and the HTML report show when each volume purchasing token expires and how many licences each location uses of those it bought, from jamf-cli 1.38.0 (*Read Volume Purchasing Locations*). When a location's list row leaves the token date or licence counts out, the app asks Jamf for that location alone. The Apple ID, email and app list are never saved. A count Jamf does not report is shown as not reported, never 0. The daily summary records each token's expiry, so `server_credential_days_left` alerts and the soonest-expiry Trends series cover them; the alert card names the kind of credential, never the location.
- The "Server and admin health" card, the workbook and the HTML report show the newest Automated Device Enrollment sync of each ADE instance, from jamf-cli 1.38.0 (*Read Device Enrollment Program Instances*). Any state but successful counts as failing and is shown as Jamf names it. A sync time Jamf sends with no time zone is read as UTC. The daily summary records how many instances are failing. An alert rule `ade_sync_failing_count` and a Trends series "ADE syncs failing" follow the count.
- "Jamf binary behind" on the management health card and the Management Health tab now compares each Mac with the Jamf Pro server's version, which a collect now reads (`pro jamf-pro-version list`), so a fleet that is all on one old binary still shows as behind. Without the server version it compares with the newest binary in the fleet, as before, and the row says which one it used.
- Admin hygiene counts, off until you turn them on in Data Sources (or list them under `jamf_cli.collect_opt_in`): LAPS rotations pending, console accounts (full access, failed logins, passwords over a year old) and API clients (disabled, or with a token that lasts over a day). The app saves counts only, never a username, name, email or client ID. They show on the Health Audit card and in the workbook's "Server and Admin Health" tab. The LAPS count needs *View Local Admin Password*, which can also read LAPS passwords, so setup lists the three privileges apart as optional and Config Doctor warns while LAPS is on. On a shared workspace each Mac collects only the sources it confirmed: a source another Mac adds waits for a Confirm in Config Doctor, and one it removes stops at once. An alert rule `laps_pending_count` and a Trends series "LAPS rotations pending" follow the count.
- App Installers deployments and patch policies are collected on every Jamf Pro workspace with Macs, from jamf-cli 1.35.0, and listed in Data Sources with a switch each. A server that has never had App Installers reads "Not set up on this Jamf Pro server" and is checked again weekly, not as a failed run; once App Installers has been collected, an error there is a failure like any other. An API role without Read Mac Applications or Read Patch Policies makes the run read as Partial until the privilege is granted or the source is turned off in Data Sources, and the card, workbook tab and HTML section say the source could not be collected.
- The Health Audit has a "Deployments and patch policies" card. It shows each enabled deployment and enabled patch policy whose failed Macs reach the warning or critical share of the Macs in its own scope (10% and 25% by default). A row with fewer than 10 Macs in scope is listed but not judged. App Installers rows show the Macs assigned to another deployment as their own column, and whether the deployed version is pinned or lagging the latest. The HTML report has a "Deployments and patch policies" section in the Patching group, and its Needs attention list names each row at a level.
- Alert rules can use `app_installers_at_level_count` and `patch_policies_at_level_count`: the number of enabled App Installers deployments or patch policies at the warning or critical failure level, from the daily summary. A `drops_more_than` rule is skipped across a change of the failure levels or the Mac floor, since the count then means something else. `config.example.yaml` and the wiki list them, and the two Jamf Pro server-health keys that were missing there.
- Config › Thresholds has "Deployment failure warning" and "Deployment failure critical" (`thresholds.deployment_failure_warning_percent` and `deployment_failure_critical_percent`). Config Doctor names a value out of range or a warning level above the critical one.
- The Health Audit has a "Management settings" card for the Jamf Pro server's SSO, client check-in, re-enrollment and log retention settings, from jamf-cli 1.38.0. It lists each group changed in the last 30 days with the date, counts the groups that did not change, and says when a group's change history could not be read. It judges no setting. A login without the privilege is shown as not permitted and checked again weekly, never as a failed run; the app needs *Read SSO Settings*, *Read Computer Check-In*, *Read Re-enrollment* and *Read Retention Policy* only for these four sources, and setup lists them as "Used when granted". On a fleet with no Macs the card leaves out check-in.
- The workbook has a "Management Settings" tab, the last core tab after "Deployment Health" (Full Instance and Operational): every saved setting of each group and when the group last changed. The custom EA and Charts tabs follow it, one place to the right. The SSO configuration's SAML and OIDC details, the group enrollment access name, and the user, note and details of each history entry are never saved.
- The Health Audit's "Deployments and patch policies" card lists, first, each enabled patch policy that cannot patch: its target version has no package in its title, so it can never install. It also counts the patch titles whose patch source is turned off. The HTML report's Needs attention list says how many enabled patch policies cannot install. A policy's warning or critical level and the Trends counts are unchanged. This reads the patch title configurations from jamf-cli 1.38.0 (*Read Patch Management Software Titles*, already needed), on each day's first collect, and checks a target only against titles from the same day.
- The Health Audit's Management health card has an "Enrollment safety net" section, from jamf-cli 1.38.0. It lists enrolled Macs that are in no computer prestage, so a wipe will not bring them back under management (the first 10 serials, then "N of M"), and counts Macs assigned to this server through Automated Device Enrollment that never enrolled, enrolled Macs not on this server's Automated Device Enrollment list, and devices that are not Macs. It judges only when the device list and the inventory are from the same day and could be read, and the login sees every computer; the no-prestage check also needs the prestage scope from that day. Otherwise it says why it did not judge. It needs no new privilege: Read Device Enrollment Program Instances and Read Computer PreStage Enrollments are already needed by the collect and the Health Audit.
- The Enrollment safety net section also lists Macs whose setup started in the last 30 days but that Jamf Pro has no record of: Jamf pushed the enrollment profile, and the Mac either did not finish enrolling or its record was deleted. A Mac is listed only when the inventory was saved at least an hour after that push; a push more than 30 days old, or a status other than pushed, counts the Mac as assigned and never enrolled. The workbook's Management Health tab lists these Macs with the push date, and the HTML report's Needs attention names how many there are.
- Devices has a "No prestage" filter, opened from that section, listing the enrolled Macs in no prestage. When the data the count came from has been replaced, the list says so and shows today's.
- Two more Jamf Pro sources, from jamf-cli 1.38.0: the devices each Automated Device Enrollment instance assigns (`ade-devices`) and which serials each computer prestage holds (`computer-prestage-scope`). Only the serial, model, profile status and push time, prestage and instance of each device, and the serials per prestage, are saved. Both are collected in any run that collects the computer inventory, so the three stay from the same day.
- The HTML report's Needs attention names how many enrolled Macs are in no prestage while there are any.
- The daily summary records how many deployments and patch policies were judged and how many were at each level, with the levels used. Trends gains "App Installers deployments at a level" and "Patch policies at a level" for a Jamf Pro workspace, and says when the levels changed so a step in the line is not read as the fleet. A 2.12 Mac sharing the workspace drops the new summary fields when it rewrites a summary.
- Patch Compliance has a Version History card. Pick a title to see every version Jamf defines with its release date, how far each version got while it was the latest, and its days to 90%. Above the list, the fleet's median and 90th percentile days from release to 90% over the last 90 days, with versions that were superseded first, are not there yet, or have no release date counted apart. The release dates come from the patch definitions the app already reads; nothing new is collected.
- The Overview has a "Since last collect" section, second after the AI insight: how many Macs enrolled, left, went stale, started checking in again, turned FileVault off, stopped reporting FileVault and changed macOS version since the newest collect on an earlier day, plus Compliance Benchmark rules newly failing, patch policy failures since the last patch scan (counted per Mac and patch policy: failures that started, and failures Jamf Pro no longer lists, which is not the same as fixed: a download still retrying is not listed), and changes in each security agent's coverage. Each collect records these counts in its daily summary; a count the collect could not take reads "Not measured", never 0, and one whose snapshot is there but could not be read says "Could not be read". Each count above 0 opens Computers on the Macs behind it (rebuilt from the same two snapshots, with a note when a Mac is no longer listed, the rule has changed since or a snapshot is gone), removed Macs show as a list, and newly failing benchmark rules open Compliance Benchmarks. It shows on Jamf Pro environments with Macs and can be hidden or moved under Customize.
- The scheduled-run success card has a `Changes` fact in full detail, such as "2 enrolled, 1 removed, 1 FileVault off, 1 patch policy failure started". It says "No changes" only when every Mac count was measured and is 0, and names any count it could not measure. It carries counts only, never a Mac.
- A large fleet's collect that stops at its run budget is now continued through the day. The background item picks up the rest at its next free wake (within about five minutes), collecting only what is still due, until everything has landed or midnight. Jamf School collects are continued too; a Jamf Protect-only workspace is not. The Automation screen shows "N of M sources done today" with Continue now, and the schedule reads In progress until the day's collect is done. A collect-and-report schedule writes its report on the day's first run and on the run that finishes the day, not on every piece in between. A fleet whose collect fits in the budget sees no change; lower `jamf_cli.run_budget_minutes` to spread a collect over smaller runs.
- Workspaces with Jamf Protect now collect two more Protect sources: the signature versions Protect publishes and the current agent installer version. Only the version numbers and dates are saved. They feed the Protect agents findings below. Reading the signature versions needs the *Threat definition versions* read permission on the Protect API client's role. On a jamf-cli too old for them (1.38 for signature versions, 1.35 for the installer), they are skipped with a line in the run log, and the run is not marked Partial.
- The Jamf Protect screen has a Protect agents card: how many Macs hold signatures older than the newest version Protect published at least a day ago, how many run an agent older than the installer Protect has offered for at least a day, and how many have been disconnected for more than a day, with Protect's reasons. A count that cannot be judged yet says why instead of showing 0. It replaces the line that compared signatures only with the newest version seen in the fleet, which read "none behind" when every Mac was behind.
- The HTML report has a Protect agents section with the same three counts, and Needs attention names each one that is above zero.
- Workspaces with Jamf Protect collect three more lists, from jamf-cli 1.38.0: analytic sets, removable storage control sets and prevent list sets. Only whether each set is used by a plan is saved, never a set or plan name. The Protect screen's Plans card and the Protect Plans tab (after the plan counts) show how many of each are used by no plan, as plain counts; a list that was not collected shows no row. Each list has its own switch in Data Sources.
- The daily summary records the three Protect agent counts, so Trends draws them over time and the Overview can show them as score cards. Alert rules can use `protect_signatures_behind_count`, `protect_agent_behind_count` and `protect_disconnected_count`; a count the app could not judge that day is left out, so it never fires as 0.
- The Jamf Protect screen's Plans card ends with two counts: plans with no USB control set and plans with no prevent list. They are counts only, with no colour, because whether a plan needs either is the organization's call. The prevent list count needs jamf-cli 1.37 or later and says so on older versions.
- A [Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro) guide: a read-only API role and client, the packages and install policy, the app's settings profile, pre-approving the background item, first launch, checking the install, updating and removal, with Jamf Pro screenshots.
- `application_management/jamf-reports-background-item.mobileconfig`, a Managed Login Items profile that approves the app's background item, so scheduled runs cannot be turned off in Login Items.
- Config Doctor lists what earlier versions left behind, without touching it: Jamf Pro backups on shared storage, `computers_*.csv` inventory exports, old diagnostic bundles in the workspace, and old LaunchAgent plists that can still run a schedule twice (with the commands to stop them). `csv-inbox` is now a warning on shared storage and says its files are inventory exports, and a workspace left under the root the command-line tool used before 2.11 is named when it holds more history than the one in use.
- Each chart in the workbook carries a short description for screen readers (the picture's alt text), such as "Line chart of fleet size over time, in Macs."
- A beta build says so: the sidebar footer, About and the diagnostic bundle show "beta" and the build number after the version, such as 3.0.0 beta (812).
- Trends groups its buttons under headings: Macs, each mobile platform, all mobile devices, Jamf Protect, Jamf Security Cloud, Server and Deployment.
- Each mobile platform has its own lines on Trends, from the first collect that recorded per-platform figures.
- The Overview can show one platform: a control in the header limits the Devices tile, the score cards and the mobile section to it, and names what it leaves out. The Jamf School Overview shows that platform's card alone. The choice lasts until you switch workspace or quit.
- A switch to leave unmanaged devices out of the app's figures: **Config > Output > Device scope > Leave unmanaged devices out** (`devices.exclude_unmanaged`, off by default, Jamf Pro and Jamf School). With it on, Macs and mobile devices whose managed flag is false leave the totals, shares, charts, scores and tiles in the daily summary, the Overview, Trends, the workbook and CSV folder, the HTML report and PDF and the alerts, and every one of those says how many it left out. A device with no readable managed state is kept and counted apart. The Devices list, Jamf binary missing, the enrollment safety net, Management Health and the weekly device scan keep seeing every Mac; the Devices list opens with a removable "Unmanaged devices left out" filter. Figures Jamf computes for the whole server and figures whose rows carry no device ID (agent coverage, mSCP compliance) keep counting every device. Trends and the alerts read a flip of the switch as a change of definition, never a fall in the fleet, and the daily summary records which basis each day was counted on. With the switch off nothing changes.
- Health Audit's tables sort when you click a column header, and clicking again reverses the order. Each table remembers its sort on this Mac. The findings table sorts by the name it shows, Severity sorts from Critical down instead of by its raw text, a count shown as a dash sorts last in both directions, and group IDs sort as numbers.
- Policies & Profiles (findings and failing profiles), Groups & Searches, Backups, Generated reports, Automation and the Jamf School Automated Device Enrollment table sort the same way: click a column header, click again to reverse, and each table remembers its sort on this Mac. Sizes, counts and dates sort by their value, not their text ("900 KB" comes before "1.1 MB"), a run that has not happened and a cell showing a dash sort last in both directions, and the tables open in the order they had before.
- Management settings show how many restricted-software records the Jamf Pro login can read: one line on the Health Audit's Management settings card and a Restricted software section in the Management Settings tab, collected with jamf-cli 1.38.0 or later. Only the count is saved, never a record's name. A login without the *Read Restricted Software* privilege sees "Not permitted" there, and the app still works.
- Data Sources can time how long a source takes to answer (jamf-cli 1.38.0 or later): tick up to five commands under Source timing (the list opens under Choose commands) and choose Time. Each runs once, read-only, and the result shows each command's calls, its slowest response, the total size and any retries. It is kept on this Mac, and the next diagnostic bundle includes the last result that was kept, with host names and ids removed (the card says when a run was not kept). A command that exits with an error or reads no call shows in amber, calls that got no reply are counted, and a command that read nothing does not replace the last saved result. A run does not start when config.yaml does not decode, asks again before each Jamf Protect or Jamf Security Cloud command whether the shared config still has that login confirmed on this Mac, and Time comes back by itself when a background run that held the lock ends. Removing a workspace removes its saved result first, and the workspace stays, with the error shown, when that result cannot be removed. A command that could not be started names no login, and the logins a result names are hidden in shared run logs.
- The first time a Mac opens a shared workspace, Config Doctor lists the values it took from `config.yaml` and is using: the webhook (with its detail level when that is `full`, and the heartbeat when it is on), a Protect login other than the workspace's own and the logo. One Confirm acknowledges them, and only while each value is still the one shown; a value that cannot be shown whole, such as one with hidden characters, is listed but has to be retyped in the app. A value that changes later shows as a changed key. The banner counts the values waiting for review beside the keys waiting to be confirmed, below failing or stale data.
- A switch in Config › Output keeps a copy of each run's reports (the ones named by the app, in the reports folder, not files you save from a panel), without the date in the name, in a `Latest` folder beside the dated files, so a dashboard or script can open one name that never changes. Only copies the app put there are replaced; anything else at those names is left alone and the run log says so. A replaced copy goes to the Trash where the disk has one. A file held open by a sync provider or a spreadsheet app can still leave a conflict copy, which the app cannot prevent.
- When a run replaces a copy in `Latest`, the old copy is now removed instead of sent to the Trash. Only a copy on the app's list that nobody changed is removed; an edited file, or a CSV folder you added a file to or removed one from, is left as it is and named in the run log.
- The app reads each file of the old `Latest` copy again, by its content, just before removing it. The removal is by name, so in a folder other people write to, a file swapped in at that last moment would be removed with it.
- Config Doctor can treat a workspace as shared on this Mac, and so can `jamf-reports treat-as-shared` (it lists what would be held and saves only with `--apply`). A folder other people reach in a way the app cannot see, such as File Sharing from this Mac or a sync tool that leaves no marker, looks local, so nothing was pinned there. The action lists what this Mac would hold and keep for review, and saves its first pin for that workspace: `config.yaml` is not changed, nothing is confirmed, and the pin stays on this Mac. Each Mac does it for itself, and it does not make runs coordinate between Macs.
- Config Doctor lists the hidden, half-copied backup folders that a workspace merge in an earlier version of the app left in a workspace's backups folder, with their count and size, and Move puts them into a new folder inside the merged folder beside your workspaces after you confirm. Nothing is deleted, a folder that cannot move stays where it is, and the row only shows folders that have not changed for an hour.
- Config Doctor can treat a workspace as shared on this Mac, and so can `jamf-reports treat-as-shared` (it lists what would be held and saves only with `--apply`). A folder other people reach in a way the app cannot see, such as File Sharing from this Mac or a sync tool that leaves no marker, looks local, so nothing was pinned there. The action lists what this Mac would hold and keep for review, and saves its first pin for that workspace: `config.yaml` is not changed and nothing is confirmed. It also says everything else the pin changes on this Mac, in the Config Doctor row, in the confirmation and in the command's printed list: held values apply to scheduled runs and the command line too, the Jamf Pro backup is held back (scheduled Jamf Pro backups that already ran here continue for up to 3 runs while `config.yaml` makes no choice) and the Jamf Protect backup skipped until you allow them in Backups, backup pruning deletes only backups this Mac wrote, and the removal of account names and purchasing details from snapshots saved before 2.12 no longer runs by itself after a collect (Config Doctor's Remove account names still does it when you choose it, unless something holds the removal back). Each Mac does it for itself, and it does not make runs coordinate between Macs. "Stop treating as shared…" (and `treat-as-shared --undo`, which lists what it releases and, with `--apply`, removes the pin only when no held value would take effect) takes the pin off again for a folder the app does not see as shared: it lists the held values that then take effect from `config.yaml`, and says that backups and pruning treat the folder as local again, so pruning deletes the oldest scheduled backups beyond the newest 10 whoever wrote them, and that the next collect can remove account names and purchasing details from snapshots saved before 2.12 again when the folders are local, unless something else holds the removal back (it cannot be undone; to keep those in this workspace, set `jamf_cli.keep_account_names` to `true` first).
- A workbook sheet whose data was saved flat in the data folder (a `<name>_<date>.json` file) now shows "Data as of: <date>" in its subtitle, as a sheet built from a snapshot folder always did, Executive Summary and Security Posture among them. Before, those sheets showed no date for the data.
- Needs attention now says when a scheduled Jamf Pro backup has stopped arriving: the newest backup kept is older than two of the schedule's intervals (14 days for a weekly one, 2 for a daily one), or none is kept after a run. It counts the backups in the workspace's folder, so another Mac's backup of a shared workspace counts too. A workspace with only Jamf Protect or Jamf School, or one where you turned Jamf Pro backups off on shared storage, has none to expect and is not listed. Every workspace is checked, whichever one is open.
- With a webhook set, the background item now sends a card when a workspace's scheduled Jamf Pro backup has stopped arriving, so you are told with the app closed. It is sent once for each time backups stop, not every day, and again only after a newer backup was kept and backups stopped again.
- A warning when the background item has not run scheduled work, is turned off or not set up, or what it needs cannot be read or written: in the app's health strip, Automation screen and Config Doctor, in `jamf-reports check` (finding id `automation.background_item`, severity `warn`, exit status unchanged) and in `jamf-reports schedules list`. For a stuck item it says to restart the Mac and then open Junco; for one that is off, to turn Junco on under Login Items; for one that is not set up, to open Junco. If nobody opens the app or runs a command, nothing can report a stuck item; a missed daily heartbeat (off by default) is the one signal that works unattended. After a package install, scheduled runs go on through the link at the old name, across a restart too, while that link is in place; if you dragged Junco in and removed the old app, open Junco before you restart the Mac.

### Changed
- The workbook's Management Health tab no longer says "No Mac shows an enrollment safety net finding." when the prestage check was not judged. With no Mac listed there, it says "Macs that started setup in the last 30 days and have no Jamf Pro record: none found".
- When the computer prestage scope was never collected, the Health Audit card and the workbook's Management Health tab now say "Not judged: Computer prestage scope is not collected" in place of "Not judged: Computer prestage scope could not be read".
- Some dates that followed UTC are now the day on the Mac that shows the screen or makes the report, so an evening or early morning event can show another date. In the workbook: push dates on Management Health, "no longer measured" dates on Server and Admin Health, "As of" dates on Action Logs and the last change on Management Settings. On Health Audit: "no longer measured" dates and failed enrollment sync dates. On Health Audit and Management Health: the days in the Enrollment safety net's "Not judged" lines. In the HTML report: Protect alerts and failed enrollment syncs. In Config Doctor and `jamf-reports check`: old inventory exports and Jamf Pro backups on shared storage. Workbook times that end in Z stay in UTC.
- The Health Audit's "Deployments and patch policies" card and the HTML report's section of that name now count the patch policies whose target package was not checked ("Target package not checked: 3 policies"), apart from those that are not enabled, whether or not any policy is listed as "Cannot patch". Where a policy is on, no patch titles are saved and no collect of them has failed, as on a Platform API profile, with jamf-cli 1.35 to 1.37 or with the title source turned off from the start, the line reads "Target package not checked: patch titles are not collected" in place of the count.
- A patch policy is no longer reported as one that can never install when the latest collect of the patch titles failed. For each enabled patch policy the workbook's "Target package" cell then reads "Not judged: title configurations could not be collected", in place of "Has package", "No package" or another answer from titles saved that day, of "Not judged: title configurations not from the same day" for titles from an earlier day, or of "Not judged: title configurations could not be read" with none saved, and the card and the HTML report count the policy as not checked. A saved titles file that cannot be read still reads "could not be read".
- The Enrollment safety net no longer lists or counts a Mac that Jamf Pro has no record of when its enrollment profile was pushed less than an hour before the inventory was saved, since it may still be enrolling. A later inventory judges it. The app collects the inventory every two days unless you refresh it, so a Mac that did not finish enrolling can take about two days to appear, or longer when collects run less often. Until then the Enrollment safety net does not list or count that Mac, and can still say that no Mac shows a finding.
- The Settings card for a diagnostic bundle now says that it replaces the credentials and device details the app recognizes, what the zip can still name, and to read it before you post it. `junco diagnostic-bundle` says so too, in its help and on standard error on each run; standard output is still the path alone.
- The saved lists of scripts and computer extension attributes no longer include script text. Files saved by earlier versions are not changed.
- A backup where jamf-cli reports success but leaves a list of what it could not export is now a partial one: it reads Failed, sends the failure card and exits 7, from a schedule and from `jamf-reports backup`; its `manifest.json` records the Jamf Pro part as partial with exit code 7, and the Backups screen shows a partial failure. Before, it read OK and exited 0.
- Every backup's `manifest.json` now records the Jamf Pro result under `products.pro`. Before, only a workspace with Jamf Protect connected, or a backup that left Jamf Pro out, had it.
- `jamf-reports schedules run` now exits 7 and prints a `[partial]` line for a run that stops with sources still to collect; it exited 0 before.
- A scheduled run that stops with sources still to collect, and that nothing will continue (a **Run now**, a `--scheduled-run` from your own scheduler, or one that **Refresh all** took over), now reads Partial, exits 7 instead of 0, and says on its webhook card how many sources were not collected. A collect that the background item will continue still sends one card, when it is finished. This replaces the known limit that a run stopped for a full refresh of its workspace read OK and sent its success card.
- Backup clean-up no longer removes the newest backup with a complete Jamf Pro export, or the newest with a complete Jamf Protect export, however many partial ones follow; it is kept beside the ten when it is older than them. Clean-up also keeps the backups it cannot judge that no complete Jamf Pro backup is newer than, which includes those an earlier version made without a Jamf Protect part. A backup whose files have not all arrived yet, as in a folder still syncing, is not removed while it may be the newest complete one. A partial backup's failure card and log, scheduled or from the command line, now name the newest complete one.
- A scheduled run or catch-up from the background item now runs even when a full collection already ran earlier that day, after a manual collect too; each source is still fetched again only when it is due, except on a Jamf Protect-only workspace and for a Jamf School **Refresh + Generate** schedule, which fetch everything. Before, a schedule that collects every tier could be skipped and still report that it had finished. The same applies to `--scheduled-run`, for admins who run it from their own scheduler. Run now is unchanged.
- The app file is now `/Applications/Junco.app`, and the download names begin `Junco-`. The installer package renames an installed `JamfReports.app`, so one app remains and scheduled runs go on. A script or policy that names the old path needs the new one. After a drag install, the Automation screen names the old copy and can move it to the Trash.
- Each finding in `jamf-reports check --json` now carries a `reason` key: `null`, except on the background item's finding, where it is `not_starting`, `not_allowed`, `not_registered`, `record_unreadable`, `record_not_writable`, `schedules_unreadable` or `login_items_no_answer`. A script that expects exactly five keys in a finding needs the sixth.
- The package leaves a link at the old app name, which Junco removes when an administrator who has had scheduled runs set up opens it, or runs a `jamf-reports` command other than `verify`, help and `--version` from the new path. From then on a script or policy that calls anything inside `JamfReports.app` fails: change the app name in its path and keep the rest. The link stays where the app sees that another account has used it or cannot look into a home folder, and while the `jamf-reports` command or a file in that account's `~/Library/LaunchAgents` still uses the old name. An account with a workspace folder of its own, or a home outside `/Users`, is not seen. Once the link goes, its scheduled runs stop: open Junco in that account, then restart the Mac.
- Known limit: do not remove `/Applications/JamfReports.app`, by hand or from a script, before Junco has been opened once in each account that has scheduled runs. If it is removed first, those runs stop and nothing says so until Junco is opened in that account; open it, then restart the Mac. With nobody at the Mac, a missed daily heartbeat is the only signal.
- Known limit: In rare cases an install finishes without the link at the old app name; open Junco in each account with scheduled runs, then restart the Mac.
- Known limit: the app waits before it says scheduled runs are not starting, but `jamf-reports check` and `schedules list` do not. In the first minutes after a Mac starts or wakes they can say so when the first run is only not due yet; act when two runs at least fifteen minutes apart both report it. While the app window is open it keeps what it last saw of Login Items and the schedules until its next look, where `check` reads them again.
- Known limit: The installer expects nothing else to change the Applications folder while it runs.
- Known limit: a script that still runs the app's own path under the old name makes the next command set the background item up again.
- Known limit: a background item that starts once when it is set up and never wakes again can stay unreported until ten minutes have passed.
- Known limit: if the `jamf-reports` command is not found after an install, choose **Settings → Command-line tool → Install command-line tool**.
- Installing a 3.0 package again removes a `JamfReports.app` that is back beside `Junco.app`, for example after 2.12.0 was installed again, and leaves a link at the old name so scheduled runs go on. A copy you put back on purpose is removed too. A copy that is running stays until a later install.
- The program inside the app is now `Contents/MacOS/Junco`, so it runs as `Junco`: change a rule that finds it by name, such as `pgrep`, `pkill`, a log filter or an allow-list keyed on the file name or path. The old path, `Contents/MacOS/JamfReports`, is a link to it and keeps working, and the signing identity is unchanged. A copy that turns that link into a file breaks the app's signature. **Install command-line tool** moves an earlier `jamf-reports` link to the new program.
- The app is now called Junco: in the menu bar, the Finder, the installer and on screen, and in what it writes: report titles and footers, the workbook's title cell and application property, the run manifest's `generator`, each report's `.manifest.txt` `generator:` line, run log messages and webhook cards. A rule or filter keyed on the old text needs the new one. On a Mac that already ran it, Login Items may still list it as JamfReports. Identifiers, folders, the `jamf-reports` command and `jamf_report_` file names do not change.
- The command is now `junco`. `jamf-reports` keeps working until 4.0. After a drag install, or where the package left the old app in place, a `jamf-reports` you already had can still start the 2.12 copy, or nothing once that copy is gone, until **Install command-line tool** in Settings points it at Junco. Where it starts 3.0, or the program is run by its old file name inside the app, `Contents/MacOS/JamfReports`, its command-line help and messages call the command `jamf-reports`; the commands for this tool that the app's window shows for copying begin with `junco`. What the command writes and the exit code it gives are 3.0's under either name, so they can differ from 2.12's: the product name, for one, reads Junco. **Install command-line tool** in Settings makes both names, each on its own, so a name that belongs to another tool is left alone and the other is still made.
- A package that updates an earlier `jamf-reports` command also adds `junco` beside it, where nothing has that name and `/usr/local` and `/usr/local/bin` are owned by root, with no write permission for group or others. If `junco` is missing after an install, choose **Settings → Command-line tool → Install command-line tool**.
- A Mac without the command gets none from the package or from a drag install. Use **Install command-line tool** in Settings, or the program's full path, `/Applications/Junco.app/Contents/MacOS/Junco`.
- Commands the app shows for copying now begin with `junco`. A Mac that has only `jamf-reports`, for example one upgraded by dragging the new app over 2.x, does not find them until you choose **Install command-line tool** in Settings; until then, use the program's full path, `/Applications/Junco.app/Contents/MacOS/Junco`, in place of `junco`.
- A run started as `junco`, or by the program's own path, `Contents/MacOS/Junco`, names `junco` in its help and messages.
- Known limit: if installing the package over an older copy was cut short, `jamf-reports` can still start 2.12 while `junco` starts the new version. Choose **Install command-line tool** in Settings to point both at the new one.
- The app's own requests now identify as `Junco` alone and no longer say which languages the Mac uses (`Accept-Language: *`). A proxy or gateway rule keyed on the old text needs the new one. Update check and the jamf-cli release check and download: were `JamfReports` with the Mac's languages. Timestamp request: was `JamfReports`. Webhook and heartbeat posts and the SOFA feed: set no `User-Agent` of their own, so they carried the system's default, with the Mac's languages.
- The example settings profile and the debug logging profile have new display names: `Junco settings` (was `Jamf Reports settings`) and `Junco — Debug Logging` (was `JamfReports — Debug Logging`). Their identifiers are unchanged. A group or search keyed on the old profile name can miss a profile deployed from the new file.
- Dismiss on the Needs attention banner hides only the items the banner names. Those it only counted ("+2 more") stay and are named next.
- A workspace with only a Jamf Protect login (this Mac has confirmed the `profiles.protect` change) now gets a workbook of the Cover and the six Protect tabs. Before, it also got Compliance Posture, Patch Velocity and OS Currency, which hold nothing without Jamf Pro, and an empty Charts tab when charts were on. The Cover no longer says "Enrolled Devices: see Fleet Overview sheet", and a `sheets.only` list that names only Jamf Pro tabs is ignored with a warning in the run log, as it is for a Jamf School workbook. Config Doctor checks `sheets` names against the Protect-only tabs. A workspace not yet confirmed keeps the full workbook.
- When a run reuses a report's file name (`output.timestamp_outputs` off, or `--output` naming the same file) and the earlier CSV folder holds a file the new one does not have, that folder now goes to the Trash and the run log names the files. It was deleted with everything in it. Where it cannot go to the Trash, as on some network volumes, it stays as it is and the new folder is not written. A CSV of yours named like one of the workbook's tabs is still replaced. The archive folder follows the same rule. A CSV folder now goes there as a copy, and the original is removed only once the copy is in place and nothing in it has changed: on a drive that cannot clone files this needs room for one more copy for a moment, and without that room the folder stays in the reports folder and the run log says so.
- An earlier CSV folder the app could not finish replacing, or that got a file at that moment, stays beside the new one as `<name>_csv.recovered-<number>`, listed in Reports as "CSV folder (kept)". On a network share that went away meanwhile it could be deleted a day later, with that file. Look for files of your own in it, then remove it by hand. A file of yours, not a folder, that has the CSV folder's name is kept the same way; it was deleted.
- CSV folders of a Jamf School report are listed in Reports as "CSV folder", no longer as "Jamf School workbook".
- A network share can remove a file and then refuse to put the new one in its place. The app then deleted the new one too, so a workbook, a run manifest or `config.yaml` could be lost. It now tries once more, and if that fails too it keeps the new file as `<name>.recovered-<number>` and the error names it; Run History gives the cause. If the share refuses that name too, the new file stays in the same folder as a hidden file for at least a day, and the error says how its name starts: rename it before then. A share that puts the file in place but reports an error no longer makes the run fail.
- An archived report, or a file that belongs to it, is replaced only by the step that puts the new one in its place. It was deleted first, so a move that then failed left none in the archive. With the archive on another drive, the workbook, the HTML file with its name and its CSV folder are copied there, and each original is removed only once the copy reads the same. A run's PDF and CSV files, and an HTML file with another name, are moved without this comparison: a change made to the original while it is being copied is not carried over, and an archive drive that drops out meanwhile can leave a cut-off file under the real name. The original then stays in the reports folder. An archive folder that is the reports folder itself, reached through a second mount of the same share, is now recognized: the report and its CSV folder stay, and the run log says why.
- Before an archived CSV folder leaves the reports folder, each of its files is compared with the archive's copy, not only by size and date; if one differs, the folder stays and the run log says so. Both copies are read once more for this, which takes longer when they are on a network share.
- `jamf-reports generate --csv-folder` exits 7 (partial), not 0, when it cannot write the CSV folder, and its Run History row and webhook card say Partial. The workbook is written either way and its path is still printed, so a script that checks for 0 should accept 7 too, or look for the `[warn] CSV folder not written` line. The `output.csv_folder` setting is unchanged: that line in the log, and exit 0.
- `jamf-reports backup` exits 7 (partial), not 0, on shared or synced storage while nobody has chosen whether Jamf Pro may be backed up there (`backup.pro_on_synced_storage` is not set): from the first run in a workspace with no earlier scheduled backup, and after the three runs that still back it up in one that had them. Set to `false`, it exits 0. A scheduled backup ends as partial in the same cases.
- The workbook of a workspace this Mac accepted as Jamf Protect only holds the Cover and the Protect tabs also while its Protect login waits for your answer, or while this Mac cannot read its record of the accepted settings. Before, it also got Compliance Posture, Patch Velocity and OS Currency, with no Jamf Pro data behind them.
- A run now ends partial (exit 7), not clean, when the newest audit or Platform audit snapshot is there but cannot be read: it holds `null`, is cut off, is not a list of findings, or was refused (too large, or no read permission). The Audit Summary tab is still written with the findings that could be read and the note that the audit or the Platform checks were not read, except that a refused main audit leaves no tab. An audit that was never collected still ends clean.

- With jamf-cli 1.40 a collect read that times out is tried again by jamf-cli, up to two more times; short lookups (a device page, per-device scans, server-health and patch-definition reads) are not, so they report a timeout as before. Source timing counts those retries and times a retried call from its first request.
- A collect, report, backup, health audit, group analysis or scheduled run now asks macOS not to put the Mac to sleep from idleness while it runs, and lets go when it ends (also when it fails or is stopped), so a run that starts while the Mac is awake is no longer cut short by it dozing off. The display may still sleep. This does not wake a sleeping Mac or stop a closed lid from sleeping it; the Scheduling wiki page shows how to schedule a wake with `pmset repeat`. `pmset -g assertions` lists the request while a run is going.
- A run through a linked folder now says so in the run log, the schedule row and Config Doctor.
- A run through a linked folder keeps its run record, and says the folder is linked in the run log, the schedule row and Config Doctor.
- The daily permission sweep now says so and runs again at the next launch when it cannot list the workspaces folder, or cannot search or look inside a folder in it, instead of being marked done. Before, a folder it could not search was skipped and the sweep marked done, so that folder's own sweep never ran once access returned.
- A failure scan that is there but cannot be read is now said, not shown as no failures: the Patch Failures and Update Failures sheets hold one sentence ("The failure scan could not be read, so failures are not listed. Collect again to refresh it.") where they were left out or empty, and the HTML report's Recent failures section, its headline and its needs-attention list name the patch or update scan. The Update Status sheet gains a Total Plans row under Total Devices: the plan count, or a dash when the file has no plan total, which no longer reads as no plans and no update data.
- The HTML report now says an update failure scan could not be read when its file is not in the shape the Updates screen reads (a summary with no failure list, or flat rows with no envelope), as the workbook does, and a patch or update failure scan saved under another folder name is listed under one name, so a weekly scan is no longer listed as stale for its age.
- Leaving demo mode with automation on registers the background item when it is not registered yet, as a launch does, so scheduled runs start without a visit to the Automation screen.
- A `config.yaml` the app cannot read (not valid YAML, not UTF-8, over 4 MB, a link, or a `shared_workspace.enabled` that is neither `true`, `false` nor empty) now counts as a shared workspace for the shared-settings check on each Mac, as it already did for backup pruning and Remove account names. When the file could not be read, Config Doctor shows one row that says why (missing, larger than the app reads, not a regular file, a link, not UTF-8 or not allowed to read, or not valid YAML) and how to repair it, with no Confirm button; the strip above every screen, the run log and `jamf-reports check` say the same reason, and runs that need the file stop until it reads again while every shared setting uses its safe value. `jamf-reports check --json` no longer lists the shared-config finding for a file that could not be read.
- On a shared workspace the report file prefix (`output.file_prefix`) is now one of the settings each Mac pins. A prefix changed in the shared `config.yaml` waits for a Confirm in Config Doctor, and until then shared logs and diagnostic bundles on this Mac keep hiding the prefix it was set up with as well as the new one. A workspace already on shared storage pins its current prefix the first time it runs after this update, with nothing to confirm; a prefix you save in Config on this Mac is confirmed by the save.
- On a shared workspace the product (Jamf Pro, Jamf School or Jamf Protect only) is now one of the settings each Mac pins. When a teammate edits `config.yaml` so the workspace becomes another product, this Mac keeps running as the product it had, Config Doctor lists the change as "product" with a Confirm, and runs, reports and backups follow the new product once you confirm. A Jamf Pro command is still refused for a login that jamf-cli reports as Jamf School, so a changed workspace does not start failing every day. A workspace a teammate turns into a Jamf Protect-only one needs two Confirms, the product and the Protect login. A workspace already on shared storage pins its current product the first time it runs after this update, with nothing to confirm; setting up Jamf School here, or creating a workspace here, confirms the product on this Mac. A workspace that is not shared follows its file as before.
- A run that matches Jamf Protect and Jamf Security Cloud against the Mac inventory now reads the Mac inventory file once instead of two or three times, which takes several seconds off the end of a run on a fleet of 12,000 Macs.
- Offline Outreach no longer files a Mac with no usable check-in date, or one dated in the future, under Recent. Recent now holds the Macs in contact, the same ones the Overview's Active card and the Executive Summary count, the four tiles add up to the total in the header, and the header says how many Macs are in no tier. In the exported CSV those Macs keep their rows with the Stale Tier "Not counted" where they read "Recent" before, so a script that filters on Stale Tier sees a new value.
- **Workbook and report layout, for anything that reads them automatically.** The period report's Daily detail sheet gets a "Measured differently" column after its metric columns, and the HTML report's daily values table gets the same column and a sentence under the trend chart; each is written only when a figure was counted over other devices or by another rule on some day, so a report with no such day is unchanged. Values stay numbers and no metric column moves. The footnote on the workbook's Fleet Trend and Charts sheets, and the HTML chart's description, now read as one clause for each day a line changed. If a tool reads these reports, check it against a new one.
- Saving settings is refused when the workspaces folder is a symbolic link, or is reached through one (a link above it, or one inside a chain of links), that sits in or leads to a shared or synced folder, where another Mac could change where the link points. Before, the save went through the link. Nothing is written, and the message shows the whole path of the link and where it leads, and says to choose the folder again in Settings under Workspace location, or, where an administrator sets the location, to ask them to point it at the right folder directly. A symbolic link on a local disk, or a chain of them, still works, and a link to a folder on an external disk the system reports as local counts as a local disk; a link to a network share, or to a mounted volume the app cannot identify, is refused. The link check on one workspace's own folder is stricter: any link into a mounted volume is refused there. Creating a workspace, restoring a workspace's default config.yaml and the scaffold command for a workspace are refused in the same way, before anything is written or a folder's permissions are changed. When that folder is why a workspace's profile name could not be recorded, the message says so, and the reason a log line, run record or webhook card gives for a refused link names no folder path (a few other lines, such as the one for a profile name that could not be recorded, still name the workspace folder).
- Do not collect into a workspace with an older build once it holds days written by this one, or keep a copy of its daily summaries first: a build that does not know the management shares drops them when it rebuilds the same day's summary, and this build in turn keeps only the summary fields it knows.
- A metric alert over the Jamf Protect match, the Jamf Security Cloud match or one of the four mobile shares now names the devices behind the percentage, as the management alerts do: "0% (0 of 1 reporting device)".
- The Management Health tab and the HTML report's management lines count a Mac whose Jamf Pro computer list has two rows with one Jamf ID once, as the Health Audit's Management health card already did, so their counts move only for a fleet with such Macs; no column or heading changes. A Mac whose two rows disagree about its management facts is left out of the counts that read those facts and shows as "Not reported" in the tab's on and off counts. A row that fits more than one Mac is left out of those counts too, and the run log says how many rows. The HTML report's "Macs to follow up" list shows such a Mac once, with the row that checked in last, and two Macs that share a Jamf ID but not a serial keep their own findings.
- A Mac whose rows in the Jamf Pro computer list disagree about its management facts, or about whether its disk is hardware-encrypted, stays unknown whatever the order of the rows. With three rows, a third that agreed with one of the first two used to bring that answer back, so the Mac could count as user-approved, or not, by row order. Rows that agree still count once.
- A Jamf Protect or Jamf Security Cloud match share that a run did not measure (it could not, or it landed no rows for it) and kept from earlier the same day no longer triggers a "below", "above" or drop alert as if the run had just measured it. The alert waits for a run that measures the share, also when an earlier card for it failed to send: a run that does not measure it sends nothing, and the first run that does sends it. The kept figure still counts as the earlier day's starting point for a drop rule. Trends and the reports show the share as before.
- A drop alert (`drops_more_than`) whose `lookback_days` is below 1 or above 3650 is now ignored and Config Doctor names it. Below 1 it used to compare against the day before; above ten years it could never find a prior. Leave the key out for the default of 7 days; `below` and `above` rules do not read it.
- Metric alerts and the success digest read the day dated today, not simply the newest stored summary. A summary dated after today (a clock that ran ahead on another Mac, or a stray file) no longer stops the alerts for the run or hides today's changes; the run log names it.
- **A link planted where the newest mobile device list belongs is reported as unreadable to the Jamf Protect and Security Cloud match and the Devices list, not as no mobile devices.** A link at the newest stamp of the mobile list (or the older inventory file the rows came from) was skipped: with nothing else on disk the tenant read as having no mobile devices, and beside an older file that file stood in without a word. The match now leaves the mobile devices out and says the list cannot be read, as it does for any other unreadable file. The Audit's Mobile Devices card, the HTML report's mobile section and the mobile workbook sheets say the same (next entry).
- **An unreadable mobile device list is said so on the Audit's Mobile Devices card, in the HTML report and in the workbook, not read as no mobile devices or as no snapshot.** The card says the list could not be read in place of the findings it cannot make, and the HTML report's mobile section says so where it said the snapshot lists no devices. In the workbook the Mobile Inventory and Mobile Supervision Status sheets are still left out when no device row can be read, and the run log now says the list could not be read (it said no cached snapshot was found). For anyone reading the workbook by machine: the Mobile Fleet Summary sheet, when only the mobile profile list can be read, gains one row, "Mobile Device List" in column A and "List could not be read" in column B, beside its profile count; no sheet holds a device count of 0 in this case. On the OS Currency sheet the iOS, tvOS and visionOS rows show a dash in Fleet On Latest, Fleet Behind and % On Latest instead of 0 and 0, with a `[warn]` line in the run log. A list over the size limit keeps its message that names the size. The HTML and workbook wording stays English. Rows that stand in from an older file beside a list that could not be read still show those rows, as before.
- In the workbook, the Actively Exploited CVEs column on the OS Currency sheet can hold a dash (—) instead of a number: the SOFA feed gives no list of exploited vulnerabilities for that release, where the cell read 0 before. Anything that reads the column as numbers needs to allow for it. The HTML report's CVEs Exploited column shows the same dash.
- In the workbook, a damaged mobile device list no longer puts rows with empty names and serial numbers on the Mobile Inventory sheet, or counts those rows on the other mobile sheets. It is treated like any other list that cannot be read, so the Mobile Inventory and Mobile Supervision Status sheets are left out when no other file gives device rows.
- **Offline Outreach tiers a Mac the way the Devices list does.** Each Mac is judged from its check-in date at the date of the computers snapshot, not from a day count taken when the file was read. A Mac whose check-in is later than that snapshot is in no tier on either screen (Outreach counts it apart as having no usable date; before, it could land under Recent), and the Days Since column and the copied CSV count from the same date as the tiers.
- **Outreach's Days Since cell says what it means to a screen reader and in every language.** A Mac that never had the counted date was read aloud as "never days since check-in", a Mac with no date as "- days since check-in", and the word "never" stayed English whatever the language. The cell now shows Never, a day count or a dash, and speaks "Never", the day count with its source date, or "Unknown". The copied CSV is unchanged.
- **The Executive Summary's stale-tier rows name the stale threshold's own ranges.** With `thresholds.stale_device_days` set to something other than 30, the four tier rows used to say 0–30d, 31–90d, 91–180d and 180d+ beside counts that were already bucketed by the threshold. At 14 they now read Recent (0–14d), Stale — Offline (15–42d), Stale — Inactive (43–84d) and Stale — Dormant (84d+), and the AI summary prompt names the same ranges. At the default of 30 the rows are unchanged.
- **A group's Security Score is not averaged across different definitions.** Where the workspaces that scored a day were scored with different factors or weights, the group has no Security Score for it, instead of a blend no workspace was scored on. On the Fleet Trend sheet the Security Score cell reads "—" and the chart has no point that day; the line returns, with a "Measured differently" marker, on the first day the workspaces agree, and a note under the table and the chart names the days (two, then a count) and the cause. A group scored differently for good draws no Security Score line, its column reads "—" on every row, and the note points to each workspace's own Trends. The group's current Security Score follows the same rule: the Fleet Summary's Security Score row reads "—" in Current, Previous and Δ (never 0), the Security Posture sheet's cell reads "—" with a note under the table, and the group CSV's Security Score line reads "—". The note says the workspaces are scored on different factors or weights or, where they differ only in how "Checked in" counts, that they count it two ways. A group on one definition is unchanged.
- **A group's current Patch % is not averaged across different definitions either.** Where the workspaces that report it recorded patch compliance on different definitions (the per-title mean before 2.9, the device-weighted share after), the Fleet Summary's Patch % row reads "—" in Current, Previous and Δ (never a blend), the Security Posture sheet's Patch % cell reads "—" with a note under the table, and the group CSV's Patch % line reads "—"; each says the workspaces recorded it on different definitions. The Fleet Trend already left that day out. A group on one definition is unchanged.
- **The Fleet Trend says why a group's Patch % has no point on some days.** Where the workspaces that report patch compliance recorded it on different definitions (a mean across patch titles before 2.9, per device since), the chart has no patch point that day, as for the Security Score; the footnote, the note under the table and the chart's description for a screen reader now name the days (two, then a count) and the cause. A group whose workspaces measured it differently for good draws no Patch % line, and the note points to each workspace's own Trends. A group on one definition is unchanged.
- The Jamf School Stale tile reads "—" with "No check-in dates reported" where no device has a check-in date, instead of 0, and its link to the Devices list is off, as the Managed and Supervised tiles' are with no figure. Where some devices have a date the count is unchanged and the tile adds how many have none, since a device with no check-in is neither stale nor fresh. A School day whose Macs have no check-in dates records no stale count instead of 0.
- The Jamf School history backfill no longer lets a saved empty list (`null` or `[]`) take a day's place: the day's older snapshot with devices is used, and an empty one does not count against the 400 days it fills. A day whose only snapshot is empty still gets no summary.
- The period report's Daily detail note compares a figure with the previous measured day, as its trend line is, and says so where a day could not be counted at all (instead of reading "counted over other devices").
- The change log reads a Jamf School or Jamf Pro devices file that holds `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`, read the same way) as a day with no devices, as the Devices list does, instead of "not compared (unreadable)". A file that is no list at all stays unreadable. A day with no devices after a day with some, or the reverse, is marked as a large change at any fleet size, as a partial collect is, so the devices that come back are not read as new, and Fleet Drift's large-change prompt follows the same rule.
- A workbook tab left out because its newest saved snapshot was refused (a folder where the file should be, a link, a file that could not be read) now says so on its skip line, and the run log adds a warning naming the snapshot and the reason in fixed words (no folder path, no link destination), instead of "No cached snapshot found", as a snapshot over the size limit already did. The Jamf School workbook now gets the same warning, and the Needs attention item, for a snapshot over the size limit, and a PDF report no longer lists snapshots an earlier report left out. The tab stays skipped, not a partial run, and the HTML report's list of what it left out still names size refusals only.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read, and the Audit screen shows a `null` newest audit or group analysis as one that has not run, as it does a damaged file, never as the older audit or as checks that completed with no findings.
- A workbook tab left out because its newest saved snapshot was refused (a folder where the file should be, a link, a file that could not be read) now says so on its skip line, and the run log adds a warning naming the snapshot and the reason in fixed words (no folder path, no link destination), instead of "No cached snapshot found", as a snapshot over the size limit already did. The Jamf School workbook now gets the same warning, and the Needs attention item, for a snapshot over the size limit, and a PDF report no longer lists snapshots an earlier report left out. The tab stays skipped, not a partial run. A snapshot saved as a file beside the kind folders, or under the other name a tab reads it by, is named by its own kind, not by the data folder or the tab's first name, and the run that ends with nothing to write says which snapshot it could not read instead of asking for a collect.
- The HTML report now says when the newest saved snapshot it picked for a section was refused (a folder where the file should be, a link, a file that could not be read, or one over the size limit), instead of showing an empty section or "no snapshot found". The Audit section says the audit was not read, Agent health gives the reason, the list of what the report left out names the snapshot, and the run log names it by the kind the report asked for even when the file's own name carries other text. The error of a run that found nothing to read keeps the refusal it saw and shows the data folder on one line.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Platform audit and Protect alerts sections, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's newest saved audit, Platform audit, unused-group and group-count snapshots. Before, a `null` file failed its workbook tab with "unexpected error", made the Platform audit say its checks were not read, kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable, and made the Audit screen skip a newest audit that held `null` and show the older one, with its older date, as the current audit. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Health Audit duplicate serials, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. The Groups screen reads an Analyze Groups result of `null` as no unused groups. A file that is not JSON, or a status, settings, patch failure, security risk or device scan file the app wrote, stays unreadable.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read. The Audit screen says a `null` newest audit or group analysis could not be read, and still lists an audit's Platform checks, instead of showing "Last audit: Never", the older snapshot or checks that completed with no findings. The HTML report's Security summary line and audit section say the audit snapshot was not read, not "0 audit findings", and so do they for a newest audit that is truncated or not a list. A truncated newest file is skipped on the Audit screen as before, which then shows the older snapshot under its own date; the HTML report reads the newest file only.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read. The Audit screen says a `null` newest audit or group analysis could not be read, and still lists an audit's Platform checks, instead of showing "Last audit: Never", the older snapshot or checks that completed with no findings. The HTML report's Security summary line and audit section say the audit snapshot was not read, not "0 audit findings", and so do they for a newest audit that is truncated or not a list; the workbook's Audit Summary tab says it for one that is an object or not a list of findings, where it used to show an empty tab. A truncated newest file is skipped on the Audit screen as before, which then shows the older snapshot under its own date; the HTML report reads the newest file only.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read. The Audit screen says a `null` newest audit or group analysis could not be read, and still lists an audit's Platform checks, instead of showing "Last audit: Never", the older snapshot or checks that completed with no findings. The HTML report's audit section says the audit snapshot was not read, without the "no audit findings in the snapshot" it used to add, and its Security summary line says so too when only the Platform checks have findings, not a count that reads as a whole audit; both say it for a newest audit that is truncated or not a list. The workbook's Audit Summary tab says it for one that is an object or not a list of findings, where it used to show an empty tab. A truncated newest file is skipped on the Audit screen as before, which then shows the older snapshot under its own date; the HTML report reads the newest file only.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read. The Audit screen says a `null` newest audit or group analysis could not be read, and still lists an audit's Platform checks, instead of showing "Last audit: Never", the older snapshot or checks that completed with no findings. The HTML report's audit section says the audit snapshot was not read, without the "no audit findings in the snapshot" it used to add, and its Security summary line says so too when only the Platform checks have findings, not a count that reads as a whole audit; both say it for a newest audit that is truncated or not a list. The workbook's Audit Summary tab says it for one that is an object or not a list of findings, where it used to show an empty tab. A truncated newest file is skipped on the Audit screen as before, which then shows the older snapshot under its own date; the HTML report reads the newest file only. The launch check that refreshes an old audit now also replaces a newest audit that cannot be read, instead of treating it as fresh until it is two days old.
- A saved or printed list that holds only `null` (what Jamf School's jamf-cli prints for an empty list; Jamf Pro's computer list prints `[]`) now reads as no rows, as `[]` does, in the workbook and HTML report loaders, the Protect alerts section, the Needs attention enrollment check, the fleet-side and site-limited-login checks, the inventory CSV export, and the patch title and compliance benchmark lists a collect reads, and the Audit screen's group-count snapshot. Before, a `null` file failed its workbook tab with "unexpected error", kept a side with no Macs collecting, and made a collect call a benchmark or patch title list unreadable. The lists the screens and the daily summary decode themselves read `null` the same way: Protect, Mobile and Jamf School devices, Patch, Security, Compliance, Groups, Extension Attributes, Policy Health and OS Updates, the summary's security, inventory, compliance and patch inputs, and the extension attribute results. Before, each called the file unreadable or left its figure out; an inventory summary holding `null` no longer draws the OS chart's fallback bars, as `[]` never did. A file that is not JSON, or a status, settings, patch failure, security risk, device scan or benchmark file the app wrote, stays unreadable, and so does a saved audit, Platform audit, duplicate serials or Analyze Groups file that holds `null`, since none of those commands has been seen printing `null` for an empty list. A `null` failure scan is now said to be unreadable on its tab, in the HTML report and in the Devices table, and a `null` audit fails the Audit Summary tab and is named as not read in the HTML audit section, instead of reading as no failures or no findings. Duplicate serials says it could not be read. The Audit screen says a `null` newest audit or group analysis could not be read, and still lists an audit's Platform checks, instead of showing "Last audit: Never", the older snapshot or checks that completed with no findings. The HTML report's audit section says the audit snapshot was not read, without the "no audit findings in the snapshot" it used to add, and its Security summary line says so too when only the Platform checks have findings, not a count that reads as a whole audit; both say it for a newest audit that is truncated or not a list. The workbook's Audit Summary tab says it for one that is an object or not a list of findings, where it used to show an empty tab. A truncated newest file is skipped on the Audit screen as before, which then shows the older snapshot under its own date; the HTML report reads the newest file only. The HTML report's Needs attention list names an audit that could not be read, and the launch check that refreshes an old audit now also replaces a newest audit that cannot be read, instead of treating it as fresh until it is two days old.
- A Present slide image's footer has two lines: the date, the range of snapshots drawn and where the figures come from ("As of 2026-12-05  ·  2026-11-06 → 2026-12-05 · 30 snapshots  ·  Source: jamf-cli snapshots"), then the "Measured differently" note and the takeaway. The source reads "demo data" for the demo workspace and "CSV export" for days recorded from one, and the same goes for Trends' exported image. The macOS adoption image is one snapshot, so it has no range. Neither the image nor its file name names the workspace.
- The School workbook has a User Groups tab right after Users, so each tab from Classes on moves one place to the right (a reader that finds tabs by position needs the new position), and its Device Health tab has one more row, User groups with no members.
- The workbook's Active Devices tab counts active Macs as the Overview does: the Macs with a date within the stale days. Its row "Active (non-stale)" is now "Active (in contact)", and a new row "Not counted (no usable date or no Jamf binary)" after "Stale Devices" shows the Macs that are neither active nor stale (no usable date, a date in the future or no Jamf binary). A reader set up on the old row name needs the new one.
- The workbook's Check-in Health tab counts "Checked In" as the Macs in contact within the overdue days, as Active Devices does. A Mac with no usable date, a date in the future or no Jamf binary used to count as checked in because it was not overdue; it now has its own row, "Not counted (no usable date or no Jamf binary)", after "Overdue", shown only when there is one, so a reader that finds the rows below it by position needs the new position.
- The workbook's Executive Summary "Recent (0–30d)" row counts only the Macs with a date, and a new row "Not counted (no usable date or no Jamf binary)" after the stale rows shows the Macs with no usable date, a date in the future or no Jamf binary, left out when there are none. The summary the AI writer reads names them too. A Mac with no date that jamf-cli flags stale now counts in the workbook's Executive Summary row "Stale — Offline", in the summary the AI writer reads, and in Offline Outreach's Offline list (so in its CSV and its copied email list too), as Check-in Health and Active Devices already count it stale, instead of being left out or listed as recent.
- The Patch Summary Dashboard's Active Computers, Inactive Computers and Active Device Ratio use the same count, so a Mac with no usable date, a date in the future or no Jamf binary is now inactive, and the ratio that scales each patch title's totals is smaller by those Macs. With no Mac in contact, a line under the ratio says so and that each title's adjusted totals read 0. The labels are unchanged.
- The Security Score's "Checked in" factor passes the Macs in contact, fails the stale ones and leaves out a Mac with no usable date, a date in the future or no Jamf binary, as the Active card does. A score that counted those Macs as checked in steps once, on the first day measured this way, and Trends says so under the chart, and a group roll-up and a period report say it was the "Checked in" count that changed, not the factors; alerts and period reports do not compare a score across that step.
- The Trends charts now label the first and last date on the time axis, on every range including All. The first label sits against the left edge and the last against the right, and a step label too close to either is left out.
- `jamf-reports html` and `backup` now write a Run History record (`cli-html`, `cli-backup`) and post the `notify:` cards like `collect` and `generate`. A `config.yaml` that does not decode stops them before the record opens, so they write no record and post no card. A `backup` where Jamf Protect fell short beside a Jamf Pro backup that stood now exits 7 instead of 0, and one that kept nothing is recorded as skipped, as a scheduled backup that kept nothing now is. A command whose output reader goes away (`| head`) now keeps running to the end, records its outcome and gives the lock back, instead of dying with exit 141 mid-run.
- A `config.yaml` that exists but does not decode, or a `config.yaml` link that leads nowhere, now fails `collect`, `backup`, `device` and `schedules add` (exit 1, with the decode error), a scheduled backup, the app's own collect, and the catch-up and auto-remediation collects, instead of running as Jamf Pro; a Jamf School profile was collected and backed up as the wrong product. A missing `config.yaml` still collects. The Platform audit is skipped with a `[skip]` line. CLI error text is redacted, as Run History already was, including errors a command throws that the argument parser prints and `--scheduled-run`'s argument errors, and `check` prints "confirm in the app: Config Doctor" under a shared-config change, since the command line cannot confirm it.
- In the app, a `config.yaml` that does not decode (or a link that leads nowhere) now stops every Jamf Pro command that reads it, with the decode error: Device lookup, Backup diff, Health audit, Group analysis, and the Device page's live actions; the manual collect says so before it asks the login, the background refresh stands down, and a Data Sources switch is not written into the file. Backup still runs on local storage when jamf-cli says the login is Jamf Pro. Before, those commands read the file as no config and ran as Jamf Pro, so a Jamf School profile with a typo was sent Jamf Pro commands. A `config.yaml` link that leads nowhere is also no longer replaced by a new default file, listed as no workspace, or read as the default stale rule, and a new `config.yaml` never replaces one a peer's sync delivers a moment earlier.
- `jamf-reports collect --profile <name>` on a profile with no workspace now creates it, with a `config.yaml` for what jamf-cli says the profile is, instead of collecting with defaults; a Jamf School profile routes as School on that first run. `scaffold --out` inside the workspaces folder creates the workspace the same way, with the never-index marker, and refuses a profile name that differs from an existing workspace only in case. A folder `scaffold` creates elsewhere is owner-only (0700). `collect`, `generate`, `html` and `backup` leave the workspace owner-only when they end, so a workspace an older `scaffold` left at 0755 becomes 0700.
- `jamf-reports --version` prints the version and exits 0 (it used to fail with 64). A mistyped `--word` as the first argument, `--scheduled-run` with no `--profile`, and a `--scheduled-run` value for `--mode`, `--tiers`, `--label` or `--exclude-profiles` that does not parse now exit 64 instead of opening the app or running with a default. An unknown `--tiers` token on `collect` and `schedules add` exits 64 instead of being dropped, and a list with no valid tier no longer collects every tier. Schedules the app wrote, and ones from before 2.8 that omit `--mode`, `--tiers` and `--label`, still run.
- `jamf-reports` and the app's own entry points (`--tick`, `--scheduled-run`, the app itself) refuse to run as root and exit 1; `help`, `--help`, `-h` and `--version` are still allowed as root. Run it from a policy as the logged-in user with `launchctl asuser <uid> sudo -H -u <user> jamf-reports …`. `help`, `--version`, `verify` and a mistyped first word no longer import schedules or register the background item.
- `jamf-reports schedules add` prints the background item's status on stderr, and `schedules list` and `capabilities` print a `ticker:` line there with the last time the item woke. When the last wake is more than ten minutes old (or none is recorded) and the schedules are more than ten minutes old, the line starts with `[warn]` and says to log out and in or restart; a wake that a long run holding the lock turned away counts as a wake, a Run now it turned away does not, a run you started yourself does not stand in for a wake, and with no schedule and managed automation off the line is only the status. `schedules add` says a first wake is expected within 5 minutes only when the item is enabled. The list on stdout is unchanged.
- The `[warn] ticker:` line now says to restart the Mac and then open Junco for a background item that has stopped waking, to turn Junco on under Login Items for one that is off, and to open Junco for one that is not set up, in place of logging out and in. An item that is off or not set up is reported at once, whatever its last wake, and a record that cannot be read or written is named, with no advice to restart.
- Every run now ends with one outcome (ok, partial, failed or skipped), and the exit code follows it. A partial run, where some sources, sheets or a backup's Protect part did not land, exits 7 and prints a `[partial]` line; a `generate` with failed sheets exits 7, not 1. A collect where no source landed exits 1, not 0, shows FAIL in Run History and posts the failure card. A scheduled backup whose Protect part fell short beside a Jamf Pro backup exits 7, not 0, and a `backup` that timed out exits 1, not 254, and records 1. `collect` prints `[ok] collect complete for <profile>` on stdout only when it is ok or skipped, no longer after a partial or failed collect. `schedules run` exits with the run's own code, and 75 when it was queued; for a backup schedule its 7 line names both causes (Protect short, or jamf-cli's partial export); `--scheduled-run` and `--tick --now` exit with the run's code, and the `tick:` line prints that code and says partial, failed or skipped. A failed run's record now says `success: false` with its exit code, and every record gains an `outcome` key; the log's last line ends with `outcome=<value>`. Scripts that chained `collect && generate` should accept 7 from `collect`: see the Command Line page.
- With **Leave unmanaged devices out** on, the workbook's Active Devices tab replaces its Managed and Unmanaged rows with one "Unmanaged Left Out" row, because every Mac counted is managed or unknown and a managed share would read 100%. With it off both rows are as before.
- With **Leave unmanaged devices out** on, the workbook's Executive Summary replaces its "Managed Devices" row with "Unmanaged Left Out" and adds an "Unmanaged Devices" row that says what was left out. The Compliance Posture tab does the same for "Device Compliance (managed %)". The Mobile Inventory tab's "Unmanaged" row reads "Unmanaged Left Out". With it off the rows are as before.
- With **Leave unmanaged devices out** on, the workbook's Cover adds an "Unmanaged Devices" row, and each tab that prints a device total carries a one-line note under its title saying how many unmanaged devices were left out. With it off neither appears.
- With **Leave unmanaged devices out** on, the Fleet Drift tab adds two sections after Departed Devices: "Left Scope (now unmanaged)" lists the Macs that turned unmanaged since the earlier collect, and "Back in Scope" the ones counted again (Name, Serial, OS, Last Check-in). Such a Mac is no longer counted as removed or newly enrolled. The daily summary's fleet changes gain `left_scope` and `entered_scope` counts, and the scheduled-run digest in the webhook card and run log says "N left scope" and "N back in scope". With it off the tab, the summary and the digest are as before.
- With **Leave unmanaged devices out** on, the notes under the figures, in the workbook and in the HTML report as well as on screen, say more: how many of the left-out Macs have no Jamf binary and stay under Outreach, how many unmanaged Jamf School devices of no known platform were left out, and, on the Protect and Security Cloud match cards, how many unmanaged devices the share and the counts beside it leave out (a group where no device reports a managed state is reported as not counted, not as 0). The cards and the coverage row above them show the same match share as the daily summary, counted over the Protect rows that do not belong to a left-out Mac against the kept Macs; where the match cannot be rebuilt the card keeps its older share and says it counts every device. A metric alert on a scoped day reads "(4 unmanaged left out)" instead of "(unmanaged left out)". With it off nothing changes.
- With **Leave unmanaged devices out** on and every Mac or every mobile device unmanaged, the screens and the HTML report say so instead of falling back to older or whole-fleet figures: the report header reads 0 Macs, the mobile section says all of them were left out, the Security coverage row and the Stale screen show how many were left out, Security Posture shows no on-counts for Macs it did not count, and the Overview keeps its Mac sections.
- With **Leave unmanaged devices out** on, the note under the Security Posture header also names the macOS version distribution, patch compliance and the compliance benchmark among the figures that count every Mac, and the workbook's and the HTML report's notes name Security Posture when its shares could not be recounted over the kept Macs. The HTML report's stale figure says how many Macs without the Jamf binary it includes by the scope of the daily summary it reads.
- With **Leave unmanaged devices out** on, the fleet rollup and the workbook's Fleet Trend weigh each figure by the Macs it covers: a figure that counts every Mac, such as patch compliance, weighs a workspace by all its Macs, and a share the app could not recount no longer weighs Macs its total never held. A fleet that did not change no longer shows a patch change when only the setting did.
- The workbook's Fleet Trend chart breaks its lines on the day a workspace started or stopped leaving unmanaged devices out (or had no count), with the reason in the chart's note, so turning the setting on no longer draws a rise or fall. Patch compliance counts every Mac either way. A workspace's patch compliance or security score recorded under a new definition breaks the Fleet Trend line on the day the Trends screen breaks it; where workspaces disagree on the definition of patch compliance or the security score for a day, the group's line has no point that day and breaks on the first day it draws the new one, and the chart's note says what changed in the security score (the Checked in rule, or its factors and weights). A group line also breaks on the day a workspace stops counting devices in a figure, as when every Mac it has is left out while another workspace still plots, and on the day it counts them again, with the reason in the note under the table. The HTML report's trend lines break on those days too, and on a day compliance switched between an estimate and a benchmark score, with a sentence under the chart and a "Measured differently" column in its daily values table, and the period report's Daily detail sheet has a "Measured differently" column that names the figures counted over other devices, or by another rule, than on the previous measured day.
- With **Leave unmanaged devices out**, a period report whose start or end day has no device count says on its About sheet that the devices counted there could not be established, instead of saying devices were left out at one end and counted at the other. The change is withheld either way.
- A fleet with no Macs no longer compares its mobile device count with a day counted the other way when the Overview insight is written.
- With **Leave unmanaged devices out** on and every Mac unmanaged, the Overview insight tells the on-device model that every Mac was left out, instead of calling the fleet one with no Macs.
- With **Leave unmanaged devices out** on, the workbook's Fleet Overview, Patch Compliance, Inventory Summary and Hardware Models tabs carry a one-line note under their titles saying their figures count every device, and the OS Currency tab says its mobile rows leave unmanaged devices out while its macOS rows count every Mac. With it off none of them has a note.
- With **Leave unmanaged devices out** on, Extension Attributes, Compliance Benchmarks, Patch Compliance and DDM Blueprints say under their headings that their figures count every device. When `config.yaml` cannot be read, those screens, the Devices list and the School Overview say the unmanaged Macs could not be counted. The macOS version rows on the Overview, the exposed-version rows and the Open Devices row under the Action Items on Security Posture, and the Patch failures tile open the Devices list with unmanaged devices included, so the list shows the devices the figure counted.
- With **Leave unmanaged devices out** on, the Audit's mobile "Not managed" finding stays and counts the unmanaged mobile devices the setting left out; with every mobile device unmanaged it is the only finding the card shows. The card's note says the Not managed row counts them.
- With **Leave unmanaged devices out** on and every Mac unmanaged, a School workbook's Trends tab shows 0 in the Macs column for that day instead of leaving it blank.
- With **Leave unmanaged devices out** on and every Mac unmanaged, Trends keeps its Mac heading and Offline Outreach says every Mac is left out and opens the Devices list with them, instead of "No computer inventory yet" and a collect prompt.
- With **Leave unmanaged devices out** on, a note carried over from an earlier run no longer hides the warning that `config.yaml` could not be read: the Overview, Fleet, Trends and Present show both.
- On the Devices list, **Include unmanaged devices** now lists them when the list was opened from a count that left them out; it kept leaving them out before.
- With **Leave unmanaged devices out** on, the links from figures that count every device open Devices with unmanaged devices included, so the list holds what the figure counted: Open all Macs under the macOS distribution, the Trends cards for patch compliance, agent coverage and Jamf Protect, the Jamf Protect agent rows, the Audit's Management health rows, and the Security Posture tiles on a day whose shares were not recounted.
- With **Leave unmanaged devices out** on, Fleet's encryption, supervision and enrolment cards say how many devices the setting left out of their own counts, apart from the note at the top, which describes the last run.
- With **Leave unmanaged devices out** on, the note under the Trends header follows the metric shown: a Mac figure says the Macs left out, a mobile figure the mobile devices, and a product's own count, such as Security Cloud devices, says it counts every device. The security score names the figures behind it that count every device, and a figure that counts no device, such as server credentials or open alerts, shows no note. A note says each sentence once, and Refresh reads the setting again.
- After a Jamf School run that could not read `config.yaml`, Fleet, Trends and the Overview no longer say unmanaged devices were left out of that day's figures or that **Leave unmanaged devices out** was turned off since: that day's scope is unknown, and the note says the devices could not be counted. The same holds for a Mac or mobile figure whose own population could not be scoped.
- Config's Scoring tab shows the warning that `config.yaml` could not be read, as the other screens do, instead of showing nothing, and says the unmanaged Macs could not be counted when **Leave unmanaged devices out** is on but the shares behind the tab cannot be read.
- The Overview reads the saved **Leave unmanaged devices out** setting again after a save in Config or the end of a collect, so its note follows the setting without a restart.
- With every Mac left out of the count, Security Posture still shows Action Items, which count every Mac, below the notice that no Macs were counted, instead of hiding them.
- Security Posture counts the Actively Exploited Vulnerabilities headline, and the footnote on the macOS Version Distribution export, against every Mac, since both come from figures that cover every Mac, so the headline can no longer read more exposed Macs than Macs.
- On a day recorded before Active counted only the Macs in contact, the Active tile's detail line says it counted every Mac that was not stale, instead of saying Macs with no usable date were not counted.
- Management health's second line under a row now starts under the row's title in the languages whose status labels are longer than English.
- In the HTML report, a security control that no Mac reported, counted over zero Macs, now shows a dash instead of 0%, with the switch on or off.
- With **Leave unmanaged devices out** on and every Mac (or every mobile device) unmanaged, the daily summary records the count as measured, a count of zero, instead of leaving the figures out. A later run that cannot read the devices no longer fills them in from an older day counted a different way, and a history of such days still offers the Mac lines on Trends.
- With **Leave unmanaged devices out** on, the Mac total, the figure it was counted from and the number of Macs behind the agent shares are chosen in one place, so the daily summary, the workbook, the HTML report and the screens agree. The workbook's Security Score and Security Posture divide an agent's installed count by every Mac, as the daily summary does, where they divided by the managed Macs and read higher. A Mac with no ID and no serial, or whose ID and serial another Mac shares, stays counted and is named as one the app could not place; Protect and Security Cloud use the same rule. A Mac that shares its serial with another but has an ID of its own is left out of the Mac total, and the control shares then count every Mac and say so, because the security list names its Macs by serial only.
- With **Leave unmanaged devices out**, the Charts sheet's Fleet Size, FileVault and Stale lines break on the day the setting changed, as Patch already did, and a Security Cloud match share, which counts Macs and mobile devices, reads a change of either as a change of definition. With the setting off the sheet is drawn as before, and an alert on that share says how many Macs and mobile devices it left out.
- The fleet rollup's note, in the Fleet Summary and the fleet CSV, no longer says a workspace leaves unmanaged devices out when that workspace only could not tell (a Jamf School workspace whose config.yaml could not be read, for one). It counts such a workspace apart: "mixed basis: 1 of 3 workspaces leave unmanaged devices out, 1 could not say", or "scope unknown: 1 of 2 workspaces could not say whether unmanaged devices were left out" when no workspace is known to leave them out. A group where every workspace could not say gets no note.
- The fleet CSV and the Fleet Summary sheet now say why a figure has no Previous or change: unmanaged devices left out on one of the two days compared and counted on the other, a day that could not be counted, a changed stale rule, or a patch figure or security score recorded under two definitions. Before, a group where every workspace changed together showed dashes with no reason. When two causes took different rows, each note names only the rows its own cause took. A security score that stepped only because "Checked in" counts Macs by another rule, as every default-config workspace did on upgrading, says so here and on the period report's About sheet, instead of saying its factors or weights changed.
- The Fleet Trend sheet now says which lines changed definition and why: one note under the table and the same sentence in the chart's description for a screen reader. The chart's own footnote no longer reads ".;" between lines.
- A chart's footnote now has one clause for each day a line changed definition, not one for each line: lines that change the same day share it, "FileVault %, SIP % and 4 more measured differently from Dec 2, 2026", so the reason that follows is no longer cut off the one-line footnote when six lines change together. A line that changed alone is named alone. This changes the footnote of the workbook's Fleet Trend and Charts sheets and of the HTML report's chart sentence.
- The Devices list leads each name with a small outlined glyph for the device: a laptop for a Mac, a tablet for an iPad, a phone for an iPhone, a TV for an Apple TV and a headset for a Vision Pro. A device of no known platform gets a dashed question mark. The glyph is grey and is not read out by VoiceOver, since the Platform column already says it. Under each name a second line gives the model and, where it applies, Shared iPad, Supervised or Mac, so the table no longer draws Platform or Model columns. It also keeps to name and four more columns so it fits the narrowest window without scrolling sideways: OS, last contact, user and risk, then Security Cloud risk on a workspace with Jamf Security Cloud (serial when there is no user, risk or Security Cloud risk; or the Reason column with Needs attention on, or the one a reading filter is about). A last contact date taken from the inventory carries a small dot instead of "(inventory)", so the date is never cut off; hover it for the note. Every row is as tall as a two-line name, so the table shows all of its rows with no scroller over the last one. The CSV export still has every column. The Patch failures filter reads "1 or more" or "none", and the "High risk" reason reads "High or critical risk" on screen (the CSV keeps "High risk").
- The sidebar has five groups in one order for every workspace: Today (Overview, Fleet, Devices, Trends, Health Audit), Security, Operations, Reports and Configuration. Settings joins Configuration, Offline Outreach moves to Operations, and a row never changes group between workspaces; a row is left out when its product is not there.
- Devices is now the third row, so ⌘] from Overview reaches it in two presses; ⌘[ and ⌘] step from row to row and treat a row with several screens as one stop.
- Compliance is one row with Posture and Benchmarks, Patch & OS Updates is one row with Patch and OS Updates, and Report History is one row with Generated and Run History, each picked with a switcher at the top of the page, as Security is. A workspace with one of a row's screens opens it alone, under the row's name: a Jamf Protect-only workspace's row is named Security. The Generated count sits on the Report History row.
- Settings › Sidebar Visibility lists the same five groups, with each switcher row's screens as plain rows under their own names. Hiding all of a row's screens hides the row; a managed `hiddenTabs` list names screens, and a row's own name (`security`, `compliance`, `patchUpdates`, `reportHistory`) hides nothing.
- MDM command names read as words on screen ("Declarative management", "Device information") in the Health Audit's Most failed pills and the device page's failed commands. On the device page, the Now section states where its readings came from once above each run of readings, not under every row. Dates and times on the device page, the Protect agents card and the update check use the same short form as the Health Audit's Last run. The workbook, CSV and HTML report keep the raw command names.
- The Health Audit's findings table fits at the narrowest window: Finding and Recommendation wrap to two lines and every column stays inside the card (with scroll bars set to always show, the narrowest window scrolls sideways by a few points), with no empty rows under the last finding, Details is an icon beside the row, and the Health Audit, Group Hygiene and Config Doctor tabs keep their full names beside the search field.
- At the narrowest window the Config tabs drop their icons so every tab, down to "From file", stays in view, and the Patch Titles table fits without scrolling sideways or empty rows under its last title (its Latest Version and Days Behind columns are headed "Latest" and "Behind", and it leaves out On Latest; the workbook keeps the long names and that column). Policies and Profiles say "Uncategorized", Config's Output section is headed "Output", and the Health Audit's "Most failed" commands count "DeviceInformation" and "DEVICEINFORMATION" as one.
- The Deployments card's "Not judged" line says "N with fewer than 10 Macs in scope", and the row's badge reads "Fewer than 10 Macs in scope".
- Policies & Profiles findings read "1 computer scoped directly" and "3 computers scoped directly" instead of "computer(s)". The workbook, HTML report and CSV keep Jamf's text.
- The value counts under Management Health (and Jamf School device health) read "Supervised ×2 · Device ×1", so a count no longer looks like part of the value.
- The Trends chart leaves a little room below zero, so points on a 0% line no longer sit on the date labels.
- No chart series is drawn in green any more, since green means "ok" on its own. FileVault, Jamf Protect agent behind and mobile passcode use orchid, and Firewall and mobile supervised use coral, on the Trends charts and tiles, the Overview and everywhere else a figure has a colour, including the workbook's charts and the HTML report. A version or patch title that used the old green or lime slot takes the orchid or coral one.
- The Devices export gains a Security Cloud risk column on workspaces with Jamf Security Cloud.
- Recent Alerts lists open alerts first, then by severity, before the 50-alert cap.
- The Security Posture, Jamf Protect and Data Sources dates come from the snapshot file name, as the rest of the app reads them.
- The largest demo workspace now has Jamf Security Cloud.
- An Overview score card whose figure is over your alert level now has an amber border, and its caption says so in place of the comparison day ("Below 80% · since Nov 12 (32 days measured)"), matching the Issues list. A share or score card turns red only when it falls by at least one point, so a small wobble no longer looks like a failure.
- The Overview's Recent Activity table ends after its last Mac instead of padding with empty rows, and at the narrowest window every column stays in view (it no longer has a Department column; the workbook keeps it). Its Failed Rules column shows each count in a neutral pill and keeps PASS in teal, because how many rules a Mac fails depends on the size of the baseline.
- The Overview's Since last collect card puts the rows that changed first and folds the rest behind one line: "No change since Dec 12" when nothing in a group moved, "3 more unchanged" otherwise. A count of 0 reads "No change". A change for the worse (more stale Macs, FileVault turned off, a lower agent share) is marked in amber, and improvements stay plain. The Mac counts name the day they compare with, and an agent row opens that agent's card.
- Jamf School's Overview says what each stale count counts. The Stale tile counts every platform, Macs included ("All platforms · no check-in for more than 30 days"), and the Issues row reads "Stale mobile devices". The row now opens only the mobile devices it counts. A change in a mobile count on the Overview reads "31 (1 more)" instead of "1 more".
- The Issues block on the Overview reads more plainly. Lines about a figure that is not measured or not collected name its group ("On current OS · Mobile"), so a mobile gap no longer reads as a Mac one. A count says what it counts ("2 devices", "1 alert"), and a count over 0 no longer adds "above 0". A problem that started on the newest day reads "new today", and an older one "since Dec 11 (3 days measured)".
- The Overview writes every day the same way, such as "Dec 13": the header, the Since last collect section, the mobile card and the score cards no longer mix in "2026-12-13". The collecting line no longer repeats the figures' day, which the Issues heading already names. The Health Audit's mobile findings name their comparison day the same way.
- Trends no longer shows a second compliance band chart under the main one when mSCP Compliance Bands is picked. Days rebuilt from a partial snapshot are marked on the main chart, and VoiceOver reads them as partial data.
- While a search or filter hides some rows, the Generated and Automation headers say how many they show, such as "3 of 23 reports" and "2 of 6 schedules", as Devices does. The Automation header's enabled and profile counts are of the schedules shown, too.
- The Health Audit's note about snapshot checksums points at the switch that turns them on, Config › Output › jamf-cli Cache › "Require snapshot manifest", instead of a config.yaml key.
- When the snapshot check stops a report, the message in the run log, in the Generate sheet's log and on the command line now says what lets it run again: **Refresh all**, or `junco collect --profile <name> --force`. It used to say to collect again, which did not help until that source was due.
- That message also names the folders that failed, five at most, and says to move a failed folder out of the data folder when a collect does not clear it.
- The app's notices say when the snapshot check stopped a report, and name the log that has the message: in the Generate sheet, in setup, on the Overview, on Trends, on the Generated Reports screen after a PDF, and beside a schedule whose last run it stopped.
- The number on the Health Audit's card for files that fail the integrity check counts only those files. Before, it also counted files with no checksum on record.
- The card's number counts a damaged manifest once, and its text counts a missing one once. Before, either could be counted once for every file in the folder.
- That card, the note about checksums and the "Require snapshot manifest" description say more plainly what a failed check can mean and which reports it stops.
- The integrity note in a PDF report says to compare its fingerprint with a copy kept outside the report folder, because anyone who can change the PDF can write a matching one beside it.
- The integrity note in an HTML report says to compare its fingerprint with a copy kept outside the file, such as the line in a scheduled run's log.
- The Health Audit's card for files that fail the integrity check also says that a failed check of the app's own collect records stops no report.
- The log line for a checksum that could not be saved now ends "this snapshot's checksum was not saved". It still starts with `[warn] snapshot manifest write failed for` and the kind.
- DDM Blueprint Adoption's legend keeps colour swatches for Deployed and Not deployed only, the two parts the donut draws; blueprints with failures or pending are counted on a line under them.
- Compliance Benchmarks draws rules with no result in grey, as Compliance Posture draws No Data, instead of the warning colour.
- The workbook's Management Health tab has six new finding rows, Identity certificate expired, Identity certificate expiring, More than one local admin, Admin without FileVault access, Boot volume at warning and Boot volume at critical, after Battery capacity under 80%, once the lists they come from have been collected. Macs with one of the five that are a gap or a warning are listed under "Macs with a gap or warning", with the certificate's expiry and days left, the number of admins without FileVault access, or the percent used.
- The workbook has a new Protect Settings tab after Protect Plans, with Data forwarding, Data retention and Configuration freeze sections. A source that was not collected reads "Not collected", never off or 0, and the tab is left out when none of the three was collected. The Jamf School workbook has it too when Protect is connected.
- The Credentials section of the workbook's Server and Admin Health tab has a new row, SSO signing certificate, under Built-in CA, once the certificate's expiry has been collected. With no certificate uploaded the row says "No certificate uploaded".
- Fleet Overview is now Fleet, and answers what the fleet is made of: the device count with its platform bar, the per-platform sections, encryption (FileVault on Macs, data protection on mobile devices), supervision and enrollment method for mobile devices, with the devices reporting no method counted as Not reported (Managed and Supervised on Jamf School), and the last-seen tiles. Every row, last-seen band, platform bar segment, platform device count and the mobile jailbroken count opens Devices filtered to the devices it counts, and the list says when its count differs from Fleet's and why. The issues list, the Stability, Stale and Patch tiles, the Stability Trend and the Summary Details card left it: the issues and the score cards are on the Overview, and stability is on Trends. Jamf School workspaces have Fleet too.
- The Computers tab is now Devices, and Device Lookup, Mobile Devices and Jamf School's Devices are part of it: links from other screens open it filtered to the same devices as before, a saved sidebar or link naming one of the old tabs opens Devices, and Show all devices clears the filter.
- Hiding Mobile Devices or Device Lookup in Settings › Sidebar Visibility, or in a managed `hiddenTabs` list, no longer has an effect: those names now mean Devices, which cannot be hidden.
- The Overview's stale figure and the Devices list can differ. The Overview counts stale Macs from compliance data, including Macs with no Jamf binary; the list counts them from the device inventory and leaves those Macs out of Stale, listing them under their own reason. When you open the list from the figure, a line under the filter says both counts and why.
- Devices' CSV export writes the list's shown columns, so it no longer has the Email column the Computers export had. A Mac whose FileVault is off on hardware-encrypted storage, under a policy that counts that as a warning, reads "Off (hardware-encrypted)" in the list, on its page and in the CSV (Computers' CSV wrote "FileVault off (hardware-encrypted)"); the FileVault off filter still lists it. The CSV also has a Department column when a listed device has a department. Its lines now end in CRLF, the last one included, where the Computers export used LF with no line break after the last row; a script that splits the file on LF should handle CRLF.
- Computers' Patch and Security list segments are not controls on Devices: the Macs with patch failures or a security control off open from the Overview's Patch and FileVault details, Security Posture's control tiles and the Patch screen.
- The Jamf School Overview shows the Automated Device Enrollment table (serial, name, model, status, profile), which was on Jamf School's Devices screen.
- Devices, Offline Outreach, the Overview and the Health Audit show a Mac's department and building names where the `computers` snapshot carries only their IDs, taken from the collected `departments` and `buildings` lists, as the HTML report already did. Devices groups by them, and its CSV names the group. A name the Mac's own record gives is kept.
- The Overview's platform cards are ordered by device count, most first, so an iPad fleet no longer opens on its Macs. macOS comes first on a tie.
- DDM Blueprints lists a blueprint's declarations as one row that opens to show them, instead of one row per declaration (42 near-identical rows for one blueprint on a test server).
- Each Overview shows one line about collecting in place of the Jamf Pro Overview's separate stale-data banner, schedule-health banner, shared-workspace banner and summary-date chip. It says whether a collect is running, no data has been collected, a scheduled run is overdue or failing, the data is days old, no schedule is set, or collecting is on schedule, and a schedule problem stays visible while a collect runs. Behind it are when the last collect was, the day the figures are from, cached and missing sources, when the next run is due, and another Mac's run on a shared workspace. Jamf School and Jamf Protect-only Overviews get the line too. Other screens keep their own banners.
- The issues list shows on every Overview (Jamf Pro, Jamf School and the Jamf Protect page of a Protect-only workspace). It sits above the Jamf Pro Overview's sections without being one of them, so a saved Overview layout is unchanged. The issues follow your alert rules. A `below` or `above` rule on FileVault, patch compliance, stale Macs, stale or jailbroken mobile devices, mobile OS current or the three Jamf Protect counts replaces the built-in level (FileVault below 90%, patch below 80%, stale above 5%, and so on), whether or not `alerts.enabled` is on; that switch still governs only the webhook, and Config Doctor now says so when rules exist and it is unset. The block now covers mobile devices, Jamf School and Jamf Protect too, and no longer lists a low stability score or every stale Mac. A stale share counts as an issue only when at least two devices are stale.
- Workbook chart images say when their data is from. The Charts tab images, and the PNG files saved beside the report, start their footnote with "As of yyyy-MM-dd": the newest day a trend draws, or the date of the collected file the macOS adoption chart and the mSCP/STIG donuts were built from. Charts on the fleet workbook mix several workspaces and stay undated.
- The workbook's "Deployment Health" tab has a "Target package" column at the end of the patch-policy section (Has package, No package, or Not judged with the reason), and lists the patch titles whose patch source is off after the section. No existing column moved.
- The workbook's Management Health tab ends with "Enrollment safety net" rows after its existing rows: each enrolled Mac in no prestage with its serial, model and profile status, then the counts. A fleet with no computers in inventory still gets them. The rows above do not move.
- Config Doctor's row for server sources a login may not read is now "Some server sources are not permitted", and when jamf-cli names no privilege it names the one jamf-cli's command list gives for that source.
- In a window narrower than 1,100 pt the sidebar shows its icons or nothing: View › Cycle Sidebar switches between those two there, and the sidebar with names comes back once the window is wider. Hovering over an icon shows its name.

- The legends of the Trends "Security Posture · Compared" chart and the cross-platform version adoption charts show each line's latest figure, so lines drawn over each other still read apart.
- The Security Posture macOS donut groups versions past the six largest (and the newest) into Other, where it grouped past ten. Overview's macOS donut, which listed every version, groups the same way.
- The compliance bands' Medium-Low is now olive (#979326), Medium a stronger orange (#F05000) and High a softer red (#E05C4D), on the Compliance screen, Trends, the workbook and the HTML report. The old gold and orange looked alike to readers with red-green colour blindness; every pair of bands now stays apart for red-green and blue-yellow colour blindness.
- macOS and iOS 27 are drawn in tan instead of indigo, which sat beside macOS 15's purple in the version charts and donuts. macOS 28 takes indigo, and macOS 10 moves from tan to pink.
- Trends marks a day the shown figure's definition changed (security score inputs, compliance proxy or benchmark, patch compliance basis, mobile OS current basis, deployment levels) with a dashed "Measured differently" line, and no longer joins the line across it. The workbook's Security Metric Trends chart does the same for Patch %, and names the day in its footnote.
- The workbook's Fleet Size Trend, Security Metric Trends and Stale Device Count Trend charts have a footnote saying what each line did ("Patch rose from 70.0% to 82.0% since 4 Nov 2026."), starting after the last definition change. Charts with one day of history keep their existing note.
- The Patch velocity chart names each line at its end instead of in a colour legend.
- The HTML report is easier to read with a screen reader or a high-contrast setting. Table header cells say which column they head, each table has a caption (hidden on screen, the section's title), the "Mac count history" chart has its values as a table below it, both history charts' labels name their series and dates and point to that table, and a `prefers-contrast` style darkens secondary text and borders in both themes. The PDF is unchanged.
- The Overview's "Managed Devices" card is now "Devices", the Trends and score card metric "Managed Computers" is now "Computers", and the period report's "Managed Macs" row is now "Macs". They count every computer and mobile device record in Jamf Pro, managed or not; a server with unmanaged records showed them all as managed. The figures and their history are unchanged. Counts that are Jamf's managed figures keep their names: Trends' "Managed mobile devices" and the workbook's Executive Summary.
- Fleet's Mac models, Operating systems and Mobile device types tiles are replaced by the per-platform sections. The Mac section shows how many model families there are, not the count for each family. The two last-seen tiles stay.
- The status bar names the workspace without `profile=` ("refreshing data · Example").
- The workbook has two new core tabs, "Server and Admin Health" and, after it, "Deployment Health", now the last core tab, in the Full Instance and Operational templates. Server and Admin Health has five sections: Credentials, ADE syncs (one row per ADE instance with its newest sync time and state), Notifications, Volume purchasing licences (one row per location with its token's expiry, days left, state, licences used and licences purchased; these tokens are not listed under Credentials) and Admin hygiene. The Config field for the existing expiry warning window is now labelled "Certificate and token expiry warning"; the key is unchanged.
- On the Management Health tab, the "Jamf binary behind" row title now names what it compared with: "Jamf binary behind the server version (11.34)", or "Jamf binary behind the newest binary in this fleet (11.33)" when the server version was not collected.
- Workbooks have a new "Patch Version History" tab after Patch Velocity: one row per version window (Title, Version, Released, Window start, Window end, Days to 50%, Days to 90%, Outcome), then the fleet figure. The HTML report's Patching group has a matching section.
- Patch Velocity's release date, days behind and days to 50% and 90% now come from the window of each title's current version, measured from that version's release, so the velocity card, the Patch Velocity tab and Version History agree. Titles whose version did not change in the history read as before.
- The patch release-date files are now readable by your user account only (0600), like every other snapshot.
- The Fleet Drift tab has up to three more sections after OS Changed, in this order. "FileVault changes" lists the Macs whose FileVault went from on to off, or stopped being reported, under the workspace's security policy (Computer, Serial, Jamf ID, Before, Now). "Patch policy failures since the last scan" lists each Mac and patch policy that started failing or is no longer listed as failed (Computer, Jamf ID, Policy, Policy ID, Change), against the newest patch scan from an earlier day; it appears only on a workspace with a patch scan. "Benchmark rules newly failing" lists Compliance Benchmark rules that passed on every device at the earlier collect and fail now (Benchmark, Rule ID, Rule, Failing devices); it appears only on a workspace that collects Compliance Benchmarks. A section whose file could not be read says so ("Not compared (… could not be read: …)") instead of reading as one day. The existing sections, their rows and columns do not move.
- The Device Security State tab reads FileVault the way Devices does. A Mac whose boot-partition state is blank now shows its `fileVault2Status` instead of a blank cell, a value with surrounding spaces is trimmed, an enabled flag sent as the text "1" or "0" reads as encrypted or not, and a Mac whose only security value is one of these is no longer left off the tab.
- A collect that stops at its run budget no longer uses up the 1, 2 and 4 hour retries kept for failures, and is no longer limited to about four runs a day. If a source also failed, those retries still run first.
- The schedule list shows each schedule's real last run and status (OK, Warning, Failed, Partial, In progress) from Run History. It showed OK for every schedule. `jamf-reports schedules list` gains a STATUS column.
- Run History keeps the last 50 runs of each schedule and 200 per workspace, so a schedule that runs several times a day no longer pushes another schedule's history out. It kept 50 per workspace.
- Refresh in the app still stops a scheduled run between sources. A refresh of every tier of the same workspace, such as the toolbar's Refresh all, takes that run's place, so it is not continued; a refresh of another workspace, or of only some tiers, such as a freshness banner's Collect now, leaves the stopped run to be continued. With Skip expensive collections on, Refresh all leaves out the per-device commands, and the run it stopped is still not continued. To have Refresh all collect them, turn the setting off first (a configuration profile can hold it on), or run `jamf-reports collect --profile <name> --force`, which does not apply the setting.
- Known limit: in a Jamf Pro workspace, a day's point on Trends can be built from data saved earlier. When collecting brings nothing in and an Excel report is made that day anyway, the report can add the point from the last data collected (with the default settings, up to seven days old) with nothing on the point to say so. A summary written today from older data can make Overview report a recent collection although nothing was collected then. The background item also stops its hourly retries, and a collection of every tier, such as a **Refresh + Generate** schedule's, is skipped for the rest of the day unless it is forced (**Refresh all**, or `--force`). The 1, 2 and 4 hour retries that come before the hourly ones, after a run that failed or came back incomplete, are not stopped by this check and still collect.
- Known limit: a scheduled run that stops for a refresh of every tier of its workspace still reads OK and sends its success card, although it did not collect everything. A report run that stops before anything is saved, in a workspace that holds nothing yet, sends no card. The background item tries the schedule again, usually an hour after the run started, whether or not that refresh ran or succeeded; the retry does not apply Skip expensive collections and collects what is still due (on a workspace several Macs share, it stands down if another Mac collected recently or is collecting). A schedule that runs every day is retried only on the same local day, so after a run that started late in the evening, what was missed can wait for the next scheduled time. A run started with Run now adds no retry of its own unless the schedule was already due, and a run your own scheduler starts with `--scheduled-run` gets none.
- Workbook: the Protect Computers tab gains three columns at the end, Signatures Behind, Agent Behind and Disconnected Over 24 h (Yes, No, or blank when not judged); no existing column moves. The Protect Overview tab gains a Protect agents block below its rows, and is written with that block alone when there is no overview snapshot.
- Workbook: the Protect Plans tab gains two rows below the plans, after a blank row: Plans with no USB control set and Plans with no prevent list, each as "N of M". No existing column moves.
- The HTML report's mobile OS version bars are split by platform ("iPadOS 26.5", "tvOS 26.5"), so an Apple TV and an iPhone on the same version no longer share a bar.
- The workbook's OS Currency tab and the HTML report's OS currency section have visionOS rows. On a fleet with Apple TV or Vision Pro, the daily summary's mobile OS current share counts those devices from the first collect after updating, so its Trends line and a `mobile_os_current_pct` alert can move that day without any device changing.
- A diagnostic bundle now includes `legacy-cleanup.log` from `~/Library/Logs/JamfReports` when this Mac has one, redacted like a shared log.
- The log folders that schedules from before 2.8 had launchd write into `~/Library/Logs/JamfReports/` (one per schedule, holding `stdout.log` and `stderr.log`, which grew without limit and were never redacted) now move to the Trash once that schedule's old file is gone from `~/Library/LaunchAgents` and launchd confirms it no longer runs it. A folder another remaining schedule file still writes into stays, as does one holding anything besides those two log files, and every folder while a schedule file there cannot be read or launchd does not answer. Diagnostic bundles, crash logs and `legacy-cleanup.log` beside them are never touched. Each move is recorded in `legacy-cleanup.log`.
- Schedule files that versions 2.2 to 2.9 archived into `_archived-launchagents` in the workspaces folder now move to `~/Library/Application Support/JamfReports/archived-launchagents/` on this Mac, with any webhook address removed. A file is removed from the old folder only after its copy is in place; one whose name is taken by a different file gets a numbered name. On a synced or shared workspaces folder the files stay where they are, with the webhook address removed. Each cleanup is recorded in `legacy-cleanup.log`.
- A schedule from before 2.8 that the background item now runs no longer also runs from its old file in `~/Library/LaunchAgents`. After the background item runs that schedule to the end, a run that was refused, skipped or stopped part way excepted, the old file is copied (webhook address removed) to `~/Library/Application Support/JamfReports/archived-launchagents/` and removed, once launchd confirms it no longer has it loaded. A file that runs another program or an app copy elsewhere, belongs to a schedule that is turned off, or is limited to a login session type other than the usual one (`LimitLoadToSessionType`), is left for Config Doctor to name. A run cut short by a refresh in the app does not count as finished. A run that stood down because another Mac sharing the workspace was collecting or reporting counts as skipped, so a schedule over several workspaces still retires its file once the others finished. Each file retired is recorded in `legacy-cleanup.log`, naming any schedule whose old file carried a webhook; a file kept, because launchd did not confirm or the run was refused or did not finish, is recorded once a day with the reason and tried again at the next run. A schedule over all workspaces is not held back by a workspace it always skips.
- Retiring old schedule files from the Automation screen, and the import of managed schedules from before 2.8, now remove a file only once launchd confirms its job is unloaded, and never through a link. Before, the file was removed whatever launchd answered, so a job still loaded could keep running until logout. The import now records in `legacy-cleanup.log` how many managed files it removed or kept.
- Retiring old schedule files from the Automation screen is refused, with the usual notice, while a collect, a report or a scheduled run is running, so it can no longer stop a job in the middle of a run. Try again when it finishes. The card lists only files it can retire; Config Doctor names the others.
- Old `config.yaml.bak-*` copies, which before 2.10 kept the webhook address, and run logs in `automation/logs` written before 2.10, which could hold tokens, passwords or webhook addresses, now have those values removed in place once a day after a collect, on shared workspaces too. Each file keeps its permissions and date, nothing else in it changes, and the `config.yaml` of a workspace in use is not changed. A log written in the last six hours, a log a run is still writing, or one an old schedule file still has launchd write to, is left alone. Each Mac sharing a workspace checks it on its own. The run log says how many files were cleaned. The removed values cannot be brought back.
- Account names and purchasing details in snapshots saved before 2.12 (last logged-in users, FileVault users, real names, phone numbers, positions and rooms, Shared iPad users, failure-row usernames, enrollment contact fields, and purchasing details other than the PO date) are now removed from a workspace on this Mac's own disk, and from the device page's saved copies, after each collect, newest snapshots first and within the run's scan budget; what is left continues at the next collect. The removal cannot be undone and keeps no copy: earlier values, such as past users or devices deleted since, are not in Jamf to fetch again, and copies in a sync provider's version history, Time Machine or another backup are not reached. It does not run on its own on a workspace another Mac or a sync provider could reach (see the next item), or while `jamf_cli.keep_account_names` is set to anything but `false`. The username and email Offline Outreach reads, and the PO date, stay. Config Doctor says whether earlier snapshots are done.
- On a workspace another Mac or a sync provider can reach, Config Doctor now offers **Remove account names…** on its account-name row, which removes the same account names and purchasing details from snapshots saved before 2.12 when you confirm. It cannot be undone: the earlier values are not in Jamf to fetch again, other Macs may read the files it changes, and copies in a sync provider's version history or a backup are not reached. It is refused while a collect, a report or a scheduled run is running on this Mac or another Mac holds the workspace, shows its progress with a Stop button, and stops on its own if it loses either. Run it once every Mac that collects there runs 2.12 or later; the row names an older Mac that collected afterwards. It does not run while `jamf_cli.keep_account_names` is set to anything but `false`, and is not available in demo mode.
- The permission sweep now also makes each workspace folder itself, and the app's `_archive`, `_archived-launchagents`, `_fleet-reports` and `_merged` folders in the workspaces folder, readable by your user account only. Other folders there are not touched. The background item runs it too, at most once a day until it finishes, so a Mac where the app is never opened gets it.
- The Health Audit's Platform API checks show the date they were saved, and say so when the last run of them failed, since a failed run leaves the old findings in place. The workbook's Audit Summary and the HTML report's audit section carry the same line.
- The Patch Summary Dashboard's Total Patch Titles row adds "N with devices" beside the count, since the bands below it count only titles that have devices.
- The OS Currency tab counts Apple TV devices against its tvOS row and Vision Pro devices against its visionOS row (they were counted against iOS), and adds an out-of-support row for each when devices are on a major older than every release SOFA lists.
- The Trends charts and the Trends chart export draw each data point as a filled dot in the line's colour instead of a white dot with a coloured ring, and the Patch velocity and platform adoption charts draw their dots as part of the line. Long histories open and switch range faster.
- Stale-data warnings now go by how often each source is collected: a warning shows after three missed collects of that source. That is 36 hours for data refreshed every 12 hours (as before), 6 days for inventory data collected every 2 days, and 21 days for the weekly per-device scan. Screen banners and freshness chips used 36 hours for everything, and the Overview's inventory and scan prompt used 2 days, so weekly scan data read as stale days before its next run. This changes when the banner shows on Extension Attributes, Groups & Searches, Offline Outreach, Compliance Benchmarks, OS Updates, DDM and the Profiles part of Policies & Profiles.

- Double-click or Return on a report in Generated opens it, as Open in its right-click menu does.
- Config's Output & Branding fields say what they are (Output folder, Archive folder, File name prefix, Runs to keep) with the config key beside them, as Thresholds does.
- Config's tab strip switches to short tab names and then scrolls when the window is narrow, instead of cutting the last tab's name off.
- Settings > Connections shows each connection's host on one line and its type and sign-in method on the next, shortened in the middle with the full text on hover instead of breaking mid-word.
- On-screen text uses American spelling (color, organization, gray, licenses, recognize). Config keys such as `colour_blind_safe` (which still accepts `color_blind_safe`), the workbook, the CLI and log lines keep their wording, and so do the few lines the workbook shares with the screen (such as "licences not reported" and the Config Doctor's color notes).
- Trends opens on the first figure of the platform with the most devices.
- A share on Trends shows how many devices it counts, for example 120 of 210 reporting managed devices.
- A figure that covers more than the chosen platform stays on the Overview, labelled with what it covers.
- The Overview's Security Agents tiles say where their count comes from: "47 of 100 Macs · connected, per Jamf Pro". Security › Security coverage names its rows "In Jamf Protect" and "In Jamf Security Cloud", since they count the Macs each product lists, so the two figures for Jamf Protect no longer look like a disagreement.
- The Management Settings tab gains a Restricted software section: the number of restricted-software records the login can read.
- Group hygiene shows a dash in Members for a group the app has no member count for, where it showed a red 0, and sorts it last. A group the platform inventory lists with 0 members still shows 0.
- A workspace's `config.yaml` that is itself a symbolic link, or a file with a second hard link, is no longer read, by a report, a command or a screen. Since 2.10.1 the app read through such a link; now it reads `config.yaml` only when the file itself is a regular file with no other hard link. The Config tab, the doctor and the commands say that `config.yaml` is a link and what to do (replace the link with a copy of the file), and a scheduled run stops with the same words and exits 1, with no failure card. A workspace folder that is itself a link still loads, and jamf-cli's own config file is not affected.
- A workspace merge no longer copies the source's backup folders into the workspace you merge into: they stay in the source folder the merge moves aside, and the finished message says so. A merge now stops and says which file to fix, by its path from the workspace's folder, when a file it reads has another hard link, a status file cannot be read, or a file was swapped for a link while the merge ran, where it used to carry on.
- Config Doctor now describes a workspace on a network volume (NFS or autofs outside the mounted-volumes folder) or in a folder a sync tool manages as a shared workspace, with the same shared-workspace and who-can-read-the-data rows a provider's folder gets. A workspace folder on a network volume anywhere now gets the "ownership is not checked" warning instead of being refused for an owner the volume cannot report. A volume that cannot say whether it is local is treated the same way, so the warning shows instead of the check running on a guess.
- A workspace merge into a workspaces folder that is reached through a link that sits in or leads to shared or synced storage now stops before it writes anything and says so (the merge did not start and nothing was changed, with the folder advice a Config save gives there, ending in merge again), where it used to copy files, move its journal along and stop at the config step. A merge already under way when the link appeared stops before its next step with its files and journal as they are, and Resume goes on once the link is fixed; its message ends in resume the merge.
- A workspace merge into a workspaces folder that is a link into shared or synced storage now stops before it writes anything and says so (the merge did not start and nothing was changed, with the folder advice a Config save gives there, ending in merge again), where it used to copy files, move its journal along and stop at the config step. A merge that was stopped part way and is resumed after the link appeared stops before its next step with its files and journal as they are, and Resume goes on once the link is fixed; its message ends in resume the merge. A merge with a journal on disk is treated this way even when the journal counts no step yet, because the count is saved after the step and can lag the last file placed; only a merge with no journal says nothing was changed. The link is checked when a merge starts or resumes, not between its steps: a merge still running when the link appears carries on, and the steps that save config.yaml refuse it.
- A workspace merge into a workspaces folder that is a link into shared or synced storage now stops before it writes anything and says so (the merge did not start and nothing was changed, with the folder advice a Config save gives there, ending in merge again), where it used to copy files, move its journal along and stop at the config step. A merge that was stopped part way and is resumed after the link appeared stops before its next step with its files and journal as they are, and Resume goes on once the link is fixed; its message ends in resume the merge. A merge this Mac has begun is treated this way even when its journal counts no step yet, because the count is saved after the step and can lag the last file placed; only a merge this Mac never began says nothing was changed. The link is checked when a merge starts or resumes, not between its steps: a merge still running when the link appears carries on, and ends through the link unless a step that saves config.yaml has a change to save and refuses it.
- Finishing a workspace merge that an earlier version of the app started now says how many of its backup folders this workspace already holds, how many stayed in the moved folder, and how many unfinished backup copies the earlier version left hidden in this workspace's backups folder. Nothing is deleted.
- The workbook's Compliance Posture sheet reads "Not counted" in the Status column of a security row (FileVault Encrypted, SIP Enabled, Firewall Enabled, Gatekeeper Enabled) when more than half the Macs did not report that control, where it read GREEN over the few that did (SIP at 1.0% with 100 of 101 Macs unreported, for one). The HTML report's tile for it has no colour either. The Value column is unchanged, and a control with a measured failure or warning still reads RED or AMBER. The note under the table lists the Macs that did not report, and the policy line says what Not counted means.
- A `branding.logo_path` outside the workspace now waits for a Confirm at first sight on a shared workspace, like an absolute report folder: reports show no logo until you confirm it in Config Doctor. A relative `branding.logo_path` that climbs out of the workspace with `..` is no longer read, as a report folder that does so already was not: the report has no logo and the run log says to use a full path.
- When a scheduled run, or the app's own daily catch-up collect of a workspace you have not opened, is the first to see a shared workspace on a Mac, the webhook and a Protect login other than the workspace's own wait for a Confirm in Config Doctor, and the run logs one `[warn]` naming the workspace. A workspace first opened in the app or with the command line works as before. Settings and Config Doctor looking at another workspace's login no longer record a first look at it.
- Config Doctor's Confirm on a changed value that is longer than the row can show is refused, as one with hidden characters already was: the row says to retype the value in the app, which saves and confirms it.
- A workspace on storage the app counts as local whose `config.yaml` does not load now has its Jamf Pro backup held when you press Back up now, with the run marked Partial and a Needs attention item, until `config.yaml` is repaired (Config Doctor says why it cannot be read). A scheduled or command-line backup of it stops with that error instead. A workspace with no `config.yaml` still backs up.
- On Backups, the pill after Back up now reads Partial, in amber, when the Jamf Pro part was held back, as the run record does, instead of EXIT 0. A run that failed still shows its exit code.
- With notification detail on full, the daily heartbeat and the success card add a "Jamf Pro backup" line when the next backup would hold Jamf Pro back (no choice made yet, waiting for confirmation on this Mac, or config.yaml could not be read), in fixed words with no path. A workspace with nothing held back gets the same cards as before. A backup run that is Partial still posts no success card.
- When the automatic removal of account names from saved snapshots does not run because of another workspace, the run log now says so in one warning, for the first such workspace it finds, that names that workspace and the cause, with no path: its `config.yaml` cannot be read; the app cannot use its data folder; it shares a snapshot folder and the app cannot tell from its `config.yaml`, a line it cannot read included, whether `keep_account_names` is true or false; or it may keep names and its `config.yaml` does not load or its `retention.archive_dir` cannot be read as typed. When the workspaces folder cannot be listed, the warning says that and names no workspace. The removal still waits, as before. When the first one it finds keeps names on purpose, there is no warning.
- The reason a `config.yaml` that is a link or has another hard link was not read is shown in the app's language inside the "could not be parsed" message and the onboarding message that says a kept `config.yaml` cannot be read. The log and run record keep the English text.
- The workbook's Compliance Posture sheet adds a line under its "Compliance bands" line, "Not counted means no Mac is left to grade or most Macs did not report the control.", when a security row reads "Not counted" under the default security policy; it was only there when a control's grading had been changed. In that case the rows below it, the table included, move down by one row; no column changes. If a script or another tool reads this sheet by row position, check it against a new report.
- The workbook's Executive Summary "Score —" rows add the same note as the Security Posture score card when most Macs did not report a control, such as "100 of 101 Macs did not report SIP, so 100.0% is of the 1 that did", after the share and points in the same cell. A row for a control most Macs reported is unchanged.
- A run whose Patch Failures or Update Failures scan cannot be read now ends partial: exit 7, with `[partial]` and `[fail] Patch Failures` or `[fail] Update Failures` in the log, where it used to finish with exit 0. The tab is still written and says the scan could not be read. This covers a scan that holds `null`, is not a list (for updates, is not an update file the OS Updates screen can decode) or was refused (a link, or a folder where the file should be); a scan that was never collected still leaves the tab out and the run clean. A script or schedule that reads the exit code of a Jamf Pro `generate` run sees 7 for these.
- `jamf-reports generate`, `html`, `collect`, `backup` and `schedules add` now stop with one error line when a workspace's config.yaml does not load, and the line says to run `jamf-reports check --profile <name>` for what to fix. `generate` and `html` used to print the message twice, with the file's path, and say nothing about `check`.
- "Jamf binary missing" is now judged the same way on the Devices list, Outreach, the HTML report and the workbook's Check-in Health list, on the merged Mac as Devices and Outreach already read it: a Mac that has never checked in, and that either the devices list or the compliance list calls unmanaged. A Mac with no managed flag of its own that only the compliance list calls unmanaged is now listed as missing the binary in the HTML report and the workbook's Check-in Health list, as it is on Devices and Outreach, and a Mac the two lists disagree on counts as unmanaged for this check whichever came first, while its Managed column keeps the devices list's value. A check-in either list carries clears it. Some Macs can move between groups in those two lists, so check a new workbook and report before comparing it with an older one.
- A scheduled backup that kept nothing because a product waits for your answer (for example whether Jamf Pro may be backed up to shared storage) now sends the same "Scheduled run failed" webhook card as a failed one, naming the product and the reason. The run still reads Partial.
- A Jamf Pro backup no longer starts when the disk has less free space than the newest backup kept takes, plus 100 MB. It ends as failed and says how much is free and needed, and a scheduled one sends its failure card. When the free space cannot be read, the backup runs as before and its log says it was not checked.
- A run that ends because the app found the disk full now says that: a folder that could not be made, a backup that could not be moved into place, or a report that could not be written. (A disk that fills while jamf-cli writes its own export is still told by jamf-cli's exit code.) The message for a folder that failed for another reason names the folder and its permissions, not the disk.
- A report that cannot be written (no permission, a read-only volume, a share that is gone, a full disk) now names the file, its folder and the reason, and the failed run says that the folder or the disk stopped it. Before, Run History and the schedule's row said it was usually a network error, and a schedule that tried again could send a failure card for each try instead of one a day. This covers the workbook, HTML, PDF, inventory CSV and the consolidated fleet reports. The warnings for a CSV folder, run manifest or `Latest` folder that could not be written name it too. A failed `jamf-reports generate`, `html`, `collect` or `backup`, and a collect that fails in the app, now record their cause in Run History as a scheduled run does.
- A scheduled backup that fails because jamf-cli timed out, the login keychain was locked or the server could not be reached is now tried once more the same day, at least an hour later, by the Mac whose run failed. The failure card is still sent at once and says that a second try follows; if it fails the same way there is no second card, and Run History shows both. A failure a second try cannot fix, such as a rejected sign-in or a full disk, is not tried again.
- A workspace with only Jamf Protect has no backup in this version. A backup schedule that includes one now says so in its log line, instead of saying there is nothing to back up.
- A run over every workspace now also logs why it leaves out a Jamf Protect or Jamf Security Cloud login, or a Jamf Protect workspace this Mac has not confirmed. Before, those were left out without a line.
- Dates and times on the app's screens (run history, the report list, schedule rows, backups, update checks, extension attribute and Protect snapshot days) now follow the Mac's region, so a Mac set to the United Kingdom reads "22 Dec 2026 at 14:05" and one set to the United States "Dec 22, 2026 at 2:05 PM". A cell that shows the day alone uses the region's numbers ("28/01/2026"), and a date that could not be read shows a dash. Reports, the log, file names and command-line output keep their fixed English form.
- On Automation, a schedule's cadence is now a sentence in the app's language with the time in the Mac's region ("Every Monday at 07:30", "Day 1 of each month at 6:00 AM"), in the schedule list, the Next up card and the new-schedule preview, and the countdown uses the language's short units ("2d 3h 5m"). A schedule search finds the words shown under a name and in the row's hover text, as well as the stored text. The command line and the schedule file keep the stored form.
- Category labels, name sorting and search on the Audit, Reports and deployment screens follow the language's rules: a translated category no longer gets every word capitalized, "Mac 2" sorts before "Mac 10", accented names sort beside their letter, and a search for "cafe" finds "Café". A device type or model that jamf-cli reports is matched the same way on every Mac, whatever its region.
- A list inside a sentence (the stale rule's "check-in, inventory update or contact", the shared-config dialog's held and reviewed settings, the Overview's "Not shown for" line) is joined with the app's language's own separator and last word, so Japanese reads "A、B、またはC". English reads as before, except that the dialog and the Overview line now say "and" before the last item.
- The order of rows in a report no longer depends on the Mac's region: the patch velocity, fleet drift, security agent and security gap lists sort names the same way on every Mac, so two Macs writing the same report produce the same rows in the same order. A Mac set to the US region sees no change.
- A date custom EA whose values look day-first ("13/02/2026") now gets one warning in the run log naming the field: the app reads slash dates month-first, so such values are dropped and others may be read as a different day. Nothing in the reports changes.
- An exception whose `expires_date` cannot be read, for example "26-12-31" or "12/31/2026", is now marked "Not valid" in the HTML report instead of looking in force, and Config Doctor names the exception and the date. Write it as yyyy-MM-dd.
- A `profiles:` block the app refuses no longer counts as a Protect-only workspace unless this Mac had already accepted it as one: its reports keep every section, and the run log says why in either case. Its scheduled runs are skipped with that reason, as before.
- The backup warnings and the example config now say that a Jamf Pro backup made with jamf-cli 1.40.0 or later also holds the action log, with names.
- `jamf-reports check` numbers two security agents, or two mSCP baselines, whose long names
  read alike once cut: the later one is shown with ` (2)`, in config.yaml's order, as on the
  screens.
- The workbook's mSCP chart titles, a Mac's risk line on its device page and Config Doctor's baseline cross-check number those look-alike names too.
- Names that read alike are numbered faster.
- A name that holds "unauthorized", a listed item's or the server's own, no longer hides that the server was not reached, a sign-in that got no answer is no longer reported as rejected, and the Generate sheet, Settings and the Jamf School and Protect setup check no longer send you to your credentials for a DNS, connection or certificate failure.
- `jamf-reports generate`, and every workbook made in the app, now refuse a workspace where nothing has been collected yet: exit 1, "No cached jamf-cli data found in <folder>. Run 'collect' first.", and no file. Before, a Jamf Pro report with a Cover (the default and the executive one among them) saved a workbook of dashes, and a Jamf School report one with no tabs, and both ended with exit 0 and became the newest report. One collected source is enough to generate. The app's screens show that sentence. A scheduled run whose collect brought nothing says that instead; one that gave way to a refresh in the app, or to another Mac in a shared workspace, is not a failure. `jamf-reports html` still writes its page, which says what was not collected.
- The consolidated fleet workbook says under the figures on its Fleet Summary sheet, and the fleet CSV in `Note:` lines, when a workspace's newest daily summary or its summaries folder could not be read, and which day its figures are from instead, or that a workspace is Protect-only and has none. A run that writes no fleet CSV for a group says why, in `_fleet-reports/fleet-reports.log` too.
- The chart titles on the fleet workbook's Compliance sheet number baselines whose names read alike.
- The Jamf School workbook writes its Device Health tab even when all it can report is that the per-device details could not be read. Where a scan was collected and the device list did not read, that line says "could not be read" instead of "not collected yet".
- A period report says when an extension-attribute results file could not be read whole: the Period report sheet says why no attribute is offered, and the workbook's About sheet names the date of the file whose values are left blank.
- A count that cannot be read shows a dash, not 0, in the Hardware Models sheet and on the Policy & Profile Health screen, and a total that needs it does too.
- The Cover's "Not in this workbook" row also names a sheet whose saved data holds `null` and that has no tab of its own to say so, such as Compliance Devices or MDM Command Health.
- The webhook card for a scheduled or command-line run that ends Partial (exit 7), such as one where a source did not land, now says Status: Partial in a warning colour instead of Success. If something matches on the card's status, expect Partial for these runs.
- Scheduled backups without a Jamf Pro part, where Jamf Pro is declined on shared storage or its part failed, have ten places of their own. Each was deleted as soon as a newer one had a complete Jamf Protect part, so a workspace that backs up only Jamf Protect kept a single backup. They still take no place from the backups with a Jamf Pro part. One that is older than ten kept backups with a Jamf Pro part goes, unless it still waits for a later backup with a complete Jamf Protect part. No clean-up run deletes a backup that it would have kept before. After you turn Jamf Protect off, up to ten can stay until you delete them.
- `jamf-reports check` now exits 1 where a backup schedule on this Mac covers a workspace, a Jamf Pro backup is expected, and its `backups` folder is a link, is not a folder or cannot be read. The finding's id is `backups.folder_unusable`.
- `jamf-reports check` has new finding ids. Four of them are failures and make it exit 1: `environment.no_login`, `environment.other_login`, `backups.folder_unusable` and `shared.folder`. The upgrade guide lists every new id with its level, under New check finding ids.
- The webhook card has a new line, `CSV folder: Not written`, at every detail level: on a
  `generate --csv-folder` run whose CSV folder is not written, and on a scheduled run with
  `output.csv_folder` on whose folder is not written.
- The run log has two new line forms for a CSV folder that is replaced:
  `[info] moved the earlier <name> to the Trash. Files only it holds: <files>`
  (up to five names, then `and <n> more`), and
  `[warn] what is left of the earlier <name> was kept as <new name>: <reason>`,
  with `in the archive folder` before `was kept` where the old folder is in the archive.
- A replaced CSV folder that got a file while it was being replaced, or could not be checked or
  removed, is now kept as `<workbook name>_csv.recovered-<number>`, which can appear in the reports
  folder or in the archive.
- On an attribute's tab, the `(pass)` row label now shows the `true_value` from `config.yaml`
  without the spaces before and after it.
- Counts for a yes-or-no attribute, and which versions a version attribute's tab marks Current or
  Outdated, may differ on the next report. This is where `true_value` or a current version has a
  space before or after it, where `current_versions` holds an empty entry, or where `true_value`,
  a current version or a collected value has a Turkish dotted or dotless i.
- A folder in config.yaml that is not read as typed is refused, and the app says which line it is and what to do. Until now most of these counted as not set, and the default folder was used; with quotes that do not match, or a number in `retention.archive_dir`, a folder named after what was read was used. This concerns `jamf_cli.data_dir`, `output.output_dir`, `output.archive_dir`, `retention.archive_dir` and `charts.historical_csv_dir` with a tab or a wrong indentation, a missing colon, quotes that do not match, a number without quotes, the folder on the line below its key, or a second block of the same name further down. While the data folder is refused, nothing is collected, no report is made and no old snapshots are cleaned up. While the reports folder is refused, reports go to Generated Reports; while the folder for the trends is refused, the summary goes to snapshots. A line that only repeats the default changes nothing. Config Doctor lists each such line. In a report's run log, the line for a data folder that cannot be used, for any reason, now starts with "jamf_cli.data_dir is not used:" and gives the reason; it was "could not resolve data_dir for" and the workspace.
- A backup that was kept but lacks its Jamf Protect or Jamf Pro part now sends a webhook card, "Backup is missing a part", with the reason, from a schedule and from `jamf-reports backup`. A part held back by a setting or an open choice is told once, and again when the reason changes or comes back; a Protect part that failed is told each day. The card of a backup that failed names the missing part as well. The run's last line then says "without Jamf Protect", and the command no longer posts a success card for it. Exit codes are unchanged. The command also sends a card now when it kept nothing because a product waits for your answer. With Jamf Pro backups turned off for the folder and Jamf Protect held back or not connected, every backup keeps nothing; that is told once as well, in a "Scheduled run failed" card.
- The run log now says when a metric alert, and the background item's output when a missing-backup card, is not sent because this Mac has not confirmed the webhook. The webhook card's "CSV folder: Not written" line now shows with notification detail on minimal too.
- In a shared workspace with `retention.mode: delete`, each Mac now confirms the limits as well: `snapshot_keep_days`, `snapshot_keep_count` and `include_summaries`. Config Doctor shows them with the mode, and one Confirm accepts all of it. When one of them changes in config.yaml, a Mac archives old snapshots by the limits it accepted instead of deleting them, and its run log says so, until you confirm. A Mac that already confirmed `delete` keeps the limits it finds after the update and asks nothing, if config.yaml still says `delete` then.
- In a shared workspace, the run log now has the line `[warn] retention: archiving instead of deleting until retention.mode is confirmed on this Mac (Config Doctor)`. It is written by the daily clean-up when it archives although `config.yaml` says `delete`, whether or not any file is old enough to move: because this Mac has not confirmed `delete` yet, or because one of the limits it confirmed has changed. It comes back with each day's clean-up until you confirm in Config Doctor. It is not written when the clean-up does not run, as when retention is off or the limits in force are 0 days and 0 kept.
- A backup whose Jamf Pro part is complete and whose Jamf Protect part was skipped, after a `[warn] Jamf Protect not backed up:` line, now logs `[warn] backup written without a Jamf Protect part: <folder>` where it logged `[ok] backup written: <folder>`. A script that matches the old line needs the new one. A workspace without Jamf Protect logs the old line as before.
- Leaving demo mode no longer deletes anything. Versions before 2.8.1 could create a workspace named meridian-prod while in demo mode. If you have one that holds nothing you use, turn demo mode off, select it, delete any schedule for it in Automation, choose Reveal Workspace in Settings, and move that folder to the Trash.
- `jamf-reports check` and `jamf-reports check --json` hide more passwords, tokens and keys in their text, by the same rules as a shared log. A word that only looks like one can read as hidden. The levels and the exit code do not change.
- A device page labels the app's own risk score "Junco risk", and hovering a risk level on Devices reads the same, so it is not taken for Jamf Security Cloud's risk category. The column on Devices and in the CSV export is still headed "Risk".
- HTML report: each group title is now a heading, so a screen reader can list the report's sections and jump between them.
- HTML report: every Cleanup analysis tab can now be reached with the keyboard, and a printed or PDF copy shows every category's list under its name instead of the first one only.
- HTML report: the selected Cleanup analysis tab is now marked by an underline in the accent colour instead of being filled with it, so its text stays readable with a light branding colour.
- HTML report: long names in the bar charts now wrap instead of being cut off.
- Stale, contact and check-in figures are now judged at the date their data was collected, not today: the Health Audit's contact gap, mobile stale and Management card counts, and the Jamf School stale count on Overview and in Present. The Management card counts check-ins to the newer of the computer inventory and device compliance files. With older data these figures can differ from before.
- MDM profile expiry in the Devices list and on a Mac's page, and identity certificate expiry in the Devices list, are now judged at today's date, as the Health Audit's Management card already judges them. With older data, a Mac can now read as expired there.
- The Compliance Posture sheet's note about Macs that did not report a control now says the percentages above still count every Mac. The old wording said they were left out of them. No figure changed.
- While the Period report sheet writes its workbook, a scheduled or command-line run started from outside the app in those seconds is not run then and exits with code 75, as during any other report run.
- Reports and the daily summary now count a device's days since check-in, inventory or contact to the day its data was collected, not the day they are made. The HTML report prints that day on its follow-up list, and the workbook sheets that count to it name it in their subtitle. A report made later from older data can show fewer stale devices, smaller day counts and more contact gaps than before. When the two Mac lists are from different days, the newer file's day is used, on the Devices list and Offline Outreach too, except for the device compliance report's own check-in day counts, which stay as of that report. When the device compliance file is the newer one, contact gaps on the Devices list and Health Audit can go down. On the Devices list and Offline Outreach, a Mac whose check-in is later than the file's date now counts as 0 days instead of not being counted. Saved days made from older data may step down once in Trends. Certificate, token and release dates are still counted to today.
- These workbook sheets' subtitles now name the day their ages are counted to: Check-in Health, School Stale Devices, Mobile Inventory, Mobile Fleet Summary and Management Health. When `thresholds.stale_basis` counts inventory or contact, Active Devices, Compliance Posture, Patch Summary Dashboard, Executive Summary and Device Compliance also name the day the inventory or contact date is counted to. No row or column moved.
- A Config save leaves a section of `config.yaml` as you typed it when it holds a line or a value the app could not read, for example a setting without its colon, a line indented with a tab, or `archive_enabled: yes` where the app reads only `true` or `false`. The screen names each setting or line, shows the default only for a setting whose own value was not read, and saves your other changes.
- A collect, a report or setup in the app, and `junco collect`, no longer rewrite a `jamf_cli` section that holds something the app could not read. When no login could be read, they go on, and a collect or a report says so in a `[warn]` line; when another login is named, they stop with an error. A `config.yaml` that does not load still stops them all.
- Removing account names and purchasing details from saved snapshots covers the folders a workspace merge keeps, and the app's default data and archive folders after a setting names another one. A merged folder keeps its names when the merged workspace's own settings set `jamf_cli.keep_account_names` to anything but `false`, when they cannot be read in full or do not load, or when there are none to go by. The removal is final there too, and a folder you set earlier or moved elsewhere is not included.
- Removing Lost Mode text covers mobile device snapshots a merge copies in and the folders it keeps. It runs after the collect, for part of the scan budget and for at most five minutes on a shared workspace, and the next collect continues it. This check does not download a snapshot stored only in the cloud; it checks it once it is on the Mac that collects.
- Config Doctor says how many of the mobile device snapshots it has listed are not yet checked for Lost Mode text. It also says how many merged workspace folders kept their account names and why, and which merge to finish, or which Mac to wait for, before the rest are checked.
- Before a merge, the sheet says what happens to account names when the two workspaces have different settings for them.
- Removing old webhook addresses and credentials covers `config.yaml`, its dated `config.yaml.bak-` copies, a `.recovered-` copy of either, and the run logs in the folders a workspace merge keeps. Other copies there, such as `config.yaml.broken-` files and `config 2.yaml`, are left as they are. The `config.yaml` of a workspace in use is not changed. Removing an address or a credential does not cancel it: if someone who should not use it may know it, replace it where it was issued.
- Removing account names does not run in a workspace while another workspace that keeps account names, or may, stores or archives snapshots in the same folders, whether `config.yaml` names those folders or they are the defaults. A merged folder keeps its names while such a workspace keeps or archives snapshots inside it. Config Doctor's account-name row, and the message when Remove account names is refused, name that workspace and the reason.
- A workspace whose `config.yaml` cannot be read also holds the removal back in the other workspaces. So does one that keeps account names, or whose `keep_account_names` is neither true nor false (a line the app cannot read in its `config.yaml` counts as neither), while its `config.yaml` does not load or its `retention.archive_dir` cannot be read as typed. Merged folders keep their names while the `config.yaml` of any workspace in use cannot be read or does not load. When another workspace's `config.yaml` cannot be read and that alone holds back an automatic removal, a warning in the log names that workspace.
- Removing account names or Lost Mode text records each saved snapshot it cleans, or reads and finds clean, by the size and the date, to the second, that it wrote or read. A snapshot that then has another size or date is read again by a later removal.
- Of the merged folders, Config Doctor's Remove account names changes only those that were ready when its confirmation opened. One that becomes ready after that is left for the next removal.
- Config Doctor's row about merged folders that kept their account names suggests the Trash only when it finds no workspace's own folder or snapshot folders in any of them. In a workspace that keeps account names, the number of merged folders it suggests moving to the Trash leaves out those a workspace uses.
- When only the source workspace keeps account names, the merge sheet lists which copied files a later removal changes, which details stay in them and which files it does not change. When only this workspace keeps them, the sheet says that moving the source folder to the Trash removes the names in it for good once the Trash is emptied.
- When a workspace merge is resumed, the app's records of the source workspace's finished clean-ups stay in the moved source folder, as they do in a new merge.
- When a workspace's folder is a link to a merged workspace's folder, the `config.yaml` there and any `config.yaml.recovered-` copy are not changed. Old webhook addresses and credentials are removed from its `config.yaml.bak-` copies and run logs. Removing account names in another workspace leaves the snapshots there to the linked workspace's own removal.
- The run log says when merged folders were left out of the check for old webhook addresses and credentials, and lists the possible reasons: a link, a folder that cannot be listed, or a wait for a merge or another Mac.
- Config Doctor's count of mobile device snapshots not yet checked for Lost Mode text includes those an earlier check left in a merged folder that now waits, or in a folder that cannot be read.
- When a collect that has started stops with an error or is cancelled, the run log says in one line that older saved files were not checked for Lost Mode text, web addresses and account names.
- When another workspace holds the removal of account names back, Config Doctor's account-name row and the message when Remove account names is refused show the one reason that applies and name that workspace; when the workspaces folder cannot be listed, they say that and name none. The two shared-workspace confirmations say that something can hold the removal back, without listing the cases, and the one for stopping says to set `jamf_cli.keep_account_names` to `true` first to keep the names in this workspace. The account-name row that `jamf-reports check` prints, the lines `jamf-reports treat-as-shared` prints for account names and the run-log warning change their words too, so check anything that reads them; the number and order of the lines `treat-as-shared` prints stay the same. The Treat as shared confirmation opens as a sheet that scrolls, with the same title and buttons.
- The Stop treating as shared confirmation opens as a sheet that scrolls, with the same title, text and buttons. In both shared-workspace confirmations, Space scrolls the text down a page and Shift-Space scrolls it up.

### Removed

- The experimental Jamf Protect deep dive (the Kill-Chain Stage card and the per-device alert timeline) and its Settings switch; links to and hidden-screen settings for Security Posture and Jamf Protect keep working.
- The Computers, Device Lookup, Mobile Devices and Jamf School Devices screens, replaced by Devices and each device's page. Some of what they showed has no new home: the list of snapshot files Computers read (each reading names its source and date instead), the Collect-now banner and freshness chips (the list shows the date of each source, and Refresh rereads them), the session-only "Stale after days" stepper (the stale rule in config is unchanged), Copy User Email, the risk colour key, Device Lookup's "Open Computers in Jamf Pro" button, Mobile Devices' configuration profile table (the workbook's Mobile Config Profiles tab keeps it), its managed-app count and prestage name per device, its version chart with Export PNG (Fleet shows the versions), and its Activation Lock share. Searching Jamf School devices by model or OS no longer works.
- A scheduled run that fails now says why, in place of a guess at a network error: a rotated or expired API secret, a missing or out-of-date jamf-cli, a config.yaml that could not be read, a locked keychain, a refused permission or a timeout. The Automation row, the Overview line and, for one failing schedule, the banner name the cause and where to fix it; a cause the app cannot name keeps the old wording, and the next good run clears it.
- A scheduled Jamf School or Jamf Protect run whose every call is refused at sign-in now names the sign-in as the cause, as a Jamf Pro run does, instead of "usually a network error". A Protect-only run that fails for want of permission or on a locked keychain names that too, and the sign-in message now reads "credentials", since a School key and a Protect login are not an API client.
### Fixed
- Turning off a source that is on by default in Data Sources now asks with one sentence, "A collect on this Mac will no longer update this source.", in place of sentences about what the screens, the reports, the daily summary and the Security Score do next.
- The Devices list now judges MDM profile and certificate expiry again when you refresh it, or when it next reloads on a later day, not only when it reads new data.
- A data file stamped later than this Mac's clock now counts only to the current time in the mobile findings, the School Overview's device tiles, Present and the Protect alert ages. Until the next collect, a Devices list loaded earlier can then sit up to 26 hours behind a screen loaded now.
- With unmanaged devices left out, Trends, Overview and Present no longer fill a day's missing mobile figures from the full device list. Such a day shows no mobile figures instead of figures that count the devices you left out.
- The Overview's AI summary of a fleet with no Macs, on a day every mobile device was left out as unmanaged, now says they were left out instead of reporting 0 mobile devices.
- The Blueprints screen no longer freezes on a large fleet. At 10,000 Macs it could stop responding for more than 20 seconds on every visit.
- The Extension Attributes screen loads faster on a large fleet.
- The Period report sheet no longer freezes on a large fleet while it opens, while the period changes or while the workbook is written. It shows that it is reading. Generate now holds off other runs until the workbook is written, and says so in the sheet when it has to wait for one.
- The removal of account names from saved snapshots now also covers files saved by older versions of the app.
- Counts and command names in saved files that no fleet produces are now handled, and the app stays open.
- Connecting Jamf Pro, Jamf School or Jamf Protect now checks whether another workspace uses the jamf-cli login of that name. If one does, setup names it and asks for another name; when that cannot be checked, nothing is sent. **Add environments** now checks every jamf-cli login first, and sends nothing when the list cannot be read.
- **Open** on a report, a CSV folder or `config.yaml` now opens only those kinds of file, in your default app for the type. For anything else, or when the item is no longer there, a message says so.
- A report or backup that came due while the background item was still busy with its own long run now runs on the next check, instead of being skipped.
- After a run longer than 15 minutes, the background item no longer acts as if the Mac had been off, so a daily collect no longer catches up early.
- A daily schedule set just before midnight now runs every night, not every other night.
- A collect that stops late in the day is now continued for up to a day after it started, instead of being dropped at midnight; the next morning's catch-up still runs. This replaces the earlier rule that a stopped collect was continued until midnight at the latest.
- When a scheduled collect stops early and nothing will continue it (the schedule was switched off, a later run replaced it, or its day ran out), Run History now says how many sources were not collected, and a schedule that is on also sends a webhook card.
- In a shared workspace, a split collect that leaves its remaining sources to another Mac's recent collect now checks each one. When all were collected the run reads OK; any that were not are named in Run History and counted on a webhook card.
- A night's run that stops without finishing now reads overdue on a daily schedule set just before midnight, also when the run the night before started late, past midnight. Before, that earlier run's finish counted for it and nothing said so.
- A Jamf School device scan that was started and left no snapshot is no longer counted as collected because another file is in its folder.
- A daily collection now catches up in the morning when the Mac slept through the night during a run that then stopped without finishing. Before, that run hid the night and the next collection waited for its scheduled time. One limit: after a restart, or more than 15 minutes of sleep, during a run that stopped without finishing, a report or backup that came due during that run is reported overdue instead of running late.
- The Health Audit note and the "Require snapshot manifest" description now say which snapshots the integrity check covers.
- With "Require snapshot manifest" on, a problem in the app's own collect records no longer stops the workbook, HTML, PDF and Jamf School reports. The Health Audit still shows it.
- French: the message for a report period with no collected data no longer reads as "all clear", the backup notes about a skipped or failed Jamf Pro part no longer use the English word "Diff", and a weekday schedule now says Monday to Friday.
- Spanish, Italian, German and Brazilian Portuguese: the message for a report period with no collected data no longer reads as "all clear". Spanish and Italian backup notes say that the backup holds only what Jamf Protect exported, a weekday schedule in Brazilian Portuguese says Monday to Friday, an Italian instruction to reread a copy is worded in the app's usual way, and the Spanish and Italian weekday schedule labels are shorter so that the Schedules list shows them whole.
- A CSV folder kept as `<name>_csv.recovered-<number>` could, in rare cases, be deleted by another run without a word, with files of your own in it. A file kept as `<name>.recovered-<number>` on a network share could be overwritten by another Mac's. Neither happens now, and the number in these names is longer.
- When a later install removes an old `JamfReports.app` beside Junco and cannot leave its link, the old app now goes back to its place, so scheduled runs that use it still start. If something else has taken the name or the move back fails, it stays in the installer's holding folder, which the installer log names.
- When the install renames the app to Junco but cannot leave a link at the old name, installing the package again before you restart the Mac now tries the link again, and where that works, scheduled runs continue. The install can succeed without making it, for example when something else has taken the old name, so check that `/Applications/JamfReports.app` is a link. If the Mac has already been restarted, open Junco and then restart the Mac.
- The 3.0 package now puts the old app back beside Junco when it renames it and cannot leave a link at the old name, so scheduled runs that use it still start; the next 3.0 package install tries again.
- If an older copy of the app was opened and then removed, opening Junco now sets up the background item again, and on a Mac not restarted since, scheduled runs can come back with no restart. Open Junco, then restart the Mac, to be sure of it. macOS may show its background activity notice again.
- Security Posture's Actively Exploited Vulnerabilities card says "at least", on its number of
  vulnerabilities and on a row's list of IDs, when what the SOFA feed says about a later release
  could not be read in full, instead of giving the part it read as the whole. A Mac for which that
  leaves nothing to name is counted as not judged, not as up to date.
- A value with a Turkish dotted or dotless i now matches what you typed in `config.yaml`: the on and
  off words of the security policy, and a yes-or-no custom attribute's true value. Such a value
  could be left unmeasured or counted as a fail, on any Mac.
- A space typed before or after a custom attribute's true value or a current version in `config.yaml`
  no longer counts as part of it. The attribute's tab could show no Mac passing, or a current version
  as outdated.
- A date shown or used beside collected data is now the date of the file that data was read from.
  Before, another file could date it: one a sync service or another Mac added during a read, an
  empty mobile inventory file beside a device list, a device list beside mobile inventory rows, an
  empty computer list beside compliance rows, or newer patch or compliance data beside an older
  computer list, which could keep the stale-data banner away. A copy of a list saved outside its
  folder no longer dates a credential expiry or clears earlier enrollment token expiries.
- **Install command-line tool** in Settings now replaces only a link this app made. A link to anything else is left where it is and named, and the message says when another `jamf-reports` may run instead of the new link.
- **Install command-line tool** in Settings now needs the app to be in `/Applications`, and the
  reasons it gives when it cannot install are now translated.
- **Install command-line tool** in Settings now writes the `jamf-reports` link again when the link
  is this app's own but does not name the app's program directly, such as one that goes by way of
  the old `JamfReports.app` name, or a relative link. It reported such a link as already installed,
  and one by way of the old name stops working when the link at that name goes. Where the app
  cannot write the folder, it shows the command to run.
- The app no longer closes when it reads a damaged file and saves it again.
- A damaged run record in a workspace no longer stops the runs after it.
- Shared logs and diagnostic bundles now hide a long workspace or login name where a message shortens it.
- The Summary of a backup diff, and what Copy takes from it or from Raw, hide the values of passwords, keys and tokens wherever a changed object holds them. A hidden change still shows which field changed. This is best effort: read a copy before you share it.
- Copying or exporting a log, and the diagnostic bundle, no longer hang on a long run of letters and digits.
- When a workspace is merged into another, a damaged run record is no longer copied along. It stays in the moved source folder.
- The Summary of a backup diff, and what the Copy button takes from it or from Raw, hide more forms of passwords in scripts. The line above the diff now warns that Raw shows them.
- The Summary of a backup diff says which secret changed when the secret has several parts, for example "client_secret.value". It named only the part, and two secrets could read as one change.
- What Copy takes from a backup diff, and the Summary, hide more of a private key that is cut off, and of what stands behind it. The masking hides the common forms, not every secret: read a copy before you share it.
- The Summary of a backup diff, what Copy takes from it or from Raw, shared logs and diagnostic bundles hide more passwords, tokens and keys. Shared logs, diagnostic bundles, webhook cards and the text given to the AI features now hide private keys too. A setting that is only named after a password can read as hidden. This is best effort: read a copy before you share it.
- The HTML report's Mac count history leaves out a day on which a macOS version count could not be read, and the run log names the day. It showed too few Macs for that day.
- Config Doctor, the Backups screen and Needs attention now say that backups from the command line, not only scheduled ones, use up the three that still run while nobody has chosen whether Jamf Pro may be backed up to shared storage.
- Config Doctor and Data Sources no longer say that a shared setting was changed on another Mac when it only waits for your Confirm on this one.
- On the Backups screen, a backup that was not finished, is dated in the future or has a record file that cannot be read says so in its row, for VoiceOver too. Such a backup sorts last, and nothing said why.
- New Backup on the Backups screen refuses a label that begins with `scheduled-` and says why. The clean-up of old scheduled backups took such a backup for a scheduled one and could delete it. A backup already saved with such a label still counts as scheduled.
- An error on the Backups screen after a backup, a diff, a delete or a changed choice no longer offers Open Run History, which has no record of it. When the latest backup was made with New Backup and its Jamf Pro or Jamf Protect part failed or was skipped, the lines about it no longer send you there either, and for Jamf Pro they say where to look instead.
- When the last backup that runs while nobody has chosen whether Jamf Pro may be backed up to shared storage has used its turn, Needs attention and the run log say that Jamf Pro backups are stopped until the choice is made, instead of "0 more backups run first".
- The Backups screen no longer says that scheduled backups stop while nobody has chosen whether Jamf Pro may be backed up to shared storage. After the first three they go on without their Jamf Pro part and read as Partial.
- A backup schedule for all workspaces that leaves a workspace out no longer counts as a sign that this workspace relied on scheduled backups. Unless another backup schedule that covers it has succeeded on this Mac, its Jamf Pro part is held back from shared storage until someone chooses, instead of after three more backups.
- When the second try of a failed backup cannot be saved, it no longer runs after Run History said that it would not.
- Shared logs and diagnostic bundles hide a folder or device name in more cases, and write `REDACTED_REST` where they leave the rest of a log out.
- A backups folder that is a link, or that this Mac may not open, is no longer taken for "nothing to say". Needs attention, one webhook card, the Backups screen and Config Doctor say that backups cannot be kept or checked there. The Backups screen said that there were no backups yet.
- Needs attention items kept in a workspace are read more carefully. A list dated far ahead, from a Mac whose clock is wrong, is shown and then saved with the right date, so it cannot replace newer items later. A message is cleaned and cut when it is read as well as when it is written.
- An item you dismissed in Needs attention, about a workspace nothing can run for, is listed again when what it is about changes or comes back.
- A backup schedule whose time the app cannot read never runs, and nothing said that backups had stopped. Needs attention now lists it and the `notify:` webhook gets one card, both saying that the schedule has to be deleted and added again.
- The clean-up of old scheduled backups no longer lets a backup with no files, or one whose record is dated in the future, take the place of a real older one. Such a folder stays until newer real backups fill the places; one dated in the future is never removed.
- When this Mac cannot read its record of the shared settings it accepted, the skip lines, the refused run, the note after an export and the Config Doctor row now say so. They said that a setting had changed. A setting that only waits for your Confirm is now called not confirmed, not changed.
- On shared or synced storage where nobody has chosen whether Jamf Pro may be backed up, a scheduled backup that wrote nothing (no room for it, or the server was not reached) no longer uses up one of the three that still run. One that wrote a file there still counts, kept or not.
- The Config screen's "saved" and "save failed" marks, and the result of Run now on the Schedules screen, are shown only for the workspace they belong to. Before, they stayed on screen after a switch to another workspace.
- With Manage automation off, the Schedules screen now says why a schedule with a time the app
  cannot read will not run on its schedule, and that Run now still runs it. The Overview no longer
  says such a schedule cannot run at all, and its failing row offers Run History only when there is a
  run to show.
- When a schedule's time cannot be read and its old file from before 2.8 is still on the Mac, the app
  now says that file may still run it, and points to Config Doctor for how to remove it. The
  Automation screen no longer offers to retire an old file that runs at other times than the app's
  schedule does; Config Doctor names it and says to note its times first. Config Doctor also says
  when that schedule is off in the app, or when the app cannot read its schedule list. Retire is
  also not offered while the app's background item is off in Login Items, and Run now no longer
  removes an old file. While that item is off, Config Doctor gives no removal command for an old
  file unless you turned its schedule off in the app, and it no longer calls a file a second copy
  when the app has no schedule for it.
- A schedule with a time the app cannot read (one imported from before 2.8, or edited by hand) is
  now reported as failing: the app's banner names it, and Automation and the Overview say it will
  not run on schedule. Before, it was skipped without a word.
- The getting-started card on the Jamf Pro and Jamf School Overviews no longer ticks “Set up a
  schedule” for a workspace whose only schedule is switched off or has a time the app cannot read.
- A schedule that cannot run at all no longer ticks “Set up a schedule” either, and when it is the
  only failing schedule the app's banner says why.
- A patch failure's status date on the Patch screen is now the day in the Mac's time zone, written
  for its region; it was cut from the UTC time, so it could be a day off. VoiceOver reads the trend
  charts' days the same way.
- Searching Devices now ignores accents, as the other searches do ("Rene" finds "René"), and more
  lists on screen use the app language's own separator.
- In demo mode the Extension Attributes screen keeps its sample names and values in English in
  every language, so its list, value breakdown and definitions table agree.
- A time-zone offset such as +0000 no longer passes for the year, which read a date with a
  two-digit year and a one-digit day as a wrong year in the first century.
- In German, Italian and Spanish the Weekdays schedule now reads as Monday to Friday; the earlier
  words can include Saturday.
- A security agent's connected value now treats i, I, ı and İ as one letter on every Mac, so
  "bağlı" matches "BAĞLI".
- The Schedules list no longer shows an OK status for a schedule that has not run yet.
- The free-space check before a backup and the "Latest" tile in Backups no longer count folders that are not finished backups. They and the clean-up of old scheduled backups no longer count one whose date is still to come.
- A server whose certificate cannot be verified is now reported as one that could not be reached, not as a rejected sign-in, so it does not send you to change credentials that are fine.
- The line under a monthly schedule's name no longer repeats its time ("1st 06:00 at 06:00").
- Config Doctor and `jamf-reports check` now say when they could not tell whether another workspace collects the same tenant: the workspaces folder could not be read, or another workspace's `config.yaml` does not load. Before, the check passed without a word.
- Setting up Jamf Pro, the Platform API, Jamf Protect or Jamf School under a name that jamf-cli already has for another product's login is refused before anything is sent, since it could replace that login.
- A workspace with only Jamf Protect can no longer be left with a login it cannot run on. Remove and Disconnect are not offered for its only login, and connecting Protect there under another name is refused before jamf-cli saves it, with the reason. Before, all three wrote a `profiles` block that nothing could run for, and the connect form filled in such a name by itself ("protect").
- Devices and Outreach no longer date data by a file that could not be read. Collected dates, and the day ages are judged at, now come only from files that were read, for Macs, mobile devices and Jamf School, and so does the HTML report's date for mobile devices. Outreach also says the computers list was not read while it is still drawing from the compliance report.
- The warnings Devices, Outreach and the Overview show when a file or folder could not be read now appear in the app's language instead of English.
- The HTML report, the server health sheets, the workbook's "Data as of" line, and the Protect, Security Cloud, Groups, Audit, Compliance Benchmarks and DDM Blueprints screens no longer date data by a file that could not be read. With nothing read there is no date: Audit says "not read" instead of "Never", and Audit, Protect, Groups and Outreach no longer say no live data was fetched when the files are there.
- Outreach now says when a snapshot it reads could not be read, and which. It no longer says "No computer inventory yet" over a file that is there and unread, or over a `jamf_cli.data_dir` it does not use; that message offers Collect now.
- The Health Audit no longer says "No audit findings yet" or "No unused groups identified" over a saved audit or group analysis it could not read. A warning says it could not be read.
- With a `jamf_cli.data_dir` the app refuses, the Health Audit no longer says nothing was audited or analyzed. A warning names the folder setting, and Config Doctor has a new row that says why the folder is not used.
- Offline Outreach, OS Updates and Patch Compliance no longer offer Collect now over a refused data folder, which the collect would refuse too. They name the folder setting and offer Retry.
- Offline Outreach lists each list it could not read in a warning above the table, by its plain name.
- The HTML and PDF report now lists a mobile configuration profile file it could not read under "Left out of this report", and a mobile device file that links out of its folder even when the rows come from another file.
- The Jamf School Overview keeps a card that says "could not be read" where the device list or the school overview did not read, instead of dropping the device tiles or the counts. Neither Present nor the Device health card reports an unread list as not collected.
- Names from config.yaml and Jamf Pro that read the same once cut to fit are told apart by a number in the score factor rows, the Add factor menu, the Overview agent cards, Compliance Posture and Extension Attributes, as Trends already did, and `jamf-reports check` hides more of the logins, Mac names and schedule labels it prints, while a workspace's own name and the product names stay readable.
- A server that cannot be reached is no longer reported as a rejected sign-in by the health audit, group analysis, the patch title and release date walks, a device scan whose second sign-in check gets no answer, or a backup, which now says so in its row too.
- When jamf-cli reports both a refused sign-in and a network failure, the app now names the refused sign-in, so a rotated or expired secret is not passed off as a network problem.
- A workspace with only a Jamf Protect login no longer reports old Jamf Pro files that were left in its data folder. Its HTML report and PDF hold the Protect sections only, the AI summary is not built from them, its daily summary is written only by the Protect collect, the inventory CSV is refused and no longer offered, the workbook Cover names no Jamf Pro tenant, the Custom report list offers only the Cover and the Protect sheets, and the Period report says it needs Jamf Pro figures. The site-limited login sentence and the unmanaged-device row and notes are left out of its workbook and run cards, and a multi-workspace workbook shows a dash for its Macs instead of 0 and takes no figure from its old Jamf Pro days. Its HTML report and PDF say when a Protect file is missing or could not be read, or an agent check could not run, instead of that nothing needs attention, count open Protect alerts, Macs disconnected at an unknown time and Macs a check could not judge there, date the files they read, leave out the Jamf Pro metric definitions, and show the Protect sections whatever template was chosen. A run that could not read one of those files ends partial.
- In a workspace with only Jamf Protect, a sheet unticked in the Generate sheet's Custom list is now left out of the workbook. Before, every Protect tab was written whatever was ticked, and sheets picked in another workspace could enable Generate with nothing ticked here. When none of the ticked tabs has anything to list, no file is written and the app says so.
- The Period report's two messages for having nothing to report, and the Generate sheet's spoken "Selected" and "Not selected", now follow the app's language. In a workspace with only Jamf Protect the XLSX choice reads "Cover and Protect sheets", and onboarding names Report History where it named a Reports tab.
- A cut-off `ea-results` snapshot is no longer shown as the whole fleet. The rows before the cut are still used, but the HTML report, the Custom EA, EA Coverage and mSCP Compliance tabs and the Charts tab now say how many rows were read, the Compliance Trend tab says when a day counts only part of a file, a later cut-off file no longer replaces the figure from a whole file of the same day, the daily summary records no compliance, agent or EDR figure from it, and a Needs attention item names it.
- The "Not read", "Too large to read" and "Read only in part" Needs attention items now go away only as report runs read the data they name and find it readable, or find no file of it (a report then treats it as data never collected): Excel, HTML, PDF and Jamf School runs all follow this rule. Data that only one kind of report reads is cleared by that kind of report. An item that names several kinds of data keeps every name, including one past the end of its shortened message. A run used to clear them for a file that is valid JSON but not a list, or for one it never looked at. Files that only the HTML report reads, such as its failure scans, now raise the item too when they cannot be used, as do mobile, Protect agent and enrollment files.
- Devices and Stale Devices now say the computers snapshot could not be read when it holds an error object or a list with no records, instead of showing no inventory yet. The Jamf School overview, Mobile Devices findings, Patch Compliance and OS Updates also say so when a saved folder or its newest file cannot be used, or the data folder is refused, instead of showing nothing collected, or an older file or its date. Patch Compliance and OS Updates now read the failure scan under either of its folder names, as the workbook does.
- A report made with the app's buttons (HTML, PDF or Jamf School) now raises its Needs attention items, as the included CLI and schedules already did.
- A Mac whose last check-in is known only as a count of days from `device-compliance` is no longer left out of "Jamf binary silent" when that report is older than the run. The count was true on the day the report was collected, so it is now counted back from that day, not from today, on the Check-in Health tab, the HTML report's Needs attention list, the Devices attention list and the Health Audit's contact gap finding. A report whose date cannot be read leaves the Mac listed, since a count with no day to count back from rules nothing out.
- A Security Score factor that names a compliance baseline now finds it when the baseline's name in `config.yaml` has a space before or after it. The factor was counted as having no data.
- A period report now shows an extension attribute's values for its start and end day. It read only a collect stamped exactly at that day's midnight, so those cells were nearly always empty.
- Source timing no longer shows "calls retried: 0" beside a retry it saw: when jamf-cli says it sent a read again and the app cannot tell which call, the count shows a dash.
- Source timing's "slowest response at least" line names the request, as its other slowest response line does.
- With more than 200 workspaces, the notes that say why text is hidden, or why some names may show, give that as the reason, not a list that could not be read.
- A Platform audit snapshot that holds `null` or is cut off no longer lets the Audit Summary tab pass quietly: the tab still carries the main findings and says the Platform checks were not read, and the run now ends partial (exit 7) instead of clean. A Platform audit that was never collected still only says so on the tab.
- With the Jamf fleet dashboard in the HTML report, the list of left-out sections no longer says "Audit findings — shown in the Jamf fleet dashboard above" when the newest audit could not be read; it says the audit snapshot was not read, as the section does without the dashboard, and names the Platform API checks when they were not read either.
- Jamf School: the workbook now writes its Device Health tab when a per-device scan is all it has to show, instead of reporting nothing cached.
- Jamf School: with a per-device scan collected and the device list unread, the Device health card and workbook now say it is the device list that could not be read.
- Jamf School: the Overview keeps the Automated Device Enrollment card when its list could not be read, and says so.
- A Mac whose last check-in Jamf Pro lists only as a count of days (the Last Check-in date is missing, and `device-compliance` carries the count) is no longer listed as "Jamf binary silent" on the Check-in Health tab, the HTML report's Needs attention list, the Devices attention list and the Health Audit's contact gap finding. The count now dates the check-in against the Mac's Last Contact, as a date would; a Mac with neither a date nor a count is still listed.
- Config Doctor's note for a `stale_device_days` outside the allowed range now names both limits, so a value below -3650 no longer reads as one that is fine.
- The HTML report no longer says the audit was not read when the newest audit file is a clean list and only an older one, saved under the other audit file name, is damaged.
- A Jamf School device scan, a Security Cloud collect and the token check that could not reach the server were read as a rejected sign-in when jamf-cli reported the network failure only on its error output, so the next run did not try them again until Collect now. They are now an outage and are retried, and a dead run is called a sign-in rejection only when every call ended that way with no more specific cause.
- Run History shows the log of a workspace whose folder is a link, instead of an empty one.
- Show in Finder and Open Folder work for the run logs of a workspace whose folder is a link, instead of refusing them as outside the app's folders.
- `jamf-reports check` and `check --json` now hide the same names the diagnostic bundle hides: the other jamf-cli logins a workspace names and the prefix its report files start with. A `profiles.jamf_pro` that is not the workspace's own name is hidden there, in the bundle and in run records too.
- A login that config.yaml names but the workspace does not run as is now hidden like the others in run records: another `profiles.jamf_pro` or `profiles.jamf_school` in the line that refuses the run, and an old `jamf_cli.profile` that a backup says it ignores. The diagnostic bundle hides that last one too.
- When `config.yaml` is there but does not load, logs and diagnostic bundles now also hide the login under `profiles.jamf_pro` or `profiles.jamf_school`, and the one an older file names in `jamf_cli.profile` or `school_cli.profile`. A pinned Jamf Protect-only workspace keeps hiding the login it no longer runs.
- A short login name that starts a line, as `ops:` or `ops=`, is now hidden.
- Copy, Export and the diagnostic bundle now say when a workspaces folder cannot be read, since names from a linked or other workspace may then be left in them.
- `check`, `check --json`, `school-check` and `treat-as-shared` now say when a workspaces folder cannot be read, since names from a linked or other workspace may then be left in what they print; `check --json` also says so in its document, under `notes`.
- A OneDrive folder name with a bracket followed straight by letters, as `Acme)Finance`, is hidden whole.
- The messages shown when a file or folder cannot be shown or opened are now translated.
- A failure card leaves the error text out when a workspaces folder cannot be read, since names in it could then not be hidden.
- A refused Open or Show in Finder now names your workspaces folder, not `~/Jamf-Reports`, when you have moved it.
- When workspace folders are linked, Source timing results hide the other workspace's environment IDs too, and a linked workspace left under the default workspaces folder is found after the folder has moved.
- `jamf-reports treat-as-shared` shows the webhook and time-stamp authority hosts and the logins it asks you to review as config.yaml has them, not as placeholders. Your Mac user name and the other workspaces' names stay hidden.
- The `jamf-reports check --profile` command that `treat-as-shared` suggests quotes a profile name that needs it, as the app's screens do.
- The `jamf-reports check` command that a refused run points to quotes a profile name that needs it (a space, a quote, a `$` or a leading dash), so pasting the line runs the profile it names. `device` now ends its config.yaml refusal with the same pointer.
- `check`, `check --json`, `school-check` and `treat-as-shared` hide a Mac user name or a host in a profile name they refuse.
- A finding's `id` in `check --json` keeps a name with a control character apart from one that contains the text of its escape (`\u001b`): a backslash in an id is now written twice.
- The `profile` field of `jamf-reports check --json` is hidden like the text lines are, and a finding's `id` keeps its fixed words (`shared_config.drift`) when a login or file prefix in config.yaml spells one of them.
- `jamf-reports check` and `school-check` say the workspaces folder is not available, and Config Doctor says the same, when a custom workspaces folder is on a volume that is not mounted; they told you to check the spelling of `--profile`.
- Compliance Posture no longer tells you to configure a Compliance extension attribute beside the note that its mSCP baselines could not be read.
- Extension Attributes shows attribute names without control characters and cut to length, as the other screens do.
- The note under a score that counts only a few Macs reads "is of the 1 that was counted" or "judged" for one Mac, not "the 1 that were".
- The shared-folder sentences in the consent dialog and Config Doctor name the kind of folder in your language.
- The Spanish and Italian messages that say a folder is not used, and the other second-person texts beside them, use the formal register of the rest of the app.
- A finding's `id` in `check --json` keeps its fixed words (`shared_config.drift`) whichever other workspace on this Mac is named like one. Only the name a finding is about, an extension attribute, security agent or baseline, is hidden in its `id`.
- Two agents or baselines whose long names start the same no longer read the same once cut to length: the later one gets ` (2)`, in the Trends metric pickers and legend, the Overview cards, Present, the AI summary and the Config score pickers.
- The German, Italian and Brazilian Portuguese texts about a workspace merge say "Arbeitsbereich", "spazio di lavoro" and "espaço de trabalho" like the rest of the app, and a few more Italian and Spanish lines that spoke to you informally use the formal register.
- The Backups screen and Config Doctor name where a shared backup folder is ("in a shared workspace", "in a folder a sync tool manages", or a cloud service) in your language, as the other shared-folder sentences do.
- A finding's `id` in `check --json` hides a name that starts with a combining mark, a zero-width joiner or a variation selector, and a name that matches another workspace only once those are removed, as the finding's title already did.
- `jamf-reports check` hides the Mac name Dropbox puts in the name of a sync-conflict copy.
- The Config score's agent picker numbers two look-alike agents ` (2)` in the same order as the Trends and Overview labels, so one agent never has two labels.
- In `check --json`, the placeholder that hides a name in a finding's `id` is new on every run, so two outputs shared apart cannot be matched to one name; the wiki's Command Line page says so.
- A few more Italian hints and one Spanish notice that spoke to you informally ("Scrivilo", "Impostalo", "lo confirmes") now use the impersonal Italian and formal Spanish of the rest of the app.
- Shared logs hide the whole profile name on a plan line, even one that contains the line's own words.
- Adding a workspace under a linked workspaces folder now says why it cannot and where to choose another folder.
- A report saved under another of its names (`computers-list`, `device_compliance`, `inventory_summary`, the patch and update failure scans) is now read from the same file by the daily summary, the workbook, the HTML report and the stale-recount, the newest across the names. Before, the HTML report could show an older failure list as current after a clean scan, and the summary could take a figure from an earlier day; a newest file that cannot be read is now said, not skipped for an older one.
- A scheduled or CLI run's log now says when it did not check your alert rules, because it did not write the day's summary or the newest summary is not today's. A scheduled run that wrote its summary and then failed a later write still checks them.
- A scheduled run that collects and generates no longer checks metric alert rules after its daily summary failed to write: the file left from an earlier run that day is not this run's measure.
- The enrollment safety net and the FileVault hardware rule read the same newest Mac inventory file as the rest of the report, whichever of its names it was saved under. Before, a newer file saved as `computers-list` made the safety net reject the inventory for being from another day.
- A report saved under another of its names (`computers-list`, `device_compliance`, `inventory_summary`, the patch and update failure scans) is now read from the same file by the daily summary, the workbook, the HTML report and the stale-recount, the newest across the names. Before, the HTML report could show an older failure list as current after a clean scan, and the summary could take a figure from an earlier day; a newest file that cannot be read is now said, not skipped for an older one, and the "Data as of" date on the failure sheets is the date of the file whose rows the sheet shows. The summary, Overview and score reads now record a newest file they refuse, where they left it out without a word.
- The Check-in Health list keeps, for a Mac on two rows, the row that checked in last, as the HTML report's list does; it kept the first.
- A collect that finished part of its work (exit 7) is now named as exit 7: the Overview and Archive failure messages say the collect failed and why, as the Generate sheet does, and the first-report note names 7, not 1.
- A scheduled run's log now names a metric alert rule that is waiting because its Protect or Security Cloud share was kept from an earlier run.
- A workspace named like a run marker (partial, warn, error) no longer removes that marker from shared logs.
- Shared logs, diagnostic bundles and check output hide the organisation in a cloud folder's name and a home folder outside /Users.
- The jamf-cli dashboard, compliance benchmark, patch title, patch release date, management settings history and device scan collects, and the second sign-in check a collect makes after a 401, no longer read a network failure that jamf-cli reported only on its error output as a rejected sign-in. It is an outage, so the next run tries again.
- A Jamf Pro or Jamf Protect backup that could not open the login keychain now says so on the Backups screen and in the run log, and a run it failed records it for Run History, the failure card and `jamf-reports backup`, instead of reading as a network error or a bare exit code.
- When a workspace's folder is a link to another workspace's, Copy, Export and the diagnostic bundle now hide the IDs, names and logins of both.
- A OneDrive folder name is hidden whole when it holds an apostrophe or is written percent-encoded or in quotes, and the closing bracket of the sentence around it stays.
- A short login name is also hidden where a line writes it as `profile=ops` or `-p=ops`, in curly quotes or in braces.
- The diagnostic bundle keeps both of two files whose names are redacted to the same words.
- Run records and attention messages now hide the login names of a workspace's other products (Protect, Platform, Security Cloud, School), whatever their length.
- Shared logs and diagnostic bundles hide the login names of a workspace's other products too, and each placeholder names the product, such as `REDACTED_PROTECT_LOGIN`. A name of two or three characters, or one that is also a product or common log word, is hidden only where a line names it as a login.
- Shared logs and diagnostic bundles also hide a login this Mac pinned that config.yaml no longer names.
- A config.yaml that does not load is told by its reason, not its path, in run records and failure cards.
- The diagnostic bundle redacts the names of log and summary files in its file list.
- Logs larger than 5 MB are shown and bundled from their first whole line, so redaction sees complete lines.
- The diagnostic bundle's workspace tree shows a file or folder name that holds a line break or another hidden character as one placeholder, so redaction cannot miss part of it.
- An Apple TV or Vision Pro whose inventory row leaves its model empty is placed by the device list's own entry on the Devices list and in the workbook's OS Currency counts, as the Audit card already did, so a device is no longer iOS in one place and tvOS in another.
- The run log now names a stored summary dated more than a day ahead (a clock far off on another Mac, or a stray file) and says the alerts and the success digest leave it out, as it already did for a day dated just ahead of today; before, the day was dropped without a line, and a folder holding only that day looked like silence.
- A workspaces folder that is a link to another folder is listed like the folder behind it. Before, the permission sweep after an update could not list it, so it never counted as done and ran again on every launch; workspaces without a jamf-cli profile did not appear; Config Doctor did not look at the other workspaces' logins; and other workspaces' names stayed readable in shared logs and diagnostic bundles.
- A workspaces folder that is a link to another folder is listed like the folder behind it. Before, the permission sweep after an update could not list it, so it never counted as done and ran again on every launch; workspaces without a jamf-cli profile did not appear; Config Doctor did not look at the other workspaces' logins; and other workspaces' names stayed readable in shared logs and diagnostic bundles. A scheduled run for a workspace whose jamf-cli login is gone is now skipped there, as it is for a folder that is not a link. The permission sweep does not run through a link into shared or synced storage, which another Mac could repoint; it logs that and tries again the next day.
- On a workspace shared with other Macs, a run uses the logo, the HTML history file and the snapshot retention settings (on or off, mode and archive folder) it loaded only when they are the confirmed ones, not only when config.yaml matches the confirmed values at the moment of use.
- On a workspace shared with other Macs, a run sends its failure card, overdue digest and alert only to the webhook it loaded if that is the confirmed one, and keeps the confirmed detail level and heartbeat setting. Before, it checked only that config.yaml matched the confirmed values at the moment of sending.
- The Notifications card, Customize and the AI panel no longer overwrite a change another Mac made to the same settings after the screen opened. The save stops with "config.yaml changed on disk since this screen loaded it", nothing is written, and the screen shows what the file holds now. A change to a different block of config.yaml does not stop a save and is kept.
- The Notifications card, Customize, the AI panel and the Scoring factor list no longer overwrite a change another Mac made to the same settings after the screen opened. The save stops with "config.yaml changed on disk since this screen loaded it", nothing is written, and the screen shows what the file holds now. A change to a different block of config.yaml does not stop a save and is kept. A screen opened while config.yaml did not load refuses its first save in the same way, so default values never replace the settings in a file a peer has since fixed.
- A Jamf Protect-only workspace no longer disappears from the profile list when a teammate adds a Jamf Pro login to its shared `config.yaml`. The list keeps a workspace this Mac pinned as Protect-only, as runs on this Mac already did.
- `jamf-reports treat-as-shared` no longer says this Mac's pin cannot be read when the pin is fine and `config.yaml` is the file that cannot be read; it says the workspace is already pinned, and `jamf-reports check` names the unreadable file.
- On a shared workspace, a report folder, archive folder, logo path or file prefix saved in Config is now confirmed as the file holds it, not as typed. Typing the default prefix after a teammate removed the setting used to save nothing and leave the change waiting in Config Doctor with nothing to match.
- A shared workspace whose `config.yaml` has a `profiles` entry that is not a block of names (a word, a list, a number) no longer has Jamf Pro recorded as its product: the file names no product, so this Mac keeps the one it had, as for any file that names none.
- The data folder's path in a `check` line, and the description of an error that names a file there, no longer carry a line break or a control character to the terminal, and are no longer cut short.
- The messages in the Needs attention banner that name nothing in particular (the run log could not be written, a Protect backup skipped because `config.yaml` does not decode, a Jamf School tenant that returned no devices, a mobile list whose lost-mode text could not be removed, a workspace with no jamf-cli profile) now show in the app's language. A message that names a product, a count or a file stays in English.
- The Config Doctor row for first-sight values now says that Confirm keeps in use only the values shown whole, and that a value with a note under it stays until it is retyped in the app.
- A failure scan that cannot be read is no longer shown as a scan that was never run or as no failures. A scan folder that is a link, or whose newest file is a link, reads as unreadable on Patch Compliance and OS Updates instead of "Failure scan not run" or an older scan standing in; a scan file whose failure list is malformed says so; OS Updates shows "Failure scan could not be read" when no summary file sits beside the scan; and the Patch Failures and Update Failures tabs say the scan could not be read for a file that is not JSON, an update file the OS Updates screen cannot decode (no failure lists, no total, a row missing a field or a list of the wrong type), and a link or file where the scan folder should be, instead of leaving it out or reading "No update failures found." The tab is kept, and the run is reported partial (see Changed).
- The app's daily catch-up no longer collects a shared workspace when this Mac could not save its first look at it (its support folder is read-only or full, or config.yaml could not be read yet). Before, that collect took in the webhook and Protect login a teammate had set, as if you had opened the workspace; now they keep waiting for a Confirm. Run History shows one failed Background refresh record a day saying why, and the catch-up tries again the next day.
- DDM Blueprints says "Couldn't read DDM data" when the data folder is not used or a snapshot file is damaged, instead of "No DDM snapshots yet" or "Platform API profile required". Data that was read still shows, and a readable folder with nothing in it keeps both of those screens.
- Compliance Benchmarks says "Couldn't read compliance benchmarks" when the data folder is not used, a benchmark folder is a link or a snapshot file is damaged, instead of "No compliance snapshots yet". A damaged file or a linked folder keeps what the other one read, with a note above it that says so and offers Retry; the card for the half that could not be read is left out instead of showing zeros. The Overview's top failing rules card says the read failed instead of asking you to collect Compliance Benchmarks, and says the data folder is not used (or config.yaml could not be read) instead of that the workspace is not set up.
- DDM Blueprints on a Platform API profile says "Couldn't read DDM data", and names the blueprint snapshot, when the data folder is not used, the blueprint or DDM status folder is a link or a snapshot file is damaged, instead of "No DDM snapshots yet". When the per-device scan or the other file did read, the screen keeps it, with a note above that says what could not be read and offers Retry; the Blueprints and Declarations cards for the half that could not be read are left out instead of showing zero.
- DDM Blueprints says the per-device DDM scan could not be read, and shows a dash for Reported and Declaration failures, when that scan's file is damaged or its folder is a link or cannot be listed, instead of 0 Macs reported with no failures in the success colour. A computers folder that cannot be listed no longer reads as 0 DDM-enabled Macs.
- Policy & Profile Health says "Couldn't read policy and profile data", and names the file, when the data folder is not used, the policy or profile status folder is a link or a snapshot file is damaged, instead of "No policy data yet" or an empty profile list. When the other file did read, the screen keeps it, with a note above that says what could not be read and offers Retry, and the tab for the half that could not be read no longer claims nothing was collected.
- Groups & Searches says "Couldn't read group data", and names the file, when the data folder is not used, a computer group, mobile group or search folder is a link or a snapshot file is damaged, instead of "No group data detected". When the other files did read, the screen keeps them, with a note above that says what could not be read and offers Retry; the tile and table for the group list that could not be read show a dash and are left out instead of showing zero.
- Jamf Protect says "Couldn't read Jamf Protect data" when the data folder is not used, instead of "Jamf Protect is not connected" or "No Jamf Protect data yet".
- Extension Attributes says "Couldn't read extension attribute data", and names the file, when the data folder is not used, the results or definitions folder is a link or a snapshot file is damaged, instead of "No Extension Attribute data yet". When the other file did read, the screen keeps it, with a note above that says what could not be read and offers Retry; a count of zero beside a failure shows a dash, and the table for the file that could not be read is left out instead of saying it is empty.
- Policy & Profile Health, Groups & Searches and Extension Attributes now tell a half that could not be read from one that is empty: only the half whose file failed shows "Could not be read" (a damaged policy file says so on the Policies tab, not "no policy data yet"), the Empty and Unused Groups counts and the header's totals are left out when they would miss a group list that did not read, and a damaged group-membership or policy-status file is named instead of reading as "not collected yet".
- Customize says which settings an Apply saved when it fails part-way. A refused HTML report or display setting no longer reports "Save failed" as if nothing was written after the chart options had been saved, and the screens now use the chart options that were saved.
- Config > Scoring keeps the shares it could count when the security snapshot cannot be read. FileVault, SIP, Firewall, Gatekeeper and each security agent say "Could not be read" (an agent's share divides by the security snapshot's Mac count); Secure Boot and the other factors read from other snapshots show their shares, or "No data yet" when that snapshot was never collected, where every row read "Could not be read" and the card said no shares were shown. When **Leave unmanaged devices out** is on, the card says the other shares then count every Mac.
- Compliance Posture keeps the mSCP baseline cards when the security snapshot cannot be read. A warning with Retry sits above them and the cards built on the security snapshot (the AI insight, control coverage and the per-OS breakdown) are left out, where the error card alone hid baseline results that were fine. With no baseline evaluated it shows the error card as before.
- The error card for an unreadable Security, Compliance, Compliance Benchmarks or DDM snapshot offers an Open Data Sources button beside Retry when collecting again would fix it, instead of a line of instruction in the box meant for commands, which told you to press Refresh while the button reads Retry. A data folder the app does not use or a config.yaml it cannot read gets no button, since collecting does not fix either.
- The note under a score row on Security Posture, and the status on the Scoring card, says "could not be judged" instead of "did not report" for Secure Boot, Bootstrap Token, macOS current, XProtect current and Checked in. A Mac left out of those may have reported fine: the macOS feed may not list its version, or it has no usable check-in date.
- The score breakdown on Security Posture says, under the row, how many Macs did not report a control and how many the share is of when most of them did not ("100 of 101 Macs did not report SIP, so 100.0% is of the 1 that did"), so a 100% over one reporting Mac no longer reads as a pass.
- Spanish and French: the Compliance Benchmarks screen and the lines that mention it say "referencia de control" and "référentiel de contrôle" throughout, where some still used the English word "benchmark" beside it.
- Spanish: the add and remove buttons for a compliance benchmark use the full term "referencia de control", as the rest of the screen does.
- An agent's coverage on the Overview no longer rounds onto the 80% line it is judged against: 79.6% at whole-number precision now shows one decimal, in the card, the detail tile and the spoken label, instead of "80%" in a warn colour under "Coverage below 80%".
- Audit no longer says a duplicate-serials or MDM command health snapshot "exists but couldn't be read" when the data folder was refused before any file was looked for. The line now says the data couldn't be read and why it may be.
- Config > Scoring no longer reads "100.0% of Macs pass" for a factor that most Macs did not report. When more than half the Macs are left out, the row says the share is of the Macs that reported and how many did not, as the Compliance and Security Posture screens do.
- `jamf-reports check` and `school-check` now hide your Mac user name in paths, and a host in a URL, a Jamf Cloud name, an IP address or an email in a line, the way a shared log does, so the output can be pasted into an issue. The other Macs' names that a shared workspace's rows print are hidden too, and one name reads as the same placeholder on every line. The Jamf server's host the app knows for the profile is hidden too, with or without a scheme or port, and so are the webhook and timestamp-authority hosts in `config.yaml` and the pin, the hosts a Platform check reports, and the names of the other workspaces on this Mac. The profile's own name and workspace name stay.
- `jamf-reports check --json` now hides your Mac user name, a host, an address and the other Macs' names in a finding's title, detail and fix, the way the text output does, so the document can be kept in a CI log or pasted into an issue, and writes a control or right-to-left character in a name, in a finding id as well, out as text, to a pipe or file and not only a terminal. The keys are unchanged, and so is each finding id unless it holds such a character or a name or host that is hidden.
- `jamf-reports check` and `school-check` now say "No workspace for profile" and to check the spelling of `--profile` when the profile has no folder, instead of telling a mistyped profile to restore a `config.yaml` that never existed.
- Config Doctor, the Overview and Trends show the names of extension attributes, security agents, baselines and alert metrics from `config.yaml` shortened to 60 characters and without hidden or direction-changing characters, as other screens already did.
- The Overview's data-age line and the Trends stale banner no longer read a workspace as fresh because a sync or backfill rewrote an old daily summary: the age counts from the day in the summary's name when its file time is later.
- The "Shared config values to review" banner entry now ranks last: "Automation is off", an overdue or failing schedule and a source not collected yet show first, each with its own button.
- Compliance Posture no longer tells you the control-gap proxy stands in for unreadable mSCP baselines when the screen shows the empty state with no proxy to stand in.
- Audit and the Overview no longer show an older read that finishes after a newer one, so a refresh while a load is still running cannot put older data back on screen.
- Offline Outreach's Days Since hover now says which snapshot day it counts from when the snapshot is older than today, so a Mac that checked in the day before a month-old snapshot no longer reads as "yesterday" with no explanation.
- A config.yaml that does not load now names the key that failed with hidden and control characters removed and long keys cut short, on the Config screen, in Config Doctor, in a refused save and in run records.
- Security Posture, Compliance Posture and the data folder line in Data Sources now name `config.yaml`, not `jamf_cli.data_dir`, when `config.yaml` cannot be read as the screen loads it. A `config.yaml` that cannot be read at all is held at its safe values first, so those screens read the default data folder. "Re-run collection" is offered only when the snapshot file itself is the problem.
- Shared logs and diagnostic bundles no longer hide a word because your report file prefix spells it: `JAMF` for "Jamf Pro", a year or a date, or a word such as `report` or `failed` that run logs are made of. A prefix such as `acmecorp` is still hidden.
- Shared logs and diagnostic bundles now also hide the login names a workspace's `config.yaml` lists under `profiles:` when the file has a setting the app cannot read.
- A long note under a chart image now wraps onto up to three rows instead of being cut off at the end of one line. In the workbook's Fleet Trend, where a Patch % break and a Security Score break fall together, the reason for each and the note on the days a figure is not drawn all show; before, the first reason filled the line and the rest was cut. A note that fits one row is drawn as before, so the plot is shorter only on a chart whose note was cut. A note longer than three rows is still cut at the end of the third, and the whole sentence stays in the note under the table and in the chart's description.
- A Jamf School list saved with its rows inside an object other than `results` (`items`, `nodes` or `data`) now reads as unreadable in the workbook too, as it already did on the Devices list and the Overview; before, the workbook read the rows and the other screens did not. The change log's School day and its location and ADE lookups, and the blueprint count on the Platform check, read a School file the same way: a list, `null` as no rows, or `results` around a list, and nothing else. jamf-cli prints a bare list, so a normal tenant is unaffected.
- A config.yaml that is a link to a file that is gone now counts as there, not as missing: the Config tab can reveal it, View YAML says it is a link that leads nowhere instead of telling you to save first, and the Overview no longer offers to initialize a workspace over it.
- Audit's mobile findings and their scope note now follow a saved-scope change made while the screen was still loading. The change was dropped before, so they could show the old scope until the next reload.
- The scope note's open eye is no longer drawn over a day whose mobile count could not be read; it stays crossed out, as for a mobile count that was never recorded.
- Shared logs and diagnostic bundles now hide the login a collect names in its plan (`profile … — collecting` and `Platform API kinds run as …`), whatever its length, and the logins a Source timing run used.
- The reduced `config.yaml` in a diagnostic bundle hides the ID, description, signer and linked finding of an exception in more cases.
- The HTML report's audit appendix names the stale rule and the security score's check-in factor as the daily summary counted them. After the stale basis changed, the appendix had named dates the summary's figures had not read; where the summary and today's setting differ, the appendix now says how each is counted.
- Two "drops more than" alert rules with the same lookback days no longer lose an alert when the newest earlier day carries only one of their figures. Each rule is measured against the newest earlier day that has its own figure, so a Trends gap in one figure cannot silence the other rule.
- Two "drops more than" rules on one figure and one threshold with different lookback days are now two alerts a day. Before, whichever tripped first used up the day's alert for both, so the other stayed silent. A drop alert already sent on the day of the update, or on the day you go back to an earlier release, can be sent once more.
- The Management Health tab, the HTML report's management lines and the daily summary's management shares now read the device-compliance report beside the computer list, as the Devices screen does. A Mac whose computer row has no check-in but whose compliance row has one now counts as having the Jamf binary, and a Mac the compliance report calls unmanaged where the computer row says nothing now leaves the counts; the figures move only for such Macs. A compliance report that cannot be read is said in the run's log and the counts come from the computer list alone. The three read the same compliance report, the newest one saved under either name, even when it is empty. The HTML report's "Macs to follow up" list and its stale, contact-gap and Jamf-binary lines, and the Check-in Health tab's list of Macs to follow up, read it too: a Mac whose only check-in is in the compliance report is no longer listed as missing the Jamf binary, and the HTML report shows its management findings instead.
- The HTML report's Needs attention lines for stale Macs, contact gaps and Macs without the Jamf binary count a Mac listed on two rows of the computer list once, as the follow-up list shows it.
- Compliance Posture says the mSCP results could not be read when their folder is a link or a plain file, cannot be listed, or sits in a data folder the app does not use, instead of showing the control-gap view with no note.
- The text shown for a config.yaml that cannot be read no longer includes the file's folder path when the file is missing, too large, not UTF-8 text or not a regular file.
- Saving Notifications, Customize or AI settings over a config.yaml the app cannot read is refused with a message, instead of replacing the settings in that file with defaults.
- With config.yaml unreadable, Audit no longer reports earlier Platform API findings as resolved: they are unknown until the file reads again, and the existing note says the Platform checks are not in the findings.
- With config.yaml unreadable, or naming a Platform API profile this Mac cannot use, Audit no longer reports earlier Platform API findings as resolved: they are unknown until the file reads again or the profile is usable, and the existing note says the Platform checks are not in the findings.
- With config.yaml unreadable, the Scoring card no longer says no security agent or mSCP baseline is set up beside its own line that the file could not be read: those rows read Could not be read.
- Compliance Posture says so when config.yaml is there and cannot be read, instead of showing the control-gap view as if no mSCP baselines were set up.
- When Security Posture or Compliance Posture cannot read its folder, the screen shows the error alone: no banner saying the data was never collected, and no banding note above it on Compliance Posture. The re-run hint is offered for a corrupt file, not for a folder the app refuses to use. With config.yaml unread, the Scoring card no longer says its list is the defaults.
- The extension attribute walkthrough offers the CSV import once its collected data has loaded, so a file picked first is no longer replaced when the data arrives. The merge notice no longer comes back after a merge finishes when an earlier read lands late.
- A file or folder name read from another Mac's data folder now shows on one line in the inventory import error, the HTML report's dashboard note and the diagnostic bundle's folder listing, and a value's shape in the extension attribute checks no longer carries a line break.
- `jamf-reports check` no longer sends control characters from a name or a folder path to the terminal as they are written, on a pipe or a file as well; they show as text, as in the other commands, a line break inside a name does not start a line of its own, and its lines come out in order when the output is piped.
- Names and values read from another Mac's files now show on one line in the Devices warnings, the Security Posture and Compliance Posture errors and the Extension Attribute walkthrough.
- Overview no longer shows the previous workspace's "switched since the run" note after you change workspace or turn demo mode on or off.
- The collected-data walkthrough for extension attributes reads config.yaml and the data folder in the background, so it opens without waiting on a slow share.
- Audit, Run history, the sidebar badges and the workspace merge notice show the newest read when two reloads overlap, not whichever finished last.
- Config > Scoring no longer saves the factor list or the EDR agent over a config.yaml that stopped loading after the screen read it. It says the file does not load and leaves it as it was.
- A daily summary whose scope marker holds text the app never writes no longer counts as one that left unmanaged devices out in the Overview's whole-fleet Mac count, the "measured empty" days, the chart caption for a change of scope, or the left-out counts in a scope note.
- Security Posture, Compliance Posture and the Scoring card now say a security folder could not be read when its data folder is not used, the folder is a link or a plain file, the data folder is a plain file, the folder cannot be listed, or its newest file is a link out of it. They used to say no security snapshot had been collected yet.
- A control on the Compliance Posture screen that most Macs did not report no longer shows a green bar or a check when under 1% of the Macs that reported it fail. It shows a grey mark instead, and its row says how many of the Macs did not report it.
- The HTML report no longer scrolls sideways on a narrow screen when the organization name or a profile name is one long word: the title, the header facts and the section titles now break inside the word, as the page already did for the footer hash.
- A daily summary whose scope marker holds text the app never writes is now read as a day that counted the whole fleet, not as one that left unmanaged Macs out. This covers the HTML report's stale note, the Protect and Security Cloud match, the change counts and the choice whether a later run replaces the day.
- A day's scope note reads a marker whose Mac or mobile key holds text the app never writes as a population that was not counted, as the other readers of the marker do.
- The Overview's Active card and its detail line, the Stale card's title, the Present cards, and the HTML report's stale sentence and At a glance tile now name the dates and days the day's count was measured under. When the configured basis reads inventory or contact dates and the run had no computer list, the count uses the check-in alone, and the wording used to name the dates it did not read.
- A daily summary whose management figure cannot be true (more met than judged, a negative count or one that is far too large) now loses only that Trends line for the day. It used to be refused whole, which dropped the day from every Trends line.
- Demo mode's Overview drill-down footnote no longer describes the real workspace's compliance basis or stale measurement after a switch from a live workspace to demo.
- A Jamf Protect match share is no longer blanked when the Mac inventory file cannot be read on the run that built the day's summary, or when the Jamf School device list cannot be read. The day keeps the share it had, and the run log says which file could not be read. This holds when the day is rebuilt later with the switch Leave unmanaged devices out on and the Mac file cannot be read then: the Jamf Protect and Security Cloud shares the day already had are kept, not dropped for the rebuild's changed marker. A rebuild that could read the file and left out other Macs still drops them, and a rebuild where neither the Mac file nor the compliance rows can be read does not replace the day at all, so it keeps its shares as they were. The Security Cloud match is left out the same way, and the Devices list still builds the Jamf Protect match over the compliance rows alone when the Mac file cannot be read.
- A mobile device list that is there but cannot be read no longer lowers the Jamf Security Cloud match. The match is left out instead: the day keeps the share it had, the run log says why, the Security Cloud screen says there is no match figure, and the Devices list shows the same "could not be read" line for the older mobile inventory file that it already showed for the mobile list.
- The Security coverage row says why two layers are not combined when a list was collected but could not be read or matched: "the mobile device snapshot could not be read", "Jamf Protect could not be read", "Security Cloud could not be read" or "the mobile device list carries no UDID", instead of "is not collected". Each layer's own line says the same.
- Offline Outreach colours the Days Since column by the same age band as its tiers, so it follows the stale days setting: at 14 days a Mac 20 days out is no longer shown in the recent green. A Mac with no usable date is no longer coloured as the oldest age.
- A data folder setting the app refuses now reads as "could not be read" in the Health Audit's duplicate serials and MDM command health checks and on the device page's DDM and MDM lines, and the DDM fleet count shows as unknown instead of 0. Before, they said nothing was detected. The other readers of that folder now log why they read nothing.
- A folder in the data folder that is a plain file, or one the app cannot list, where a duplicate-serials, MDM command health, Jamf Protect, Jamf Security Cloud, enrollment or Deployment Health snapshot folder should be now reads as "could not be read", as a link already did. Before, those screens said nothing was collected.
- `jamf-reports treat-as-shared` now hides the server hosts and other workspaces' names in what it prints, as `check` does.
- Compliance Posture says when `config.yaml` or the newest EA results file could not be read, also on a fleet nothing has been collected for yet, instead of only "No compliance snapshot yet". The two notes no longer mention the control-gap proxy, which the page explains where it draws it.
- The DDM screen says when the Mac inventory could not be read, beside the dashes for DDM enabled and Macs in inventory, and its "Couldn't read DDM data" card shows the collect command that replaces a damaged per-device scan.
- `jamf-reports check --json` and Config Doctor say there is no workspace for a profile name that has none (a misspelled `--profile`), as the text output does, instead of asking for a copy of `config.yaml`.
- Sentences that send you to a Settings section now name it as the section's header reads in that language: Spanish, Italian and Brazilian Portuguese for Logging, and Spanish for Add connection and Workspace, which were left in English.
- Config Doctor's shared-workspace rows, Settings' workspace location note and the period report's note now describe where a shared folder is ("a network volume", "a folder a sync tool manages") in your language, not in English inside a translated sentence. Dropbox, OneDrive and the other service names stay as they are. Spanish, French and German "Workspace is on …" read correctly, and the Japanese confirm note says "no logo" where it had read "logo, and so on".
- The DDM screen's Reported and Declaration failures show a dash, with a line that says why, when no per-device DDM scan has been collected. Before, they showed 0 in the success colour, as for a scan that ran and found nothing. The card for a per-device scan that could not be read now offers Open Data Sources, since collecting again repairs a damaged file.
- The note under a Security score row that most Macs did not report now says the share is of the Macs that were counted. It said the Macs that reported, which for FileVault is more than the Macs counted, since the hardware rule leaves some out. The workbook's score rows carry the same wording.
- A baseline, EA column or EA name in `config.yaml` or the EA results now shows with hidden characters removed and a length cap on the compliance cards and their spoken labels, the Trends baseline picker and the Config Doctor accuracy rows, as it already did elsewhere.
- The Trends snapshot archive no longer runs its bars past the card at 52 weeks and All. It draws at most 60 bars, each the newest snapshot of its days, the last one still marked as the latest, and says so under the dates.
- A Mac that has gone stale in Overview's Recent Activity now has a warning mark beside its date, and VoiceOver reads it as "Stale"; a security agent card below 80% coverage always says so in words (the line it fell below, when the number of Macs without it is not known) instead of relying on the warning colour.
- VoiceOver now names the controls it used to read as "button", "popup button" or "Toggle": the two folder buttons on Config > Output, the pickers in the schedule form, the connection and region choosers, the period picker and the custom Extension Attribute type, every on/off switch in Settings, Customize, Config and Schedules, the Acknowledgements tabs, and the remove buttons for a benchmark and a custom Extension Attribute.
- VoiceOver now reads more labels in the app's language and says what the screen shows. The Getting Started steps, the security agent actions menu and the Contact Gap info button have spoken names; a Security Posture priority tile with no count says the count was not reported; a benchmark rule no device reported on says "not reported" instead of "0 failing of 1"; one selected score card reads "1 score card"; and a Trends pill's direction (improving, declining, up, down) is translated with the rest of its sentence instead of staying English.
- Tooltips and labels that stayed in English in every language now follow the app's language: the Trends buttons that open the summaries folder, the hover on an Overview card that has a value, the coverage title of the security agent a score counts as EDR, and the Sources screen's "Used By" column.
- A run's row in Run History reads its status as "Status: Failed" in the app's language, not "status fail"; a DDM declaration's device count is translated; and the Overview's stale-data banner and the Schedules tier checkboxes name Refresh, Inventory and Scan in the app's language.
- Chart summaries read by VoiceOver now give a count as a whole number ("12 devices", not "12.0 devices") and name a trend's direction in the app's language.
- In other languages, the Trends and Present range pickers show "All" in the app's language, and VoiceOver reads the ranges as "4 weeks", "12 weeks" and so on instead of "W4" letter by letter.
- In other languages, a device row in the compliance benchmark list shows its "unnamed" and "unknown" words in the app's language instead of English.
- In every language other than English, the Protect screen's Open Alerts by Severity bars show their severity icon again. The icon was chosen by matching the English word, so a translated label fell back to a plain circle.
- The Trends screen no longer prints today as a snapshot date. With no snapshot in the chosen range, the Snapshot Archive says no snapshot in the range records the figure, and the chart's "at" caption shows no date, where both used to print today's date and mark it "latest".
- With unmanaged Macs left out, Outreach, the Overview table, the Fleet no-binary counts and the Devices list with its CSV export now count the same Macs as the daily summary when two Jamf records or two compliance rows share a serial, or a row has no Jamf ID: a Mac that cannot be told apart is kept, and a serial shared by two Macs with one unmanaged compliance row leaves both out. The Security coverage row's left-out count follows the same rule, and says so when the list its link opens holds other devices. The Managed column still shows each row's own flag, so a kept Mac can read Not managed.
- A later run on the same day that cannot refresh the Jamf Protect or Security Cloud match share now leaves the share the day already had instead of blanking it, and the count beside it still updates. This covers a Mac inventory or a device compliance snapshot older than the cache limit, newer inventory files that leave out a different number of Macs or mobile devices than the day did, and a Jamf Pro Mac inventory file that is there but cannot be read, which used to blank the share on Trends.
- When a day is rebuilt, the Jamf Protect or Security Cloud match share on Trends is carried over only from a run that left out as many Macs, and for Security Cloud as many mobile devices, with the same sources unreadable. If the counts differ, the share is dropped, so Trends does not show a share counted over a different number of left-out devices than the day's. The comparison is of counts: it does not prove the same devices were left out.
- The workbook's Compliance Posture tab shows a dash for "Stale Devices" when the device compliance snapshot is missing, empty or cannot be read, instead of a measured 0 beside the dash it already showed for the managed share.
- The Security Posture screen, the Config scoring card and the HTML report's definitions name the dates the "Checked in" score factor actually counted. When `stale_basis` lists dates only the Mac inventory has and no inventory snapshot is saved, the score counts the check-in alone, and the label now says so instead of naming the configured dates.
- A Present slide image whose notes run past one line (the reason a figure is measured differently, then the takeaway) shows them on up to three rows, wrapping a long reason by words (and a single word wider than a row by characters), instead of cutting it with an ellipsis. A Trends band chart image names the sources of the days it draws, not every day in the range. A sorted Reports table no longer lets an older sort replace the newer one, and the demo workspace's Reports tell apart two files made in the same minute.
- Creating a workspace over a config.yaml that cannot be read now stops there and says so, before any credentials are asked for, instead of calling the workspace ready and failing at First Report. The file is left as it is. Adding an environment to such a workspace says the same, and a dangling link at config.yaml counts as a file in the workspace migration too.
- Creating a workspace over an existing config.yaml no longer fails when the workspace folder cannot take a new file: the app looks for the file first and writes nothing.
- The Config Doctor row and the message when removing account names from saved snapshots is refused now say which workspace holds the removal back and why, for example that the app cannot use its `config.yaml`, not only that it keeps account names.
- Jamf Protect's Macs list no longer runs its agent columns (last connection, signatures, last disconnection) past the card at the narrowest window width.
- A collect no longer reads config.yaml on the main thread while it takes the run lock, and the time and list formatters shared between screens no longer risk two threads using one formatter at once.
- Japanese: the scheduled-run claim's expiry reads naturally after "shortly", and a "better" change on a tile reads as an improvement ("下降、改善"), not as a good state.
- The Overview's patch compliance and Protect rows, and the Audit's contact-gap link, open a Devices list that holds the unmanaged Macs their figures count, so the list is as long as the row says.
- With "Leave unmanaged devices out" on, the screens Groups & Searches, Policy & Profile Health and OS Updates, and the workbook sheets that list or count devices from jamf-cli reports (Patch Failures, Update Status and Failures, Compliance Devices and Rules, DDM Status, Blueprint Status, DDM Device Status, EA Coverage, Policy Health, Smart Groups, Group Hygiene, Protect Overview, Protect Computers and each custom EA tab), now say their figures count every device, unmanaged ones included. The workbook note is one line in the blank row under the sheet's title; no column moves. The Audit screen's jamf-cli counts do not say it yet.
- A screen whose figures all count every device says so once ("This screen counts every device, unmanaged ones included.") instead of naming each figure, and beside a left-out count the sentence reads "Figures that count every device, unmanaged ones included: …". The eye beside the note is open when nothing was left out. A day whose Macs were all left out says how many.
- With config.yaml unreadable, the School Overview and Present name only the kinds of device the district has, so a district with no Macs is not told its unmanaged Macs could not be counted.
- Trends draws the note about what the newest day left out directly above the chart, where it was off screen beside the chart at the narrowest window.
- The Protect and Security Cloud screens keep the match the store already holds when the newest computers snapshot cannot be read, where they said there was no inventory to match against.
- Protect's match card says every Mac was left out by "Leave unmanaged devices out" when that is why it has nothing to match, instead of asking to collect the inventory again.
- A Protect or Security Cloud match rebuilt on the screen says it reads the newest collected files, whatever their age.
- The Overview's agent cards divide by the same Mac count as the daily summary on a day whose total already left unmanaged Macs out.
- The period report no longer compares a compliance estimate with a benchmark score. A Summary row across the two gives no change, and the Daily detail sheet marks the day, as the Trends screen and the alerts already did.
- On Automation, Refresh, switching a schedule on or off and a finished Run no longer blank every Next Run and Last Run (the schedule rows are dated again after each).
- A Health Audit finding's severity is read one way for its count, its pill, its icon, the red edge and its sort, so a value in another case or with spaces around it no longer counts as Info in one place and Critical in another.
- The Health Audit's Finding, the Duplicate serials table's headers and the Devices Risk header keep their whole title beside the sort arrow in every language. With scroll bars set to always show, the findings table at the narrowest window scrolls sideways by a few points, as it already does in the longest languages, so a finding's name is not broken in the middle of a word ("Comput-ers with…" read as the opposite of "without").
- Every table cell that a narrow window can cut shows its whole value when you hover it (Devices, Policies' findings, Health Audit, Duplicate serials, Searches' Site, Backups, Reports), and a cell with no value has no tooltip, only "Not available" for VoiceOver. Where an empty cell means nothing is set (no error recorded, a group with a member count and no description) VoiceOver says "None"; where the source did not report it, "Not available". The Devices and Jamf School ADE serial cells say it too.
- On Automation, Next Run and the Next up callout showed a dash for every schedule on a real Mac. Each enabled schedule now shows when it next runs, as the Overview already did, and the Next Run column sorts by it.
- The Next up callout on Automation read the text of the Next Run and Last Run columns, so a run more than a week old counted as next year and the countdown ring showed empty (the monthly demo schedule). It reads the schedule's own times.
- A Jamf School collect where only a source that has never saved a snapshot fails (for example a key that does not allow one method), while the others are not due yet, now reads Partial instead of Failed. A source that saved before and now fails still reads Failed.
- The School workbook shows a dash where Jamf School sent no count (device group members, class students and teachers, iBeacon major and minor), not 0, and a count that is not a whole number or is negative shows a dash instead of a rounded or wrong figure.
- Advanced mobile searches show a dash in Display Fields where jamf-cli gave no list of fields, instead of 0, and a search with no list sorts last.
- A chart exported as a PNG from Compliance Posture, Protect, Security Posture, Updates or Extension Attributes says "Source: demo data" in the demo workspace, where it named a report command that never ran.
- The Patch Titles PNG export shows its title and its "Source: … · Generated …" footer; the table had covered them. It holds 9 titles (was 12) so they fit with the "not shown" line, and the CSV export still lists every title.
- Counts of 1,000 or more in the exported images group their digits (1,234), as the bar labels already did: the footers, the snapshot count in a slide's range line, the totals under the donuts, the Patch Titles "not shown" line, the Trends axis, the count beside a Trends line, the OS adoption bars, the donut centre, legend and slices, the takeaway under a count chart and the Extension Attributes value export's tiles. A donut slice of 1,999 no longer reads "1k". A total of one reads "1 device", "1 plan" or "1 more title not shown". The "Other (N versions)" slice of the OS donut export is in English, like the rest of the image.
- Guided and Annotated now name each line at its end on Trends and in Present's slide images, as the Chart style card says (before, only Patch velocity did); Trends' exported image names its line too. Plain draws as before, and the workbook keeps its legend.
- Active counts only the Macs in contact within the stale days, and names the rest. A Mac with no usable date, a date in the future or no Jamf binary used to count as active because it was not stale. The Overview's Active card now leaves it out and says how many under the figure ("3 Macs not counted: no usable date or no Jamf binary"), its hint says so, and Trends marks the day the count changed its definition. The first collect after upgrading counts each earlier day again from its snapshot where the snapshot is still there, so those days read the new definition; a day that cannot be counted again keeps the figure it was counted with. A day that keeps the older count still opens the Devices list of the Macs in contact, and the list says why it shows fewer than the Overview: the older count included Macs with no usable date, a date in the future or no Jamf binary. The notes under a Trends chart that steps because a definition changed say the change "can account for the step there" rather than that the step is not the fleet, and a score step back to the older "Checked in" definition is named as that, not as a change to the score settings. The French and Spanish Active hints say "N days or less", as the other languages do.
- With a `stale_basis` that reads the inventory or contact date and no `computers` snapshot to read it from, the Executive Summary's age tiers and its Checked in score row, and the Check-in Health subtitle, count the check-in alone and say so, as the daily summary and the Active Devices tab already did. Before, the tiers put every Mac in Recent and the subtitle and the score row named dates that were not counted. The same goes for the stale count of a threshold over 1000 days.
- With **Leave unmanaged devices out** on, the note under the Security Posture header, the workbook's scope line and the HTML report's strip count every Mac their security rows list that cannot be matched by serial or Jamf ID (a serial two Macs share, no serial, or one no other list has), once each. Before, they counted only the Macs the `computers` and compliance lists could not place, so a Mac only the security rows named was kept and never mentioned.
- The Health Audit findings table keeps its column titles whole in every language ("Recommandation" was cut to "Recomman…" in French); in the longest languages the table scrolls sideways instead.
- Protect's computer list sizes its Web Protection, Full Disk Access and Connection columns from the longest label in your language (Spanish "SIN CONEXIÓN" overran Connection) and narrows the name and plan columns to make room; the Schedules Last Run title is no longer cut, and a profile, plan state, update status or attribute type too long for its column is clipped with its full text on hover instead of drawn over the next column.
- The demo workspace's Stale computers tile, Active Computers and Offline Outreach tiers agree (26), the demo mobile trends add up across platforms in every week, the Overview's "Issues as of" day is the snapshot day, and demo Macs show a last-contact date instead of "14 days ago".
- The Security Cloud part names platforms as macOS, iOS and iPadOS instead of Jamf's raw MAC_OS and IOS, and shows its High and Medium line inside the Risk category card, without the year when it is this year.
- Page tables keep room for the sideways scroller only when their columns do not fit the window, so Generated, Automation and Backups no longer show an empty band under the last row in a wide window.
- The Generated, Automation and Backups tables end at their last row instead of showing empty striped rows under a short list.
- Devices grouped by Site no longer shows a separate "None" group beside "Not set"; a device Jamf Pro lists in no site is in "Not set", also in the Devices CSV Group column.
- The Devices note about data not collected names a missing product once ("needs Jamf Protect") instead of after every item, and the "Not checked" line does the same.
- Compliance Benchmarks no longer lists every rule with an empty bar under Per-Rule Distribution when no device has reported a result.
- A Mac with no serial number, OS version, user or model shows a dash in the Devices and Offline Outreach tables instead of a blank cell, and Copy Serial Number is offered only when there is a serial.
- On the Overview, the longest rule ID in Top Failing Rules no longer pushes its bar to the right of the others, and the Recent Activity table no longer leaves a blank strip under its last Mac. The Health Trends detail rows keep their bars aligned the same way.
- Trends no longer rounds an average count to a whole number: Min · Max · Avg and the "Average" line show 1.5 where the average is 1.5.
- The Trends "Security Posture · Compared" subtitle names only the figures the chart draws, and a line under the chart names any chosen figure with no snapshots in range.
- The Trends subtitle, the Snapshot Archive and the hero chart label their snapshot count as "N snapshots in this range" ("1 snapshot" for one), since it counts the range shown and not the files in the summaries folder.
- Patch velocity names each title at the end of its line, and a title whose line ends at 100% keeps its whole name instead of losing its top half at the plot's edge, as the Trends lines already did.
- A group or advanced search whose name is empty reads "Untitled Group" or "Untitled Search" in the Name column, as one with no name does, and sorts last in either direction.
- A beta build is offered the stable release of its own version in the update banner, so a tester learns when the final build is out. Before, it read "up to date".
- Dates on screen read like "Dec 14" (with the year when it is not this year) on Fleet, the Trends range pill, hover text and Snapshot Archive, and the Patch Titles and OS Updates release columns, instead of "2026-12-14". Reports and exports keep the full date.
- The Fleet macOS and iPadOS adoption charts, and the Trends charts, no longer cut off the last date on their horizontal axis.
- A table on a page (Devices, OS Updates Failed Plans and the others) is tall enough that its horizontal scroller no longer covers the last row; Devices with a few Macs no longer scrolls inside itself.
- Devices shows Last contact as "Nov 30" (with the year only when it is not this year), so "(inventory)" after it is no longer cut off.
- A webhook kept in an old schedule's `--notify=<url>` form, a `zsh -c` string or an environment value is blanked in the archive copy of the plist, and the cleanup of older archives blanks it in place. Before, only the form with the URL as its own argument was.
- The stale-days recount tries a snapshot again on the next load when its first read failed (a file that was evicted or busy). Before, the day kept the old rule's count for good. Two loads at once no longer drop each other's results.
- The Managed Login Items profile matches the app's background item by label and the team that signed it, and no longer suggests a label alone, which would also approve a look-alike item.
- Count charts on screen (the Trends chart for a count, the mSCP band chart and the Extension Attributes value chart) mark their axis in whole numbers, as the workbook's charts do; a short axis could show halves and print them rounded (2, 2, 1, 1, 0).
- The Trends mSCP band chart, and its metric pill's sparkline, fit their axis to the tallest day's bands. It had a fixed 0 to 500 axis, so a small fleet's bands were a sliver along the bottom.
- The Extension Attributes value chart shows the tick for its longest bar. With the axis ending at that bar, the last number was left off (two bars of 2 ran to the edge under ticks 0 and 1).
- Patch Compliance no longer counts an empty device ID as a device with failures: failing rows without an ID count by device name, so "Devices with failures" agrees with the Failures column.
- The Jamf Protect header says how many alerts are open when that differs from all alerts ("8 alerts (2 open)"), so it no longer reads as disagreeing with the open-alert chart.
- The OS Updates Failed Plans and Error Devices tables, and the Patch Compliance Recent Failures and Policy Profile Failures tables, are as tall as their rows (up to the page) instead of padding a short list with empty rows, and the Plan State Distribution legend keeps each count next to its name.
- The Overview shows the workspace's own card names, decimal setting and security policy as soon as the app opens. Until a workspace switch or a visit to Config, it showed the defaults ("Compliance Benchmark", "EDR Agent Coverage", one decimal). Trends alert lines were missing for the same reason.
- The AI insight no longer states a security share backwards. With a control on for 20% of Macs it could write "20% of devices lack System Integrity Protection"; it now gets the gap first ("not enabled on 80% of devices; the other 20% are fine") and reports 80%. The same applies to FileVault, firewall, Gatekeeper, the macOS-current share, patch compliance, the benchmark and the mobile shares, on every insight card.
- OS Updates no longer says "No update status data yet" when the collect found update plans but no device statuses; it shows the plans.
- Offline Outreach's table fits the default window: the relative "Last Contact" column is now a hover on Days Since.
- Generated shows the whole report type.
- The AI insight less often calls a shrinking gap "a decline": it now uses that word only where the figure got worse.
- Automation's schedule table fits its card again, so each schedule's menu (Run now, Delete) is in reach without scrolling sideways. The cadence is in the schedule's summary line, the run mode sits under the profile and the last status under its time.
- Compliance Benchmarks no longer shows a green 0.0% beside every rule when no device has reported a result; it says so, and the rules show a dash.
- Offline Outreach opens on the first tier that has Macs instead of an empty Offline tab.
- Groups & Searches gives group names the width the mostly empty Description column had, and the full name shows on hover.
- Jamf Protect's Computers list has column headings.
- OS Updates gives each plan state its own colour on the donut; failed, exception and canceled were all red and every state in progress was blue.
- Policies & Profiles shows each finding once instead of the check's name beside a sentence saying the same thing.
- The View menu lists workspaces by name ("Switch to …") and only the ones that exist.
- Health Audit opens faster: its findings show as soon as they are read, and the integrity check and the cards below fill in after. Picking the newest saved snapshot is also quicker on every screen, most in a workspace with months of history.
- On Patch Compliance, a Recent Failures action that reads "Error: … not successfully installed" is red, not green, and the Status Date shows the date and time in full.
- Groups & Searches no longer draws a group's Empty and Unused labels over its member count, and Group Hygiene's group names have room.
- On Patch Compliance, the Failures column of the Patch Titles table no longer sits under the scrollbar at the default window width. The "On Latest / Total" column header is now "On Latest", and the room goes to the title. The table now fits the smallest window width, ends after its last title with no blank rows, and shows a long title or version in full on hover.
- On Jamf Protect, a long plan name in the Computers list takes two lines at most; hover shows the whole name.
- The AI insight no longer calls the benchmark figure and patch compliance both "compliance". The benchmark figure is named "Compliance benchmark".
- When the on-device model is still downloading (often right after a macOS update), an AI insight card now has a **Try again** button, and Run History shows "Explain this run" when you next select a failed run after the model is ready. Before, the card kept saying the model was still preparing and the button stayed hidden until you switched workspace.
- An exported chart image and the Audit findings CSV are now in English whatever language the app shows, like the reports. A chart saved with Export PNG wrote its footnote and other labels in the app's language, and the findings CSV renamed the failed-commands row the same way; the chart on screen keeps your language.
- An AI insight card on a workspace with few figures no longer fails with "Too much fleet data for one insight … Narrow the date range" after several minutes. The model was asked for at least three findings and, with fewer to give, kept going until it ran out of room; it now gives one to six, and every on-device AI answer (insight cards, the report summary, Explain this run) has a length limit.
- AI insight cards and the report summary no longer compare a figure with a target nobody set. With few figures, a card could say compliance "is below 70.0%" to explain a warning; the model is now told no figure has a target.
- The Security Posture AI insight no longer reports P0 and P1 action items as a number of Macs ("Four devices have P0 action items"). They count failing controls, and a Mac failing two counts twice; every AI prompt now says so in the same words.
- When the Mac cannot reach the Jamf Pro server (no network, VPN or DNS), a collect now fails as an outage and says the server could not be reached. Before, it reported expired credentials and asked you to re-authenticate, because jamf-cli exits 3 for both.
- A day with no connection to Jamf Pro no longer adds a point to Trends. jamf-cli's overview answers even when the server is unreachable (Health Status offline, every figure N/A), and the app counted that as collected data, so it wrote that day's summary from older snapshots. Summaries written this way before this fix stay on disk.
- The Health Audit no longer records "no findings" when its checks could not run. jamf-cli ends with "All checks passed" even when every check failed to reach the server; the audit now counts as not collected.
- The Overview's banner for data that could not be collected no longer guesses that the tenant does not return it; it points to Run History for the reason.
- The OS version adoption chart's caption no longer suggests 12 weeks of history when the daily summaries record versions for fewer.
- The Jamf Protect page no longer runs wider than the window at narrow widths. A computer row that doesn't fit moves its last connection, signatures and disconnection reason onto a second line.
- The Reports list counts a workbook's mobile devices as well as its Macs. A Jamf School workbook, or one for a Jamf Pro fleet with iPads and iPhones, showed only the Macs, so a School workspace with 2 Macs and 13 iPads listed 2 devices.

- The Health Audit no longer shows "Last audit: Never", "No audit findings yet" and a Collect now banner for a moment while it reads the saved audit; it says it is loading.
- Where a Trends chart's figure was measured differently on days close together, the "Measured differently" lines share one label instead of printing over each other, and a label near the right edge stays inside the chart. The workbook's chart images follow the same rule.
- The Trends takeaway prints its figures as whole percentages, as the large figure and Min · Max · Avg beside it do, so "held at 1.4%" no longer sits next to "1%".
- Security Posture says "No data for FileVault" when no Mac reports FileVault, and keeps the hardware-encryption reason for when that rule left Macs out of the score.
- Jamf Pro notifications are named in words ("Patch extension attribute", "DEP instance expired") instead of Jamf's raw keys; a type the app does not know is shown as Jamf sends it.
- The Overview's mobile Passcode compliant line reads "0 of 1 reporting device", not "0 of 1 device reporting", which read as none reporting. Management health's per-value rows add how many Macs did not report the field.
- The Trends takeaway no longer says a figure "held" when it moved and came back: it says it ended where it began and the range it covered.
- The Trends Compared chart legend shows a dash for a line with no figure on the newest day, instead of its last figure from weeks before.
- Fleet's macOS card says what its Model families and Security gaps figures count: kinds of Mac reported, and failed FileVault, SIP and Firewall checks summed over Macs (not a number of Macs).
- The Health Audit's Finding column keeps room for the finding's name on a narrow window, and shows the whole name on hover. The Recommendation column is wide enough to read instead of cutting its first words off.
- Patch Compliance no longer colours Days Behind as late for a title every device already has at its latest version, and Patch Velocity's line labels have room for a longer title.
- The Fleet Drift tab's "Generated" time and the HTML report's history entry use the time the report run started, like the other tabs, not the moment each was written, so a run that crosses midnight shows one date.
- Policies & Profiles no longer puts one tile alone on a second row. Patch, Extension Attributes, OS Updates, Security Posture and Offline Outreach fill their tile rows evenly too, and tiles in a row are the same height.
- Jamf Protect's Computers rows start at the left edge of the card, with no empty space before the computer name. A computer with no last connection time shows a dash there, so its later columns line up with the other rows.
- VoiceOver no longer speaks the symbol name of some decorative icons (a clock, a tag, a terminal, a checkmark in the workspace menu and others on Schedules, Data Sources, Backups and the sidebar), and says the severity of each AI insight bullet and the state of a connection, where only a colour showed it. With Differentiate Without Color on, status dots become shapes and pills carry a shape beside their text.
- Moving the pointer over the Trends archive bars redraws only the bar under it, and a refresh's progress lines redraw only the status bar, not the whole window around the screen.
- A daily summary with a percentage below 0 or above 100 is set aside as damaged, like one with a negative device count, instead of showing a figure such as "72000.0%" in Overview's Since last collect. The app never writes such a value; a hand-edited file or a peer's copy could.
- Trends no longer keeps the app busy while it sits open. The pulse on a worsening metric and on the latest archive bar redrew every chart on the page on every frame, which used a quarter to half of the app's main thread for as long as Trends was on screen.
- Changing the Trends range on a year of history takes about half as long: the chart no longer rescans every daily summary for each point it draws.
- Mobile "OS current" changes are no longer compared across the 3.0 change in how Apple TV and Vision Pro are judged. The daily summary records which way each day was judged, and a Trends change, a `mobile_os_current_pct` drop alert and the AI insight skip a comparison between the two.
- Older ea-results files without a stamped name count again in the compliance trend, the EA coverage drift and patch adoption history.
- The workbook shows a dash instead of 0 for a figure Jamf did not send (patch attempt, update and install counts, DDM and blueprint counts, group member counts, pending counts), and a group with no member count is no longer listed as unused. The HTML report does the same: a policy, install-error, patch-queue or OS-version figure Jamf did not send is left out of the sentence or shown as a dash, not 0.
- Old launchd log folders that also hold the old Python runner's `status.json` are now moved to the Trash with the rest of that leftover, not kept.
- Config Doctor and the run log keep listing saved snapshots that may still hold account names when the cleanup cannot rewrite them (a link, a hard link, a file over the size limit, or one that isn't JSON). Before, a second pass dropped them from the warning.
- On a Mac west of UTC, release dates showed one day early in the workbook's OS Currency tab, the HTML report's OS currency section, OS Updates (all from SOFA) and Patch Compliance's Version History card. They now show the day the source gives.
- The Health Audit's Mobile Devices card judges the fleet once instead of once per finding.
- One file the permission sweep cannot change (on a network folder, for example) no longer makes the sweep run again at every launch; it is counted in `legacy-cleanup.log` instead.
- A scan time far in the future, or a scan file stamped in the future, no longer makes a Mac look freshly scanned; it is rescanned and shows no Scanned date.
- Security Posture shows a dash for Total Computers, and no total in its insight, when the security report has no device total, instead of 0.
- The Policy Health sheet shows a dash for a summary figure jamf-cli did not report, instead of 0.
- The HTML report's computer compliance tile no longer counts a computer with no failure count as passing; it is left out of the share.
- Snapshot retention in archive mode no longer overwrites a file of the same name already in the archive; the newly archived file gets a numbered name. An archive folder that is the snapshot's own folder is left alone with a warning.
- A security report with no total device count now shows P0 and P1 as not reported, and the workbook's security sheet shows a dash instead of 0 for Total Computers and for any figure it has no total to work out.
- jamf-reports verify no longer crashes on a manifest that lists an artifact named "" or "/"; it reports the name as refused.
- The Patch Summary Dashboard no longer counts a patch title with no devices as 0% and Critical; it is left out of the compliance bands.
- A far-future date in a snapshot's file name no longer dates the server-health credential figures, the Protect agent health check or its first-seen date; such a file reads as having no date. The MDM command health, DDM, Groups & Searches and Jamf School snapshot dates follow the same rule.
- One non-text item in `sheets.only`, `sheets.skip`, `sheets.order`, a custom EA's `current_versions` or `platform.compliance_benchmarks` is skipped and the rest of the list is used, instead of config.yaml failing to load. Config Doctor names the skipped item, and a value that is not a list at all.
- Offline Outreach no longer freezes the window while it reads a large Mac inventory.
- The sidebar's "Synced … ago" label no longer scans the data folder on every hover, and it counts up on its own.
- Reports and Data Sources no longer freeze the window while they list and open every report workbook and snapshot family.
- A daily schedule that ran at the morning catch-up no longer shows as Overdue after its evening fire time, in the app or in the overdue digest.
- A collect that is split across the day posts one success card, from the run that finishes the day, instead of one from each part; a split day whose later part never runs posts no success card that day. Metric alerts still go out once a day per rule.
- An unexpected failure while writing a workbook sheet now appears in the run's log, so Run History shows what failed.
- Exporting the log from Settings tells you when the file cannot be written.
- `jamf-reports schedules list` prints `IN-PROGRESS` for a split collect that is still being continued.
- The Protect Plans card and tab say "Not reported by this jamf-cli" for the USB control count when no plan carries the field, and keep "Could not be read" for a field that is there but unreadable.
- A link or other non-regular file in place of the newest Protect overview, alerts, computers or plans snapshot now reads "could not be read" instead of "not detected".
- When more than five privileges are missing, the server health card, tab and Config Doctor row say how many are shown ("5 of 8 shown").
- The Protect agents card, the workbook and the HTML report give the unit in the counts ("3 of 11 computers"). In the workbook this changes the text of those cells.
- The wiki and `config.example.yaml` now say which keys a shared workspace pins (all 23), that a collect or report started in the app also uses the safe values, that opt-in sources are not listed in `collect_skip`, and that a logo outside the workspace needs no opt-in.
- An enrollment-token list that cannot be read no longer clears the ADE token expiries the daily summary already recorded; the earlier ones stay until a readable list replaces them.
- A day with no Jamf Protect computers no longer keeps the earlier day's disconnected, signature and agent counts beside a computer count of 0; they read as not reported.
- A link or other non-regular file in place of the newest Protect signature, Protect installer, certificate authority or enrollment-token snapshot now reads "could not be read" instead of "not collected".
- A config.yaml whose `jamf_cli.collect_skip` holds an item that is not text (a bare number, a nested list or a mapping) no longer stops the app reading the whole file; the item is skipped, as the shared-workspace pin does, and Config Doctor names it. A `collect_skip` that is not a list at all (`collect_skip: sofa`) turns nothing off and Config Doctor says so. The Data Sources switch also reads the list the way the pin does, so such an item no longer makes it refuse with "changed on another Mac".
- Turning an admin hygiene source on or off in Data Sources no longer fails with "changed on another Mac" when `jamf_cli.collect_opt_in` also holds a name that is not a source, and a list with one item that is not text keeps its valid sources instead of turning them all off.
- A file named for a date far in the future, or a summary dated years ahead, can no longer pose as the newest snapshot or summary; a Mac in another time zone is still read as collected.
- Device detail values have control and direction-override characters removed before they are shown.
- The cross-platform overview keeps the platforms with the most devices when it has to leave some out.
- The Overview's "Since last collect" no longer shows the benchmark-rule count from an older day's summary as if it were current.
- A Mac detail value that is a name or department with an underscore (such as FIELD_OPS) is shown as typed instead of being rewritten as a status.
- The cross-platform overview shows at most five platform cards (with an "N of M shown" line) and cleans platform names read from a summary.
- Fleet Drift no longer counts a Mac whose OS version is the literal "Unknown" as a macOS change.
- A snapshot whose file name is stamped more than a day ahead (from a Mac with a wrong clock) is no longer treated as the newest one.
- Patch version history says "median 1 day" instead of "median 1 days".
- A Health Audit that finds nothing is saved as no findings. jamf-cli then prints nothing but "All checks passed", and the app recorded a failed collect.
- With `jamf_cli.require_manifest` on, the Health Audit read the snapshot manifest as its newest audit and showed no findings. It now skips the manifest and sync-conflict copies, orders audits and group analyses by when they were collected rather than when a sync service last touched the file, and shows that date.
- The Health Audit the app runs on its own at launch gives up after an hour when jamf-cli never answers, as a collect does, instead of waiting until the app quits.
- A Platform API workspace's daily summary lists Platform among its products. It listed Jamf Pro only, although the Platform reports had landed.
- Setup's Validate step no longer fails a working Jamf Pro or Platform API profile when jamf-cli holds a Jamf School profile. jamf-cli then exits 1 and prints its error after the results, which the app could not read. jamf-cli prints a partial failure (exit 7) the same way, so the data that did arrive was not saved and the reason jamf-cli gave was lost; both are now kept.
- The device page and the Health Audit's Management card show a Mac's Apple enrollment type in Jamf Pro's words ("Supervised", "Device", "User", "None", "Unknown"), not as the API sends it ("supervised"). Jamf Pro reports it for Macs on macOS 27 or later. The workbook keeps Jamf's value.
- A tile title that may take two lines (Overview score cards, the new platform sections) no longer cuts off after one line when the line under the number also wraps.
- Screens show Jamf's codes as words: the Jamf Protect disconnect reason ("Keep-alive timed out", not `MQTT_KEEP_ALIVE_TIMEOUT`), audit, policy and Protect alert severities, policy finding checks ("No scope"), and the OS Updates statuses, plan actions, plan errors and error device statuses, Jamf Protect alert and kill-chain event types ("Close", not `close`), extension attribute input types and blueprint states. On OS Updates, devices whose update is installed now read green and those still downloading blue; they were grey. The workbook, HTML report and CSV keep Jamf's values.
- In-app trend charts (Trends, Patch velocity) draw straight lines between measured days instead of curves that invented values between them, and a Patch title with one measured day shows as a point. Compliance Posture's per-OS bars are drawn to one scale, so a macOS version with fewer Macs has a shorter bar.
- A scheduled run that stops partway now counts SOFA, patch release dates and the device scan among the sources it left, so its log and the next run's "collected so far" line give the right numbers.
- A scheduled run no longer says "Trends updated" in Run History when it kept the day's summary unchanged, such as a run that stopped for a refresh in the app or found nothing due.
- Compliance Posture no longer lists a control as "0 failing" when no Mac reported it: the bar reads "Not reported", and Macs that did not report a control leave its share instead of counting as passing.
- The Trends hero no longer shows an older day's figure as current when the newest summary did not measure the metric; it shows a dash and says so. The EDR agent's trend arrow on the Overview follows the same rule.
- A score card's detail page says "0 of 4 summaries" when summaries exist but none carries the metric, instead of "0 summaries".
- Leaving the Setup tab in the middle of a setup that has already saved a jamf-cli profile or workspace folder keeps it: coming back resumes it, and Start over (now offered in the app as well as on first launch) removes what it saved.
- When `jamf_cli.data_dir` names a folder the app refuses, Devices, Data Sources and the Trends history backfills now read nothing and say why, instead of quietly reading the workspace's default `jamf-cli-data` folder.
- A patch failure scan whose output has no device-failures section is no longer saved as "no failures". It is recorded as a failed attempt with its cause, so it cannot read as every failure clearing at once.
- The managed preferences notes said `defaults read com.tonyyo.jamfreports` shows a profile's values. It shows only the user's own; the profile's are in `/Library/Managed Preferences`.
- Short labels in the translated app now carry a note for translators saying whether each is a button, a label or a status. Some translations that read the wrong sense were corrected, such as Japanese "Previous" on the Overview drill-down, which read as "go back". The Environment card's button now reads "Change…" and the Policies table's column reads "Finding", so neither shares its text with a label that means something else.
- A Jamf School device scan that was due could be skipped by an unforced run that included the scan tier, because `school-devices` had already landed that day; such a run now collects the devices list whenever the scan is due.
- Jamf Security Cloud's "stopped early" line listed its source as left even after it was collected.
- Send test notification now sends its card in English, as every other webhook card is. In a translated app it went out in the app's language.
- The HTML report is back to about 2.12's speed on large fleets, and the workbook is a little faster. Reading each Mac's dates no longer also reads its FileVault and encryption fields, which only Fleet Drift uses, and the patch history no longer re-reads every snapshot's date while sorting. On 6,000 synthetic Macs the HTML report had needed about a quarter more work than in 2.12.
- A config.yaml that does not decode no longer lets a Jamf Pro backup go to a shared folder whose only sign of being shared is `shared_workspace.enabled: true` in that file. The backup now skips Jamf Pro with the "config.yaml could not be read" line, as it already did on storage the app recognises as shared.
- A config.yaml with hundreds of values typed as numbers where the app wants text (fewer in a large file) now fails to load with an error naming the key, instead of being read again once for each value, which could hold up every scheduled run on a large file.
- A workspace folder created by the existing-profiles setup or the Overview's Initialize is now kept out of Spotlight from the start, as onboarding's already were; before, it waited for the next app upgrade. Setup writes the marker only into a folder it creates, so one you removed from an existing folder is not put back; the upgrade migration still marks workspaces made before the marker existed.
- Run state files, the daily summary, the shared-workspace claim, the retention marker and the device lookup cache's freshness file are now written readable by your user account only (0600), as the permission sweep after a run leaves them. Before, they were written at the default 0644 until that sweep, and kept it when a run stopped before the sweep. New folders inside the workspace are created owner-only (0700); the sweep tightens existing ones, and a finished workspace merge tightens the `_merged` folder. A report or retention archive folder outside the workspace keeps the default mode.
- The upgrade step now also makes the default `~/Jamf-Reports` folder readable by your user account only (0700). Older builds created it at 0755, so other accounts on the Mac could list workspace names; new installs already create it owner-only. A workspaces folder you chose yourself, a link, or one on shared storage keeps its mode.
- On a workspace marked shared only by `shared_workspace.enabled: true`, a config.yaml that does not decode no longer lets two Macs collect at the same time: the collect still takes the shared-workspace claim and checks for a peer's recent collect.
- `jamf-reports schedules list` shows an all-profiles schedule's worst status across its workspaces, where it showed the first one's. STATUS is the fifth tab-separated field, in capitals, ahead of `(disabled)`.
- Devices says when the No prestage list cannot be built because the enrollment snapshot is not collected, could not be read or is out of date, and when a "since last collect" list has no comparison to run. Before, either read as no matching devices.
- The log now records a run that could not be written to Run History, a config.yaml that does not decode when Trends looks for alert levels, and a manual refresh request that could not be written.
- Trends says so when config.yaml cannot be read and no alert levels are drawn, as the Overview already did, instead of leaving only a log line.
- Logs and archived old background items now hide the address after `--notify` whatever its host, including inside a shell command and in an environment value, and recognise the retired Teams connector address.
- The collect log counts a volume purchasing location whose id cannot be asked for.
- The device page's Back button is read as "Back to Devices" by VoiceOver.
- A Security Posture exposure row's link lists every Mac on that release, including ones that report it as "26.7.0" when the row says "26.7".
- Server Health keeps the volume purchasing locations that need action (used up, then not reporting licences, then fewest left) when it shows only five.
- Config Doctor ends its list of text-list problems with "N more problems not shown" when there are more than 20.
- A host name or app version a Mac on shared storage writes can no longer pass for a run-log marker or fill a Config Doctor row: the host's short id is filtered like its name, and the version is cut to 32 characters. A folder the config names that the app cannot resolve is now logged and shown with fixed wording instead of the config's own text.
- The legacy-residue sweep and the workspace upgrade step wait for the next launch when the app opens in demo mode, so demo mode changes nothing on this Mac.
- A School collect that crosses midnight is dated by the day it began, as the Jamf Pro collect is: its summary, the once-a-day device scan, the source refresh stamps and the history marker agree. Protect and Security Cloud collects take the same day.
- A last-contact date ahead of this Mac's clock reads as 0 days in the Devices list, the Groups analysis age and the dashboard, as the HTML report already did, instead of -1.
- When config.yaml cannot be read, the Audit cards for Management Health, Server and admin health, Deployments and Management settings judge snapshots by the 168-hour cache-age limit, as the reports do, and say so, instead of showing an old snapshot as current.
- Shares on the Compliance, Updates, Extension Attributes, Security Posture, Protect, Patch, DDM and School device screens follow the decimals setting. A boot volume at 89.6% no longer prints as "90% used" under the warning list in the Management Health workbook tab.
- Counts of one read "1 record affected", "1 declaration", "1 item", "1 field", "1 factor" and "1 attempt" instead of the plural.
- Management Health says when a certificates, local accounts or storage snapshot exists but could not be read, instead of showing those findings as not collected.
- A day's stale count is recounted under a new stale rule only when the day's own ages reproduce the count it recorded; damaged ages no longer turn a stale fleet into 0 stale.
- A missing exploited-vulnerability or release list in the macOS feed counts the Macs behind it as not judged, instead of clean or current, and a server-health snapshot that lacks a "not measured" tally reads as unreadable.
- The management counts in the daily summary (expiring identity certificates, more than one local admin, low disk) are no longer written from a computers list that did not land and is older than the cache-age limit.
- Moving to the demo or to the next workspace when the active one disappears drops the previous workspace's device list, filter results and queued list.
- Connection types read in words ("Jamf Pro · OAuth2", "Jamf School · API key") in Settings, Data Sources and the workspace cards, not as jamf-cli's raw `oauth2` and `apikey`.
- Config help lines (the one under Thresholds › Stale counts, for one) show in full instead of being cut off, a Custom EA's column name has room and shows whole on hover, and a Snapshot Archive family's Globs and Used By show whole on hover.
- The sidebar's workspace badge reads "NFR" for a workspace called "nfr-pro", not "NFR-".
- Automation's Data Freshness note names the two heavy per-device scans in words, not a command-line flag.
- Offline Outreach's Copy email list and Copy table buttons are off while the selected tier has no Macs.
- Compliance Posture titles each mSCP card with its baseline's name, so two baselines no longer both read "mSCP Compliance". Small capital labels keep "mSCP", "macOS" and "iPadOS" as written instead of "MSCP".
- The Devices search box is wide enough to show its whole hint at the smallest window.
- The Health Audit's Command health and Platform checks times read like "Last run" (Dec 14, 06:05), not "Dec 13, 2026 at 2:26 PM".
- Settings says "Up to date: 3.0.0 beta (2908)" instead of nesting one set of brackets in another.
- A device's page says "Jamf Pro last contact" and shows it, and its last inventory, as a short date like the rest of the page.
- A point prints one value on Trends, the Overview cards, Present and the exported Trends images, so a share of 2499 of 2500 reads 99%, not 100%.
- A PDF report that came out empty or not as a PDF (WebKit can report a print done when it stalls under load) now fails the export and logs why, instead of being saved and listed as a report.
- `jamf-reports collect --profile <name>` for a Jamf School login that has no workspace yet is no longer refused as a Jamf School profile: it creates the workspace and collects School data on that first run, and `schedules add` and a schedule's first run accept such a login the same way. A Jamf Protect or Jamf Security Cloud login with no workspace is still refused before any folder is created.
- A collect where every Jamf Pro source failed with exit code 2 now exits 1, not 7, when the only sources skipped as not due are Platform API, Jamf Protect or Jamf Security Cloud ones that run as a login of their own: that skip says nothing about the Jamf Pro login. A source skipped as not due on the Jamf Pro login itself still leaves the run partial.
- Saving to config.yaml checks the file before it reads or copies it, and refuses one that is not an ordinary file, with a message that says so.
- Turning **Leave unmanaged devices out** off keeps a copy of config.yaml, and says where, when it removes an earlier copy of the `devices` block along with the last one.
- Saving over a config.yaml that repeats one key thousands of times no longer slows down in step with the square of the repeats.
- A `devices` block in config.yaml that is not a set of settings now says that only the **Leave unmanaged devices out** switch was not saved, as the rest of the save was written.
- A name typed on a screen and saved as a key in config.yaml (an extension attribute, sheet or column name) is written so that it reads back as one entry, whatever characters it holds. The folder the app creates when a settings block is the first thing saved is private to you.
- When a compliance file is there but cannot be read, the log names the file and says the left-out Macs were placed by the inventory rows alone, for Fleet Drift and for the Protect match.
- The screens read config.yaml as UTF-8 text only, as the report does: one in another encoding is skipped with a message, where the screens could read a device scope the report would not load.
- A Jamf School collect that fails with exit code 2 now exits 1, not 7, when a source that saved a snapshot before is the one that failed, whatever other sources are not due; a source that never saved one still leaves the run partial.
- A scheduled run that stood down for another Mac and then rendered a report with sheets that failed to write now records partial and exits 7, not skipped with exit 0. With every sheet written it stays skipped.
- A schedule that ran no profile (every one skipped or left out) now shows as skipped, not ok, on the `tick:` line; its exit code is still 0.
- `jamf-reports schedules add --tiers ,` (a list that names no tier) now stores no tiers, so the schedule's mode picks them, as the background item's own `--tiers` reads such a list. It used to store every tier, which ran a snapshot-only schedule's inventory and scan tiers.
- The first scheduled run of a Jamf School login nobody has collected now creates its workspace and collects School data, as `jamf-reports collect` does, and keeps that workspace out of Spotlight like any new one. It used to fail with exit code 1 at every wake, saying the login was a Jamf School profile.
- A list from jamf-cli that holds an entry that is not a record (a bare string or number) is not saved, and the source now records why: output this app cannot read. Notifications, volume purchasing, log retention and ADE devices used to keep an empty record for such an entry, and several refusals recorded no cause.
- With Leave unmanaged devices out on, the Fleet Drift tab says when a day had no readable device compliance list: the note on New Enrollments names that day and says its left-out Macs were placed by the computers list alone, so a Mac under Left Scope or Back in Scope for that reason alone is not a surprise.
- The scope line in the AI report summary names its whole-fleet figures in English in a localized app, as the rest of what the model is given is.
- A department, building or site names file that cannot be read is now reported with the other read warnings on Devices, instead of leaving those names blank with no explanation.
- The Extension Attribute walkthrough now says when a collected file could not be read, instead of offering a shorter list as if nothing else had been collected.
- With Unmanaged devices left out, a day's run now records how many Macs the fleet held, and the Overview's agent coverage divides by that number. Before, it added today's unmanaged count to the day's total, so on a day whose total counted only managed Macs the share moved by a few Macs whenever the unmanaged count changed after the run. Days recorded before this update keep the old way.
- One more file-handling gap in config saving is closed; details follow once the fix is released.
- When a save keeps a copy of config.yaml that leaves out the webhook URL or the timestamp authority address (either can carry a token), the notice, and the note after disconnecting Jamf Protect or removing a connection, now says what to enter again after a restore. Before, it called the copy a copy of the file as it was.
- A config.yaml that is there but cannot be read (saved in another encoding, say) is now logged where Customize, Notifications, AI, the security policy and snapshot retention fall back to their defaults, naming the effect. Before, it read the same as no config.yaml. With a retention policy in such a file the run log says retention was skipped and nothing is removed.
- The HTML report's text in the accent colour (the title, the "Show N of M" links, the count-card numbers and the footer link) is drawn in a shade of it that reads at least 4.5:1 on the page and cards of each theme, and 7:1 with increased contrast on. In the dark theme the default blue was 1.9:1 to 2.6:1. The footer's integrity line is no longer faded, warning rows and Medium pills use a darker orange, the dark theme's severity pills use black text, and red text on the dark theme is lighter (it was 3.4:1 on the cards).
- The HTML report fits a 320-pixel-wide screen instead of scrolling sideways: the header buttons wrap under the title, the integrity hash in the footer breaks across lines, and each link in Needs attention is at least 24 pixels tall to tap.
- The HTML report's Security controls tiles say what their share is over: "on for 1 of 101 Macs" and "not reported: 100" sit under a 1.0% tile. The share is the same figure the workbook and summary show. A tile with a colour also says "On track", "Check" or "Needs action". A tile no Mac reported shows a dash with no colour and no "on for" line, only "not reported" and the count.
- The HTML report's header says "Macs: 3 (computers list)" and the Computers tile "from the security report" when the two sources count different numbers of Macs. The P0 sentence in Needs attention says how many Macs the gaps are on, and a table cell with no value shows a dash (a security table's Serial was blank).
- The HTML report's Security controls tile for a control that most Macs have not reported (SIP on 1 of 101 Macs, say) no longer says "On track" or turns green. It keeps its figure and "not reported: N", and a tile with failing or warning Macs among those that reported still shows its colour.
- The HTML report's Needs attention sentence about P0 security gaps says "in the security report" after its Mac count when the header's count comes from the computers list, as the header and the Computers tile already do.
- The HTML report names a source older than the cache age limit (a week by default). Its header gets an "Older data" line, and Security controls says the security report is from an earlier date, where "Data collected" showed only the newest source.
- The HTML report's "Skip to main content" link now moves focus to the main area, and "1 more row is in the workbook" and "Not enough history yet (1 snapshot)" read in the singular.
- The HTML report's Patching summary counts only the patch titles with a measured share, and says "no title measured" where none has one, instead of "0 titles behind · 0 under 50%". The patch queue's omitted reason says which titles it could judge.
- The HTML report's Mobile devices section counts devices no family names (an iPod touch, a model it does not know) as Other, in the headline and as a card, counted over the same devices as the total, so the cards add up to it.
- The HTML report's tables use tighter cell padding on a window under 700 px wide, so a six-column table fits its box.
- The Overview's "Since last collect" counts, Present's "What changed" step, the digest's changes line and the Devices banner behind a count now say when "Leave unmanaged devices out" placed a day's Macs by the computers list alone because that day has no readable device-compliance file, as the Fleet Drift tab already did, in the same words.
- A `config.yaml` that does not decode is now read as far as it goes in three more places: Present's saved fleet scope, the shared-workspace setting and the file-name prefix.
- Config settings read for a run budget, notification organization name, period reports and the mobile and agent backfills now fall back to their defaults with a log line naming what the default changes, instead of silently.
- Security Posture, Compliance Posture, Outreach, the Health Audit's mobile findings and the Scoring card now read the Unmanaged devices setting again when it is saved or a collect ends, where they kept the old note until you changed tabs.
- The note under a page header draws the open eye, not the crossed one, when it says no unmanaged devices were left out.
- Security Posture's note about figures that count every device now names the Actively Exploited Vulnerabilities card, and with every Mac left out it names only the Action Items it still shows. The exposure headline and the version chart's footnote count the Macs the version rows hold, not the fleet's total.
- Config > Scoring says when config.yaml or the collected data could not be read, instead of an empty list that looked normal, and leaves the factors read-only while config.yaml cannot be read, so a first edit cannot drop the baseline factor. The checked-in row reads "Checked in recently" then, not a rule nothing applied.
- The Extension Attribute walkthrough no longer says nothing was collected when a collected file could not be read: the empty list and each attribute's note say its values could not be read, a values file cut short is named, and the notice stays on screen after you adopt attributes.
- The Overview's agent coverage ignores a recorded whole-fleet count that does not add up on a day that counted every Mac, and where the number of Macs left out cannot be read it shows the share of the Macs that reported, with no fleet size.
- The Extension Attribute walkthrough shows the notice about a file it could not read as a warning above the list, reads a folder it was refused as unreadable instead of empty, and treats a file holding only an empty list as nothing collected. Config > Scoring factor rows say "Could not be read", not "No data yet", when config.yaml or the collected data could not be read.
- The Jamf School Overview says both Macs and mobile devices could not be counted when no School devices were read. The Protect match card no longer says every Mac was left out when a kept Mac had no serial number or UDID. Setting up a workspace whose config.yaml cannot be read says the file was left as it is, since the folders around it are still created.
- File names shown in Devices warnings and in the log no longer carry line breaks or other control characters.
- A day whose record holds a whole-fleet Mac count past the allowed range is no longer skipped by history, a same-day rebuild or a workspace merge; the count is ignored instead.
- Patch Compliance's Devices With Failures tile shows a dash and "Failure scan not run" when no failure scan was collected, as the Failures column beside it does, instead of 0 on a screen that looks clean. OS Updates counts a plan state in any case or spelling (`PlanCompleted`, `PLAN_COMPLETED`) the same way the plan state chart colours it: the Plans Completed tile no longer reads 0 for another spelling, the Failing Plans tile counts `PLAN_FAILED`, and a plan's pill follows the same reading (a canceled plan is a user action, so its pill is muted, not red). Both plan tiles show a dash and "Plan states not reported" when plans exist but their states were not. A file that does not report a plan total no longer reads as no plans: the Total Plans tile shows a dash, the screen is not called empty, and the exported plan chart names its source without a count. A share with no total to divide by (a plan state, an update status or a mobile device row) reads as a dash on screen and in the spoken label, not 0%. A failure scan file that is there but cannot be read says "Failure scan could not be read" on Patch Compliance and OS Updates, not that no scan was run.
- The Overview, Trends, the security score, the Scoring tab, the narrative and the School and shared-workspace checks now log a line naming what falls back to its default when `config.yaml` is there but does not load, instead of reading it as no config. The overdue digest, which went quiet when another part of the file had a mistake, now reads the `notify` block on its own, as a scheduled run's webhook already did.
- Config's Scoring tab no longer shows shares measured from a `config.yaml` that is a link leading out of the workspace, a dangling link or a hard link: it says the unmanaged Macs could not be counted, as for any file it cannot read.
- The HTML report's trend section reads the daily summaries from the folder the run wrote them to, so a workspace that sets `charts.historical_csv_dir` gets its history there instead of an empty or older `snapshots/summaries`. A summaries folder that is a link is not read: an HTML report's run log says so, a PDF export's run log does not, and the report's trend section reads as having no daily summaries.
- Opening Config, switching workspaces and the Config tab's Reload read the settings the app keeps from `config.yaml` (scoring, display, charts, products) without holding the window while a slow or synced folder answers; a switch during the read drops it, and a save during it is not undone by it. The Config tab's own file checks, saving and the sidebar's refresh still read on the window.
- A diagnostic bundle refused because the workspace folder is a link on shared storage now says so in the app's language, without the advice about disk space and permissions that does not apply to it.
- Present's check for a daily summary and the Trends last-run time no longer count a summaries folder that is a link. When `charts.historical_csv_dir` names a folder whose summaries are refused, they read the workspace's own `snapshots/summaries` instead.
- Source timing keeps a saved path from the API's own root, by product: a word in front of it that belongs to the server's path (another product's root, or a path long enough to push the API out of view) is dropped with the rest, and a call with no root of its own is stored as `{id}` (a Security Cloud call is kept from its version).
- Source timing stores `{id}` for everything after an empty part of a path, and keeps the `JSSResource` root when the profile's own address holds it.
- Source timing stores `{id}` for a word that follows a value written like an API root word (a group named `api`), where the saved path could otherwise keep a name.
- A Mac or School device scan, the patch release dates and the patch title-by-title snapshot that cannot be written now record why (the snapshot could not be written, and the run log of the Mac that collected it has the reason, so another Mac on a shared workspace does not blame itself), as other sources do, and the out-of-date banner names that reason when every failing source has it; a title-by-title snapshot that cannot be written shows as a failed run instead of nothing.
- When the reason for a failed collect cannot be saved, the reason from an earlier failure no longer stays next to the newer one; the source shows no reason until a later failure saves one.
- The first scheduled run of a Jamf School login that has no config file yet asks jamf-cli again when its first answer fails, instead of treating the login as Jamf Pro and failing that run; when jamf-cli gives no answer twice, the app's log in Console says the product could not be told.
- The connection check on Data Sources shows a jamf-cli launch failure, and its own fixed messages (invalid profile name, output it could not read, check failed), in the app's language; what jamf-cli itself prints stays as it printed it.
- The HTML report no longer says "No Mac has a gap" for a security control most Macs did not report, or "Nothing needs attention" when that is the only reason nothing is listed; both sentences name the control and say a gap there cannot be ruled out.
- The Overview's device map and platform bar count iPads, iPhones and Apple TVs from the model in the older flat mobile device list, as the HTML report already did, instead of counting every device in it as Other; a device whose inventory names no model is also judged against the OS feed of the model in its list row.
- A log line or diagnostic bundle entry that quotes a system error (a missing file, a refused write, a network failure) now ends with the error's domain and code, for example `(NSCocoaErrorDomain 4)`, because the system words the sentence in the Mac's language and the code reads the same in every language; the app's update check also logs its failures in English.
- Connecting a Protect or Security Cloud profile to an older workspace file whose jamf-cli profile cannot be read no longer guesses the Platform slot into the new profiles block: the app says jamf-cli could not read the profile and leaves config.yaml as it was. Connecting a Platform profile asks nothing of jamf-cli and is never held up by it.
- A config.yaml that appears while a workspace is set up is left alone, and the run log now says so in words that fit every case. A refused workspace link is named by its folder in the run log, not its path.
- A link planted at a workspace, run-log, change-log or merged-workspaces folder name after the app checked it is refused instead of followed when the folder is made owner-only. A folder the app cannot open is logged and the workspace is still set up.
- Changing the automation setting no longer sends the "Automation is off" card while the background item is still being registered, when it read as off before Login Items had answered and used up that day's card. The setting is applied with one check instead of two, so the banner and the schedule rows are dated when the change finishes.
- A Mac whose automation setting has just been written, or that has just launched, no longer sends a false "Automation is off" alert before its background item is registered. The first health check that finds the item unregistered now registers it and reports it only if it is still off. An item turned off in Login Items is reported at once and is never registered over, by a check or by applying the setting.
- Turning automation off while the app is still registering its background item no longer leaves the item registered: the registration reads the setting when it runs, not when it was queued. Applying the setting no longer waits on a registration that does not answer. After a minute it carries on and reports the item, and a later change to the setting runs once the registration answers.
- A health check that registers the background item now reads the data freshness before it returns, so the foreground and 30-minute re-collect work from current results, and the check after the registration takes a fresh clock. An overdue-run digest is no longer held back while the item is being registered; only the "Automation is off" card is.
- An "Automation is off" alert is no longer kept back for the day by an overdue-run digest sent earlier, and the digest is no longer kept back by that alert. Each goes out once a day.
- A slow import of old schedules at launch no longer shortens how long an "Automation is off" alert waits for the background item to register, so the alert is not sent while the registration is still under way.
- A health check that a newer one replaced now also reads the data freshness before it returns, so the foreground and 30-minute re-collect do not work from out-of-date results.
- A `jamf-reports` command no longer waits indefinitely on a background item that does not answer: it warns after 20 seconds and carries on with the command. This now covers the `ticker:` line `schedules list` prints too.
- Applying the automation setting, and the launch that applies it, no longer hang when Login Items does not answer the app's check of the background item. The check stops waiting after 20 seconds, leaves the automation banner and schedule rows as they were, and is tried again at the next check.
- Finishing setup no longer says to allow Junco under Login Items while the registration it started is still running; the automation banner reports where it ends.
- A `schedules.json` that cannot be read (a permission, a size over 4 MB, a folder where the file should be) is no longer taken for "no schedules". The background item stays as it is instead of being unregistered, saving, removing or importing a schedule leaves the file as it was, a Run now request is kept, a workspace merge says why it cannot plan, and `schedules list`, `remove` and `run` stop with the reason. A file that is not valid schedule data is still moved aside the next time a schedule is saved.
- A `schedules.json` that cannot be read (a permission, a size over 4 MB, a folder where the file should be) is no longer taken for "no schedules". The background item stays as it is instead of being unregistered, saving, removing or importing a schedule leaves the file as it was, a Run now request is kept, a workspace merge says why it cannot plan, and `schedules list`, `remove` and `run` stop with the reason. A file that is not valid schedule data is still moved aside the next time a schedule is saved. While the file stays unreadable (or the lock file cannot be written), each workspace's Run History gets one failed Background item record per day, not one per wake; the other wakes only log.
- A `schedules.json` that cannot be read (a permission, a size over 4 MB, a folder where the file should be) is no longer taken for "no schedules". The background item stays as it is instead of being unregistered, saving, removing or importing a schedule leaves the file as it was, a Run now request is kept and ends with a failure, not exit 0, since nothing ran, a workspace merge says why it cannot plan, and `schedules list`, `remove` and `run` stop with the reason. A file that is not valid schedule data is still moved aside the next time a schedule is saved. While the file stays unreadable (or the lock file cannot be written), each workspace's Run History gets one failed Background item record per day, not one per wake; the other wakes only log.
- A `schedules.json` that cannot be read (a permission, a size over 4 MB, a folder where the file should be) is no longer taken for "no schedules". The background item stays as it is instead of being unregistered, saving, removing or importing a schedule leaves the file as it was, a Run now request is kept and ends with a failure, not exit 0, since nothing ran, a workspace merge says why it cannot plan, and `schedules list`, `remove` and `run` stop with the reason. A file that is not valid schedule data is still moved aside the next time a schedule is saved. A banner on every screen says when the file cannot be read; the collecting line, the Getting started checklist, the device history note and the overdue digest log say so instead of reporting no schedule, and a Jamf Pro backup held because the earlier backups are unknown says why. While the file stays unreadable (or the lock file cannot be written), each workspace's Run History gets one failed Background item record per day, not one per wake; the other wakes only log.
- A `schedules.json` that cannot be read (a permission, a size over 4 MB, a folder where the file should be) is no longer taken for "no schedules". The background item stays as it is instead of being unregistered, saving, removing or importing a schedule leaves the file as it was, a Run now request is kept and ends with a failure, not exit 0, since nothing ran, a workspace merge says why it cannot plan, and `schedules list`, `remove` and `run` stop with the reason. A file that is not valid schedule data is still moved aside the next time a schedule is saved. A banner on every screen says when the file cannot be read; the collecting line leaves out its schedule claim but still shows data never collected or out of date, and the Getting started checklist, the device history note and the overdue digest log say so instead of reporting no schedule, and a Jamf Pro backup held because the earlier backups are unknown says why. While the file stays unreadable (or the lock file cannot be written), each workspace's Run History gets one failed Background item record per day, not one per wake; the other wakes only log.
- The spoken summary of the macOS version, compliance band and extension attribute charts says "1 device" for a count of one, not "1 devices", and each language uses its own plural.
- The Security coverage row no longer says a link opens the devices whose own flag says unmanaged when that list is empty and no link is drawn.
- The Security coverage row's Unmanaged left out figure links to Devices whenever its list holds Macs, including when nothing is left out and a kept Mac's own flag says unmanaged.
- A Mac row that carries both a top-level ID and a general ID is placed by the same ID in the Unmanaged keys and in Devices; the top-level one is read first, as the dates already did.
- A scheduled run that cannot write its run log (the account cannot open the workspace's logs folder) now raises a Needs attention item, "This run could not write its run log", where it left no Run History entry and no trace. The next run that records clears it.
- The HTML report's "Older data" line now judges the mobile devices list by the date in its file name, as it does every other source. A copy re-saved by a sync no longer hides an old list or flags a recent one.
- The freshness chips on the Patch, Policy, Update, Compliance and Extension Attribute screens, the cache ages on Data Sources and the background refresh's stale check now date a snapshot by the day in its file name, as the HTML report does. A sync that re-saved an old file no longer makes it look new.
- A workspace folder that is a link sitting in shared or synced storage no longer has its run record and attention list written, or its folder permissions changed, by a run.
- With `jamf_cli.max_cache_age_hours` set to 0 or below (keep cache forever), the Server health and Deployment health sections no longer say a snapshot is "no longer measured" for its age; the HTML report and the stale recount already kept cache forever.
- A report written without some of its sheets (a School sheet that cannot read its data, for example) no longer reads as a clean run in the app. Generate All lists the workbook as written and says sheets are missing, the Overview and Trends toasts say so in amber, and onboarding keeps its Skip & finish button on a first report that is not whole instead of finishing setup. The report is still written, reloaded and retained as before; the app now reads exit 7, the code the command line already ends such a run with.
- A day's Macs in the Change Log are now the ones its devices file lists. A Mac only the compliance list names is no longer counted as one of them, so a day whose devices file holds no Macs is marked as a large departure and return like any other partial collect, and a day with a few extra compliance-only Macs no longer fails to compare with the days around it.
- A snapshot from an older version of the app, whose file name writes the date with dashes (`computers_2026-12-01T120000.json`), is now read as the baseline the Mac changes are compared with. Before, the baseline had no date recorded, so the Mac part of the daily summary could be dropped when unmanaged devices are left out and no compliance file is there, and a too-large version of such a snapshot was named after its folder in the log.
- When a workspace on a local disk has a `config.yaml` that cannot be read, the Backups screen, Config Doctor and the run log now say the workspace is treated as shared until the file reads, as the app does, instead of calling it a shared workspace, and Config Doctor no longer asks you to move Jamf Pro backups off a shared folder for it.
- A shared workspace whose `config.yaml` stops naming a Jamf product no longer shows a product change in Config Doctor: this Mac keeps the product it pinned, so a Confirm can no longer empty it and let the next product a peer names pass as a first sight.
- A `thresholds.stale_device_days` above 3650 (ten years) is read as 3650 by every screen and report, and Config Doctor names it and the value the app uses; a negative value works as it did, down to -3650.
- A Notifications save that was refused (another Mac changed the settings since the card read them) keeps its message when the card reloads for another workspace or you leave the screen, and shows it for the workspace it was made for, until a later save for that workspace goes through.
- On Customize, the message from a save that landed only in part now shows only for the workspace it was made for, and a reload after another Mac changed the file no longer drops the note about the part that was saved.
- When `config.yaml` cannot be read, after a partly saved Customize Apply or when the Config screen or another Mac's change reloads it, percentages on the screens keep the format they showed for that workspace instead of switching to one decimal, and Customize's percentage setting shows that format. A different workspace whose file cannot be read still starts at one decimal.
- Every HTML report section left out because its newest saved snapshot was refused (a folder where the file should be, a link, a file that could not be read, or one over the size limit) now says so in the report's list of what it left out, with the same sentence the run log carries, instead of "no snapshot" or a count of nothing. That covers the security, compliance, patch, policy, profile, app, catalog, intervention, purchase, building and department sections. Needs attention no longer says "Nothing needs attention" when a snapshot was not read: it says what was left out. The patch release dates and the mobile update-error scan are named the same way when refused, the Unused Packages and Unused Scripts tabs of the cleanup analysis say their list was not read instead of showing none, and the Security controls block says so when its tiles have no security report behind them.
- The report's Mac count history no longer adds a point of zero Macs when a run read no version counts (a security report that is missing or was refused), and it leaves out zero points an earlier run wrote, so the chart no longer shows the fleet gone for a day.
- A PDF report's run log now lists the snapshots it was refused, as the HTML report's and the workbook's do.
- The HTML report now says a patch or update failure scan could not be read when its folder is a link or a plain file, as the workbook does, instead of listing no failures.
- The patch release dates and the mobile update-error scan are read from the newest saved file, including a link planted at the newest name, which is now named as not read instead of an older file standing in for it; the update scan also takes the newest file across its spellings, as the workbook does.
- The note a finished workspace merge shows for backup folders an earlier version of the app planned no longer counts a folder as left in the moved folder when it is gone from there: those are listed apart, folders that could not be checked are counted instead of hiding the note, and the log no longer says this workspace holds a folder where a file or a link that leads nowhere sits at that name.
- A Scoring weight with more than six digits (such as 0.1234567) is written and shown with every digit, so the next save of the card is no longer refused as a change on disk, and the score basis tells two such weights apart.
- A Scoring weight with more than six digits (such as 0.1234567) is written to config.yaml with every digit, so the next save of the card is no longer refused as a change on disk.
- A card's second save in a row is no longer refused as a change on disk after the first one rewrote a value or key it could not keep as typed (a line break in a value, a key that needs quotes).
- On a workspace shared with other Macs, Send test notification posts only to the webhook this Mac has confirmed or one you type in the card, as the scheduled messages do. A webhook another Mac wrote into `config.yaml` waits for a Confirm in Config Doctor, and the card says why nothing was sent.
- A Jamf Protect-only workspace this Mac set up stays in the workspace list when another Mac changes its `config.yaml` to one the app refuses (another Jamf Pro login, both Jamf Pro and Jamf School) or cannot read. Before, it dropped out of the list. A run of it is held or refused as before.
- The question shown when you choose a synced folder for a workspace, and Config Doctor's note that everyone with folder access can read raw fleet data, now name the folder in your language (such as "a cloud-sync folder"). Before, that part stayed in English.
- The record this Mac keeps of a shared workspace's confirmed settings is now saved so that only you can read it from its first byte, and two looks at a new workspace at the same time no longer write over each other's first record. Stop treating this workspace as shared removes only the record you were shown; if it changed since, it stays and the app says so.
- A PDF export that ran past its time limit could crash the app a little later: the print finished after the export had already given up and reported back to something that was gone. The export still fails with a timeout, the late finish is now handled, the temporary print file is removed whenever the print ends, and a file that cannot be removed is logged.
- A Jamf Pro computers snapshot that holds `null` instead of a list is no longer read as a fleet of no Macs. jamf-cli prints `[]` when there are no Macs, so `null` means the file is damaged. The Device Security State sheet fails with that reason and the run ends partial, Management Health and Fleet Drift are skipped with a warning, and the Devices tab, the change log, the security score, the site-limited login check, the HTML report's enrollment check and the inventory CSV treat the file as unreadable instead of showing zero Macs. The same goes for a `duplicate-serials` snapshot.
- A report whose only tabs are Patch Failures and Update Failures is now written when one of the scans cannot be read: the tab says so and the run ends partial. Before, nothing counted as written, so the run stopped with "no cached data" and kept no workbook.
- The HTML report now says a patch or update failure scan could not be read when its folder is a link, a plain file or cannot be listed, as the workbook does, and when an update scan is not in the shape the OS Updates screen reads (no `total`, a failure list of the wrong type, an empty list or flat rows with no envelope). Before, it listed no failures for those.
- Group analysis now stops its jamf-cli call after the collect time limit, as the Health Audit does. It asks the Mac to stay awake while it runs, so a hung call used to keep the Mac awake until the app quit.
- Patch Compliance and OS Updates now say when their status summary could not be read ("Status summary could not be read"): a folder that is a link, a plain file or cannot be listed, a newest file that is a link, or a file that does not read or decode. They already did this for the failure scan. Before, an older summary stood in for it or the screen read as never collected. OS Updates says it beside the tiles a failure scan fills in, and no longer dates the summary's chip from that scan. Patch Compliance also says an unreadable failure scan when no summary exists, and a kind that could not be read no longer shows a red "never" chip beside that note.
- Patch Compliance and OS Updates now say so in the empty card when their status summary could not be read ("Patch status could not be read", "Update status could not be read"), where they said "No patch data yet" or "No update status data yet", and OS Updates said Jamf Pro reports no managed software updates when a failure scan with no totals stood in.
- A tab or report section built from a snapshot that is there but cannot be decoded (Patch Compliance, Update Status, EA Coverage, and the patch and update figures on the Executive Summary and Cover) now says the snapshot was not read, in the run log and in the report's list of what it left out, where it said no snapshot was found. Patch Compliance and OS Updates also say their status could not be read, rather than "No patch data yet", when the data folder set in the configuration is refused. On the OS Currency sheet the macOS rows show a dash, not 0 Macs on the latest release, when the security report cannot be read.
- When `schedules.json` cannot be read, the Schedules screen no longer says "0 schedules", "All · 0" or "No schedules enabled", and the sidebar shows no schedule count: the header says the hand-built schedules are not listed, the profile pills carry no count, and Next up says the list is not listed. The managed schedules still list.
- With automation set up by a policy and the background item off, a `schedules.json` that cannot be read no longer hides that: the banner's "schedules.json could not be read" now also says Junco is not allowed to run in the background.
- A Mac the managed automation covers no longer reads as unknown on the collecting line when only the hand-built schedule list cannot be read.
- The daily heartbeat card says "Background item ran; hand-built schedules did not (schedules.json cannot be read)" on a wake that could not read `schedules.json`, instead of "Background item ran".
- Saving a schedule list too large for the app to read back is refused with a message, instead of writing a file that every later read calls unreadable.
- The sentence for a run stopped by a `config.yaml` that cannot be read no longer says the run stopped before it began, and the one for a refused folder no longer says nothing was written or blames `output.output_dir`: it says a folder the run uses was refused, and to check the workspace folder and the folders set in `config.yaml`.
- A skipped daily catch-up no longer counts a day as recorded because an earlier day's status file is still there; it waits for the record's own line to be written.
- Adding, turning on or off, or removing a schedule while `schedules.json` is not valid data now tells you: the file is kept as `schedules.json.broken-<stamp>` and a new list is started, and the command prints that as a warning and the Schedules screen shows it in an alert. The one-time import of schedules from before 2.8 names the copy in `legacy-cleanup.log`. Before, the file was moved aside without a word.
- A save of the schedule list that cannot finish no longer takes the old list with it. When `schedules.json` is not valid data, a save now copies it to `schedules.json.broken-<stamp>` and replaces the file, instead of moving it first, so a save that fails (a full disk, a list over 4 MB) leaves the old file where it was, the background item stays registered, and no copy is left behind. A list that is too large is refused before anything is copied, and a copy that cannot be made refuses the save and says so.
- The Schedules screen's "Schedule list replaced" alert shows once the New schedule sheet has closed, not while it is closing. `jamf-reports schedules add` and `remove` stop with the error when a save fails: the app's own errors in English, a system error with its domain and code.
- The Run History record for a background item that cannot write its lock file or its state file names the file or the error's code and no folder of this Mac's.
- A scheduled snapshot-only run and `jamf-reports collect` now check the alert rules on the summary they wrote, or rewrote with their own environment fields, even when a later write failed, as the scheduled full run does. Only a run that wrote no summary of its own holds the rules, and says so in the run log. The success card still waits for a clean write.
- An oversized file from an earlier day no longer makes a report, a chart or a history screen say that the newest data was refused. The run log names the skipped day's file, and a kind shows as refused only when its newest file is the oversized one.
- A snapshot folder that is a link, a plain file, or cannot be listed is now named as not read in the report, the run log and Needs attention, and an older file beside it, or another spelling's file, no longer stands in for it.
- A refused packages, scripts, buildings or departments list is now said to be unread, where the report said there was nothing to clean up or that every Mac was unassigned.
- A newest snapshot that is cut off or is not a list of rows is now named as not read in the report, its Needs attention line and the run log, where it read as no data. The same goes for the merged patch release dates.
- A snapshot saved with an upper-case extension (`computers_20261201T060000.JSON`) is read by every report, chart and screen like any other snapshot, not skipped as if nothing was collected.
- The stale-device history no longer reuses a measurement taken from a different file that has the same name and size, such as a copy that replaced one in another folder; it measures the file that is there.
- The enrollment check now judges the device list against the day of the Mac inventory the screen or report actually read, so a newer inventory file that arrives while a report is being built can no longer make older rows look current. A Mac inventory that could not be read (too large, or in an unusable folder) is now reported as unread: the check no longer lists Macs as assigned but never enrolled, or says nothing was collected, and the Computers filter for Macs with no prestage says it cannot tell instead of listing none.
- A shared workspace whose first look this Mac could not save (the Mac's own settings folder is not writable or is full) no longer runs on a pin it did not keep. Config Doctor lists the settings a shared file could redirect (where files go, which webhook is used, what is backed up or collected) as "(pin not saved)" and they stay at their safe values, as for a pin that cannot be read, until a pin can be saved; Confirm tries the write again, and only for the values it showed. Before, the run went on and only the log said so, so the next run pinned afresh and a change made in between was never seen as a change.
- A workspace whose `config.yaml` cannot be read keeps its own last format even when another workspace whose file cannot be read was shown in between, and Customize's percentage setting shows that workspace's format, not the one of the workspace you just left.
- A failed save or action on the Security Policy, Score factors, Backups, Profiles not in an environment and Jamf Protect cards, and the note a Protect disconnect leaves, now shows only for the workspace it was made for. Before, it stayed on the card after you switched to another workspace.
- A backup run, diff or delete that ends after you switched workspaces reports its failure for the workspace it was started in, and the Backups log card describes only the run started for the workspace on screen. The export errors on Reports and Devices no longer follow you to another workspace, and a Jamf Protect connect or disconnect clears the earlier note. Customize shows a workspace's percentage format as soon as you switch to it.
- The Add sheet and Config Doctor treat a Jamf Protect-only workspace this Mac set up the way the workspace list does: after another Mac changes its `config.yaml`, the sheet no longer offers its login again as one to add, and Config Doctor no longer says the app stops listing a login it still lists.
- A file the app keeps aside after a failed install now has a thousand names to choose from, not ten, so a run of failures in the same second can no longer leave one under a name the daily clean-up removes.
- Stop treating a workspace as shared no longer lets the workspace read as having no pin while the stop runs. If this Mac's pin cannot be put back afterwards, every value stays held until you Confirm in Config Doctor, and the message now says so in the app's language.
- Send test notification no longer posts to the old address when the URL you just typed could not be saved (for example because another Mac changed the notification settings); it stops and says so instead of reporting Delivered.
- Moving half-copied backups into the merged folder is now refused, with a sentence saying why, when the workspaces folder is a link into shared storage or the workspace folder is a link inside a shared folder; nothing is created or changed first.
- Config Doctor lists a half-copied backup folder it could not read through to the end only after it has sat unchanged for a day instead of an hour, so a folder a merge on another Mac may still be writing is not offered for moving.
- A file the app keeps aside after a failed install now stops looking for a free name at the first error that is not a taken name, so a folder that cannot be written no longer costs a thousand attempts. When no name is free, the log says the file stays under its staging name, which the daily clean-up removes.
- Stop treating a workspace as shared no longer deletes this Mac's pin when the stop cannot finish: a marker that cannot be removed, or a pin that was changed or made unreadable meanwhile, puts the pin back (or keeps it under another name and says so), instead of leaving it for the daily clean-up.
- Send test notification also stops when an earlier save of the notification settings was refused and the form still holds the unsaved value, instead of posting to it and reporting Delivered.
- A workbook built from a Jamf Pro computers snapshot that holds `null` now ends partial and names the file under every template, not only the ones with a Device Security State tab. The Asset and Executive reports used to finish clean while the figures that read that file went unknown without a line of their own.
- A workbook built from a Jamf Pro computers snapshot that was read and does not give a list of Macs (cut off part way through, not JSON, or not a list of records) now ends partial under every template too, with `[fail] Computers snapshot: The newest computers snapshot could not be read as a list`, as it does for `null`. Before, a template with no tab that reads the file (Asset, Executive) finished clean on it, and the Device Security State tab showed the file parser's own message. A snapshot the reader refuses (a link, past the size limit, a folder) keeps its own log line and is unchanged, and so is a workspace with no computers snapshot; the line for a `null` snapshot no longer calls it an unexpected error.
- The check for a login limited to some sites no longer replaces its saved verdict, or clears its Needs attention line, when a list it compares could not be read (cut off, or `null` where a list should be). It leaves both as they were and logs which list it could not read; a computers list that is `[]` still counts as a login that sees no Macs.
- When a Jamf Pro computers snapshot cannot be read and the enrollment list was collected, the run log now says Management Health holds the enrollment safety net only, with no Mac figures, instead of saying the sheet was skipped.
- A report that leaves out a snapshot it could not read, because the newest file is a link, a folder or fails to read (not only one over the size limit), now opens a Needs attention item naming the data, as a too-large snapshot already did. The item clears on the next workbook run that finds none.
- The HTML report now reads a computers snapshot that holds `null`, is cut off or is not a list as a file it could not read, as the workbook already did. Its Mac sections say the file was not read instead of saying no computers snapshot was collected, the run ends partial, the run log carries a `[warn]`, and Needs attention names it. The workbook run records the same damaged file, so neither run clears the item the other raised. An empty list `[]` still means no Macs.
- A workbook run now warns, and Needs attention names it, when data that only the Charts tab reads is too large or cannot be read. Before, its chart was left out with nothing in the run log.
- Stale Devices and the Overview's Recent Activity now say the computers snapshot could not be read when it holds `null` or is damaged, in place of "No computer inventory yet", which sent you to collect again for a file a collect had already written.
- With a stale basis that counts the inventory or contact date, a day's summary no longer stores a stale count taken from the check-in date alone when the computers snapshot holds `null`, is cut off or is a file the app refuses to read. The day has no stale figure, Historical Trends shows a gap, and the run log says why in one warning. A day with no computers snapshot at all still counts the check-in alone.
- With a computers snapshot the app cannot read, the Management card now says so even when a compliance report supplies the Macs, the HTML report's Devices headline no longer shows "0 Macs idle" for a day with no stale count, and the device scan's log line says the snapshot could not be read instead of that none was collected.
- When this Mac cannot read its record of the shared settings it accepted, a scheduled run now says so once, in plain words, and Needs attention lists it, instead of one "changed" line for each setting. Every shared setting still uses its safe value except which Jamf product the workspace uses, which follows config.yaml, and the item clears when the record reads again.
- Confirming one setting in Config Doctor no longer also accepts another setting this Mac had no record of yet, at a value the list did not show. The other setting is recorded when the app next looks at the workspace, and is listed first when it needs your answer.
- While this Mac cannot save its first record of a shared workspace's settings, every part of the app now holds the same safe values, not only the run that tried to save it: the reports folder, logo, history file, Jamf product and Jamf Protect login no longer follow the shared file in the meantime, and a source turned off in config.yaml stays off. When the record can be saved in the same session, it is the one from the first look, so a change another Mac made in between is listed in Config Doctor.
- In a shared workspace with only Jamf Protect, a scheduled run that cannot start because this Mac cannot read its record of the accepted settings now says so in its log and lists it in Needs attention. It no longer says that the Protect setting changed, and it no longer tells you to take the workspace off the schedule while its Protect login waits for your answer in Config Doctor.
- A workspace this Mac accepted as Jamf Protect only stays one while its Protect login waits for your answer: the app no longer shows Jamf Pro screens for it.
- When another part of the app saves this Mac's record of accepted settings while Stop treating as shared is under way, the newer record now stays and the older one is kept beside it. Before, the older one could replace it.
- The Needs attention item about an unreadable settings record now clears when the record is gone, and `jamf-reports generate` and `html` list it too.
- Stopping the shared-settings hold twice at once on one Mac no longer leaves the workspace held.
- Stop treating a workspace as shared no longer deletes a record that a scheduled run or another copy of the app saved in the same moment: that record stays, and you are asked to check again. A record that cannot be put back is kept under a name the daily clean-up never removes.
- Send test notification also stops, and says why, when an earlier save was refused because another Mac changed the notification settings and the card has since reloaded them. Before, the next press posted to the reloaded address and said Delivered.
- The result of a test notification and of a diagnostic bundle stays with the workspace it was made for, instead of showing on another one you switched to while it ran.
- In demo mode, a demo workspace with the same name as one of yours no longer shows percentages with your workspace's number of decimals.
- The message for a command that timed out no longer says "the next run tries again": a run a person started is not run again, and a scheduled collect backs off after two timeouts in a row. It also no longer says jamf-cli "was stopped", since jamf-cli may have ended the wait itself; a source whose failure jamf-cli explained says that jamf-cli gave up waiting for the server.
- A run that failed because jamf-cli is not installed no longer says "nothing was collected", which a backup never does, and one that failed on config.yaml says the file could not be loaded, since a file that was read but is not valid YAML gives the same failure.
- A refresh that waited for another run now says that the run has ended or is still working, not that it stopped for the refresh or is on one source, which the app does not know. Config Doctor says when another Mac's expired claim was last written instead of when its run started, no longer says a removal of account names "did not finish" when another Mac finished it, and the log names when a pre-2.8 leftover that could not be removed is really tried again.
- The message for a run that ended because a folder or file could not be made or moved now says so and names a full disk as one cause, where it said only that a folder was refused.
- A failed write of the background item's state file now puts the error's domain and code in the system log, where Console shows them; the error's own words stay private there.
- Spanish and Italian read better in a few places: the Backups and Config Doctor sentences about a shared folder say "está en un volumen de red" where they said "es en un volumen de red", the note under a score that counts a single Mac says "1 Mac, el único que sí se evaluó" or "1 Mac, l’unico valutato" in place of a word-for-word "the 1 that was", and a few Italian lines no longer say "own" of the wrong thing.
- More Italian hints that added a pronoun to a command ("mostralo", "Aggiungilo", "inseriscilo") and a few Spanish notices that spoke to you informally ("Quítalo", "actívalo", "Aprueba") now use the impersonal Italian and formal Spanish of the rest of the app.
- A report that says its audit or a failure scan could not be read now ends the run partial whichever template built it. The audit snapshot and the patch and update failure scans are named in the Needs attention list of every built-in template, but a template without the audit evidence or recent failures section (Executive, for one) said so and still ended with exit 0.
- The HTML report, the PDF and the audit tab no longer call an audit unreadable because of another entry beside the one they read: a stray link or file at the old `audit-findings` name beside a good audit, or a folder named like a snapshot that is older than a valid flat `audit_<date>.json`. A newest entry that cannot be read still wins, a link or plain file where the current `audit` folder should be still marks the audit unread, and a folder with nothing else to read is still said to be unreadable.
- A stray link or plain file at an old folder name of a snapshot (`computers-list`, `patch_status`, `audit-findings`) no longer makes every report and screen say that the data could not be read, when the folder the app collects into has a snapshot. The log names the stray entry once. A link or plain file where the current folder belongs still says the data was not read, and an older folder's file is not shown in its place.
- The Devices list reads the same Mac list as the reports. When the newest file is a link, or a link or plain file sits where the `computers` folder belongs, the list says the inventory could not be read, where it showed the Macs of an older file. The Jamf School workbook's tabs say the same of a School folder that is a link or a plain file, where they said no snapshot was found.
- The workbook's Management Health tab and the daily summary now count a Mac's last check-in as the HTML report does when the Mac's check-in comes from the compliance report: a Mac last seen 40 days ago in the computer list and 3 days ago in the compliance report, with a profile expiring in 60 days, is under "still checking in" in both, not "also stale" in the workbook.
- A report written without a source it could not read now says so in its own words. The Generate sheet names the source ("The audit snapshot could not be read, so the report was written without it.") where it said that some sheets could not be built, and the success card a `jamf-reports html` run posts lists "Sources not read" where it said "Sheets failed" with a count of sources. An HTML report has no sheets. That run's record also stores no failed sheets for it.
- When Config's reset to the default file cannot write the default, your old `config.yaml` goes back to its place, and the message says so. Before, the workspace was left with no `config.yaml` and the old file under another name. When another Mac put a `config.yaml` there first, the reset keeps it and says so, where it said the default was restored.
- A list of Jamf Platform API connections (`connections.json`) that cannot be read is no longer moved away when a screen reads it. The Connection card in Data Sources says the list could not be read, where it said the profile was in no connection. Starting a connection keeps a copy of the old list first; when no copy can be made, nothing is changed and the message says so. Add environments registers nothing while the list cannot be read, and updating credentials leaves the list as it is. A link whose file is missing counts as a list that cannot be read, for `schedules.json` too. Start over in setup, and adding an environment, now say when a connection record could not be changed because the list could not be read. A diagnostic bundle notes that some IDs and server names may then not be hidden.
- A date written with a two-digit year, such as "13/01/26" or "13-Jan-26", is no longer read as the year 13 or 26. No century is guessed; write four-digit years. In the workbook's custom date fields a numeric one keeps the text as typed, leaves "Days Until" and "Status" blank and is counted in the run log per field; one with a month name shows "Unknown".
- The HTML report says when no Protect alerts snapshot was collected, instead of that the snapshot holds no alerts.
- Source timing shows the slowest response as "at least" the part it knows when it cannot tell which call waited, instead of a shorter time.
- Three texts now match what the app does: Jamf School's first run collects before it generates,
  skipping it points to Report History › Generated, and the AI summary goes into the Jamf Pro
  workbook and HTML report, not the PDF.
- When every sheet of a report fails, the run now names the sheets ("No sheet of this report could be written: Inventory Summary. The run log says why.") in the run log, on the failure card and on every screen that builds a report, where it could tell you to collect first or give only the exit code. No workbook is saved and the run ends with exit 1, so the last report stays the newest. The Jamf School report follows the same rule.
- Config Doctor no longer says "0 left" for a removal of account names that was stopped before it reached a file. The message for a timeout says what to check before you try again, and a refresh that gives up waiting for another run points you to Run History.
- The copy kept of a `schedules.json` or `connections.json` that is not valid data is now named `<file>.broken-<date>-<time>-<id>`. The id gives each copy a name of its own, so two saves in the same second on a network volume cannot take each other's copy.
- A saved device compliance or other list in the `{"results": [...]}` form no longer raises "Not read, so left out of reports" in Needs attention: the workbook's tabs read it, as the HTML report already did.
- OS Updates shows the failing plans and devices of a scan whose totals are zero. When the status summary could not be read, they were hidden behind the card that says so.
- With `html.with_workbook` on, a run whose HTML report was written without a source it could not read now ends partial and names the source, as `jamf-reports html` does: exit 7, on the Generate sheet, in Run History and on the success card. It ended as a success when the workbook itself was whole.
- When the background item's own record of when each schedule last ran is damaged, the app now keeps a copy of it and says so once a day in Run History. As before, every schedule that collects then runs once more at the next wake, weekly and monthly ones too.
- The app no longer saves a connections list, change log month, workspace merge plan or config.yaml that is larger than it can read back. The save is refused, says so, and leaves the old file as it was.
- A run that sent cards for several hundred expiring credentials at once could leave a record of them too large to read back, so all of them, and any sent before, went out again. The record now keeps the newest 200.
- When restoring the default config fails on a network share that cannot refuse to replace a file, your old config.yaml stays where it was moved and the message names it. Putting it back there could have replaced a config.yaml another Mac had just written.
- The app is more careful about names in text it stores or hands on.
- The HTML report now names a server health, Mac section or patch title file that is dated too far ahead to trust, instead of leaving it out without a word.
- When the newest daily summary cannot be read, the HTML report now says so and counts from the current snapshots, instead of stating an older day's stale and P0 figures or saying no collect had written a summary.
- A SOFA feed cache that cannot be read is now named in the HTML report, instead of being reported as not cached.
- The mSCP Compliance screen no longer counts compliance bands from a cut-off `ea-results` file; it says the results cannot be read.
- The Extension Attributes screen no longer gives coverage figures from a cut-off `ea-results` file; it says the file is damaged.
- Risk scores no longer read the security agent from an `ea-results` file that is cut off or cannot be read, and the device lists say they leave it out.
- The Overview failing rules and security agent cards no longer count from an `ea-results` file that is cut off or cannot be read; they say it could not be read.
- The shared parts of the app are easier to use with VoiceOver, a keyboard or low vision. Warnings and errors stay until you dismiss them and are read out, as are copying, saving, a change in refresh status and a failed read. Text fields are named by their labels, switches are read as switches, a missing figure as "Not available", and the freshness chips, the daily summary chip and the jamf-cli chip open their details with a click or the keyboard. Field edges, the selected tab, the selected sidebar row and several small labels have more contrast.
- Settings no longer offers the AI summary switch on a Jamf School or Protect-only workspace, whose reports have no summary section, and the note under the switch names the templates that carry the summary.
- A cached SOFA feed that cannot give the Security Score its macOS or XProtect currency figure is now named by a report run, in place of a score rescaled without a word.
- A file error in text the app shares or hands on now shows its code, not the sentence macOS wrote. The app and its own logs still show the sentence.
- VoiceOver now reads the results and failures that appear on a screen, such as a saved or tested connection, a generated or exported report, a setup or sign-in error, and data that could not be read. The Backups label field has a clearer edge, the automation time field has a spoken name, and the reminder that a server address must use https:// is translated.
- A notice at the bottom of the window no longer stays over another workspace's screens after you switch workspaces or turn demo mode on. A warning or error waiting to be dismissed is no longer replaced by a success message, which is still read out; a message saying why a click did nothing covers it and gives it back. The notice that some names may not be hidden is shown as a warning, not an error. The notice's close button is also easier to hit.
- A later run on the same day no longer replaces that day's Security Score with one that leaves out a factor it could not measure.
- A metric alert on the Security Score waits when a later run rebuilds the day's summary and keeps the earlier score because it could not measure it, as the match share alerts do. The run log names the waiting rule, and a run that measures the score sends it. A run that keeps the day's summary without rebuilding it still checks the rule against that score.
- A report run no longer reports, in its log or as a Needs attention item, a file that a screen read while it ran.
- Config Doctor no longer says that a custom EA has no collected values, or drops the baseline checks, when the newest extension-attribute results file could not be read; one row says so, and "EA coverage stable" is not shown beside it.
- The HTML report's Trends heading no longer calls an older day the latest when the newest daily summary could not be read.
- A warning read back from a workspace's status file no longer repeats a web link or a path stored in it as a data source name.
- A list saved in the `{"totalCount": n, "results": [...]}` form is now read everywhere the bare list is: the Device Compliance and two more workbook tabs, the day's summary, the security score, the recount of stale devices, the HTML report's lists, the Health Audit and Groups & Searches screens, and the others that read a saved list. Some of them called such a file missing or not read while another tab used it.
- A custom extension attribute named "Computers snapshot" no longer loses its tab when the computers file cannot be read.
- When only the HTML report beside a workbook lacks a source, the Generate sheet, the Overview and Trends name that source, and the last line of `jamf-reports generate` says to look above for what is missing. They said that sheets were missing or had failed.
- OS Updates shows a dash for Update Statuses and Total Plans when the newest summary counts fewer than the failures an older scan lists, where it showed 0 above them.
- Messages no longer send you to a log that does not exist: a report started from the Overview or Trends names the sheets that failed, a Needs attention item from such a run says what to check, and a refresh that waits for a run in another workspace says so.
- When one month of the change log cannot be read, or would grow past what the app reads, no month is changed. The months before it were changed and its own new lines were left waiting.
- Two messages are now translated: that no saved data could be read, and that a workspace merge did not start because its list of files is too long.
- A Jamf School or Jamf Protect overview that read nothing (a refused key or password, or no connection) is no longer saved over yesterday's figures or dates the screen today. A run that read nothing at all now fails instead of reading as partial.
- The warning that the app is running from outside `/Applications` now shows on the **Automation**
  screen when **Manage automation** is off as well.
- While an older copy of the app can still be the one that starts your scheduled runs, the
  **Automation** screen now says so under the second-copy warning, which offers to move that copy
  to the Trash where this account can. A copy that a package installed it cannot move: an
  administrator has to remove it.
- When another Mac or a sync service puts a newer data file in place while a report is being written, the report now dates its figures by the file it read. The App Installers and patch policy dates, the dates in a report for a workspace with only Jamf Protect, and the workbook's "Data as of" could name the newer file over the older figures.
- Add connection and the connection's ID check now say that the server could not be reached, or that the login keychain is locked, instead of an exit code or a request to check the client ID and secret.
- The Generate sheet's sign-in warning, and the placeholders for a blueprint with no name or source and a backup change with no path, are now translated.
- When you tick the CSV folder in the Generate sheet and it cannot be written, for example because a folder of that name holds a file that is not a CSV, the sheet now says that it failed and points to the run's log. It said the folder was generated. The setting that adds the folder to every workbook still prints one warning.
- A Generate run for the CSV folder alone no longer ends as a clean success when the HTML report written with it could not read one of its sources: it says which one.
- A "could not be read" warning now stays while the file still cannot be used, such as a statistics file with none of its counts or a Jamf Pro version file with no number, and is no longer raised for a mobile device list that can still be used.
- A report run now says when a Jamf School list could not be used, and the School setup checklist no longer ticks the collect step when the data folder named in the config file is not used.
- The Fleet screen picks up a repaired snapshot folder without waiting for a newer file, and a warning about a linked folder is offered as advice only for data that was read.
- In a period report, a value missing from one end of the period now shows 0 when that end was counted in full, even where the other end was cut short.
- The HTML report names a daily summary dated on a day that does not exist, and a SOFA feed folder that is a plain file is reported as not read.
- The fleet report says when a workspace's configured history folder is not used, and when a workspace is left out because its summaries are dated in the future.
- The fleet report no longer calls a workspace's newest daily summary unreadable when that summary arrived while the report was being made.
- A SOFA feed that cannot be opened, or cannot answer a currency factor (including one whose releases are all dated in the future), is now said in the run log.
- The line a failed consolidated report leaves in the fleet reports log now hides the report group's name too.
- The period report sheet's note that no extension attribute is offered, because the newest results file could not be read, now stays after Generate.
- After you switch workspaces, the log names a snapshot folder it cannot use for the new workspace too.
- Warnings and hints that name a switch, tab or button now use the label on screen: the Generate sheet's warnings, and a few messages elsewhere in translation.
- School Overview no longer says there is no Jamf School data when only the users, groups or classes were collected.
- A damaged mobile device list is reported as not read, instead of showing no devices or devices with no name or serial number.
- Security Posture no longer says no Mac is behind a fix for an actively exploited vulnerability when the SOFA feed is empty or judged no Mac, and says how many Macs it could not judge when it judged only some, counting the Macs Jamf reports no macOS version for. Where some were not judged, the Macs behind a fix are counted out of the Macs judged.
- Security Posture says when the cached SOFA feed could not be read, instead of that none is cached.
- On Re-authenticate, a second save that fails no longer shows the earlier attempt's connection check beside the new error.
- While another copy of the app is on the Mac, the health strip says so on every screen, and whether
  that copy can still start the scheduled runs. Anything else the strip has to show, stale data
  included, comes first. Opening this app moves the runs to it, but the other copy can take
  them back until it is removed. If **Move to Trash** removes the copy but the background item cannot
  be moved to this app, the warning stays and offers **Retry**. A copy that another account left
  outside the Applications folders is not mentioned.
- In the CSV extension attribute sheet, a second Add that fails no longer shows the first one's success line beside the error.
- VoiceOver now reads a clean Config save and setup's workspace and profile steps, and reads warnings that show together on Compliance, Audit, Devices and Schedules as one. A notification save that fails for a profile you just left names it.
- Settings of a shared config.yaml are used only when this Mac can check them against what it accepted. While it cannot list the workspace's folder or the one it is in, those it cannot check use their safe values, reports and data go to the workspace's own folders, no old snapshots are cleaned up, and the run says why. This holds for a workspace that is not shared too, since the app cannot tell then. Webhook cards of a workspace without a record of accepted settings on this Mac are the short ones meanwhile, without the error text. The log of a failed run now says when no card is sent because this Mac has not confirmed the webhook.
- A refresh that waits for another run now collects only the workspace you asked for. If you switch workspace or turn on demo mode while it waits, it does not run, and says so. Before, it collected whichever workspace was open when the wait ended. The first collect after setting up a workspace no longer runs on another one you switched to meanwhile, and the setup banner no longer shows one workspace's setup message on another. The status bar shows no workspace's progress while demo mode is on.
- With a refused `jamf_cli.data_dir`, the Overview, School Overview, Devices, Data Sources, DDM Blueprints, Protect and Health Audit screens and the health strip no longer ask for or offer a collect or audit that would refuse the same folder. The reason is shown in your language (for a line of config.yaml that did not read as typed, in English), and School workspaces, or any with Health Audit hidden, are sent to Data Sources to read it. A collect, health audit or group analysis started in the app now stops before it signs in and says why, and the sidebar no longer calls such a folder "Never synced". On Health Audit, Refresh no longer starts a second run while the screen shows one going. A run record and a failure card say why the data folder is not used, without its path. Run History no longer names that folder; config.yaml does.
- The Overview no longer says a data source couldn't be collected when no collect has tried it yet, such as a source added by an update. It says that only for a source a collect tried and failed, and a source added since your last collect no longer raises the prompt on its own.
- The Overview's prompt about old inventory or scan data is checked again after scheduled and catch-up collects and when you switch workspaces, so it no longer keeps what was true earlier.
- After a collect, the Overview works its cards out against the new fleet total instead of the one from before it.
- While the app catches up several workspaces, each one's "Collecting now" and sync time update when its own collect ends instead of when the last one does, and a collect in which every source failed no longer reads "Synced just now".
- The app no longer uses processor time while idle when the jamf-cli status chip in the toolbar shows a warning.
- The Schedules list shows when a schedule runs on two lines when one is not enough, instead of cutting it in the middle.
- With data collected some time ago, the Overview's Recent devices list now marks a Mac stale, counts its days and orders the Macs at the collect date, not at today. When the computer inventory and device compliance files are from different days, it counts to the newer one.
- Under a `stale_basis` that reads inventory or contact dates, the Checked in share on Security Posture and Scoring is now judged at the collect date, so with older data it can differ from before. When the computer inventory and device compliance files are from different days, it counts to the newer one.
- The CSV files, the HTML report, the workbook, webhook cards, saved settings and the commands the app shows to copy now handle more characters.
- When a workspace's `config.yaml` does not load, the app shows the default settings with the error, not the settings of the workspace you had open before. A Config save does not write over a `config.yaml` the app has not been able to read; the save is refused, and the file stays as it is.
- Merging two workspaces leaves the compliance benchmarks in the target's `config.yaml` as you typed them, whatever their shape. A list that could not be read in full is named in the log, and when none was copied for that reason the finished sheet says so too.
- The copy of config.yaml kept before a save leaves out the webhook URL and the timestamp authority address in more cases.
- The Overview and Trends keep the newest figures when two refreshes overlap, instead of sometimes going back to older ones until the next refresh.
- The copy the app makes of `config.yaml` now leaves out web addresses, the webhook URL and the timestamp authority address among them. The daily cleanup after a collect takes them out of the copies already there.
- When a section of `config.yaml` was left as typed, a button on the Config screen replaces that one section with what the screen shows. It asks first, names every setting and line that will go, says when settings the app uses go with them and what you have to enter again after a restore, and copies the file before it writes.
- For the sections of `config.yaml` that other screens write (`notify`, `profiles`, `protect` and seven more), the Config screen lists what the app could not read as soon as you open it, with a button that keeps what was read and removes the rest. It asks first in the same way, and copies the file before it writes. A refusal on those screens now ends with "Open Config to fix it."
- A Config save says "Partly saved" or "Not saved" when some of your changes were not written, and keeps them on the screen until you leave it.
- A number typed on a custom Extension Attribute in Config that is not a whole number is refused with a message, not dropped.
- A Config save now compares the text of `config.yaml` with what the screen read, and is refused when they differ.
- A save from Notifications, Customize, Scoring, the AI settings, Data Sources, the backup and Protect switches, setup or a workspace merge also leaves a section as typed when it holds something the app could not read, and says which setting or line. Customize then writes none of its three sections.
- A workspace merge now checks the `config.yaml` of the workspace you merge into before it moves a file, and again on Resume. When the file does not load, or its logins hold something the app could not read, the merge stops, says what to fix and leaves everything as it was.
- When a line of `config.yaml` starts with a tab before a section's name, a save leaves that section as typed, and the Config screen names the line. A button removes only the tab when the app uses settings from that line, and the line when it uses none. A copy of the file is made first.
- A save, a Replace or a Keep that would leave a `config.yaml` the app cannot open is refused, and the file does not change. So is a Replace or a Keep that would also take settings away from another section. A file that opens can still hold an entry that reports refuse: see the known limit about an empty list.
- A save ends each section of `config.yaml` where the next one starts, also when the next one's name has no colon, so saving one section leaves the text of the one below it alone.
- Under a `profiles` block, a refused Jamf School login now says that Jamf School uses its own workspace and to add one with Settings › Add connection. The other logins point to the Environment card in Data Sources.
- After a Keep on the Config screen, a Save is refused if another Mac changed `config.yaml` while the Keep was finishing, and that change stays in the file. The confirmations to keep a section, restore the default config, turn off a data source and disconnect Jamf Protect now close when the workspace changes.
- The sheet that updates credentials names the login it saves to for as long as it is open. The sheet that adopts extension attributes starts again when the workspace changes, with the attributes of the workspace shown.

### Security

- `jamf-reports check` and `check --json` now hide another workspace's one-character name in the rows about account names in saved snapshots and about a login that two workspaces name, and another workspace's name of any length in the row about two workspaces that reach the same Jamf Pro.

## [2.12.0] - 2026-11-23

2.12.0 treats a workspace as one environment: a Jamf Pro or Jamf School server together with the
Platform API, Jamf Protect and Jamf Security Cloud logins that belong to it, named in a new
`profiles:` block. Jamf Protect can also be an environment of its own. Mobile devices are now
first-class, with their own daily figures, an Overview card, Health Audit findings and Trends.
Management health shows the MDM profile, user approval, Jamf binary and enrollment token problems
Jamf already reports, and a Jamf School workspace gets a device health card and a weekly device
scan. The app runs in English, French, Spanish, German, Brazilian Portuguese, Italian and
Japanese, and reports stay in English. A report run can write one CSV per workbook tab, and a
manifest that `jamf-reports verify` checks, optionally timestamped by an RFC 3161 authority.
Percentages can be whole numbers, and a jamf-cli login that sees only some Jamf Pro sites is noted
in every report. A review of the whole release fixed what it found and hardened the app against
files another Mac writes into a shared workspace.

### Added

- Report file names can start with your organization's own word instead of `jamf`: set it in Config › Output (`output.file_prefix`, letters, digits and hyphens, up to 24). Workbooks become `acme_report_<profile>_<date>`, the Jamf School workbook `acme_school_report_…` and the inventory CSV `acme_inventory_…`. Reports written under an earlier prefix still show in Reports and still move to the archive. A prefix that cannot start a file name keeps `jamf`, and Config Doctor says why.
- Toasts now carry a button to the screen they point at: a refresh that finished with warnings opens Run History, and expired credentials open Settings. A toast with a button stays up for ten seconds instead of four.
- Commands the app asks you to run, starting with the command-line tool install command in Settings, show with a Copy button.
- Tiles on Computers, Security Posture, Fleet Overview, Offline Outreach and the Overview open what they count. FileVault, SIP, Firewall and Gatekeeper tiles open Computers filtered to the Macs with that control off, with a removable chip; the Overview's metric pages name the filter on their button. A tile that no list can match stays plain.
- Computers can copy a Mac's name and serial number from the detail panel and the row's right-click menu, and Offline Outreach can copy name, serial number and email. Open in Jamf Pro appears only when the Mac has a Jamf ID and the server address is known, and is off in demo mode. Device Lookup's candidates can copy a serial number, and its stale-data banner has a Collect now button.
- Offline Outreach's empty state has a Collect now button.
- Tiles open what they count: the Compliant and Failing tiles on Patch Compliance filter the titles table, the Jailbreak Detected tile on Mobile Devices filters its list, the Latest tile on Backups selects the newest backup, and on Jamf School the Devices, Managed, Supervised and Stale tiles open the matching devices (Supervised is a new filter on the School Devices list).
- Banners that point somewhere have a button: Backups warnings open Run History, the unreadable mSCP and Jamf Protect banners open Settings or refresh, a failed report generation can be retried, and the stale-data banners on Jamf Protect and Health Audit can collect right there.
- Empty screens that ask you to collect have a Collect now button (Patch Compliance, Policies and Profiles, Compliance Posture, Mobile Devices, OS Updates, Extension Attributes, Groups, Jamf Protect, Jamf School), and Compliance Benchmarks offers Open Data Sources.
- Right-click rows to copy or open: mobile devices (serial, name, Open in Jamf Pro), Jamf School devices (serial, name), update error devices and failed plans (serial), policy findings (name, Open in Jamf Pro), profile failures (name) and computer groups (name, Open in Jamf Pro). Open in Jamf Pro is hidden without a server and disabled in demo mode.

- Data Sources has a switch for each source the app collects, so an organization whose server
  cannot answer a source can stop collecting it without editing config.yaml. A source turned off
  stops updating: screens keep showing what was last collected, with its date, and the daily
  summary stops using it. The sources the daily summary is built from stay on. On a shared team folder, a source another Mac turned off or on
  is collected as before on this Mac until you confirm the change in Config Doctor.
- A Jamf School workspace's Overview has a Device health card and its workbook a Device Health
  tab: devices waiting in Automated Device Enrollment that are not enrolled, users with no
  device, device groups with no members, and classes with no devices, students or teacher, each
  as a plain count out of its total. (#305)
- A Jamf School workspace is now scanned device by device once a week, after the collect: the
  Device health card and workbook show each device's enrollment type, storage size and battery
  level, how many devices were reached and when, with battery worded as of the scan. The scan
  stops early when the Jamf School API stops answering, and `jamf_cli.collect_skip:
  [school-device-detail]` turns it off. (#305)
- **Management health.** Health Audit has a new card, Computers a new **Management** filter and
  detail section, and reports a new section, all from data Jamf Reports already collected and
  never showed: Macs whose MDM profile has expired or is about to (split into Macs that still
  check in and Macs that are already stale), Macs that are not user-approved or not MDM capable,
  Jamf binary versions behind the newest in the fleet, device attestation, battery condition,
  and neutral counts for Recovery Lock, Activation Lock, external boot, automatic login and
  Remote Desktop. It also shows when each Automated Device Enrollment token expires. A figure no
  Mac reports is left out, never shown as 0. The HTML report lists expired profiles and an
  expiring enrollment token under Needs attention. (#305)
- The Jamf Protect screen and workbook tab show each computer's signatures version and last
  disconnection reason, and how many computers are behind the newest signatures. (#305)
- `jamf_cli.keep_account_names` in `config.yaml` (off when absent) keeps account names in saved
  snapshots for organizations whose own tools read them. See Security below. (#305)
- Fleet Overview shows what the environment holds: tiles for Mac models, mobile device types,
  operating systems by major version, and when Macs and mobile devices were last seen (under a
  day, 1 to 6 days, 7 days or more, never), from the latest daily summary. A figure the summary
  does not carry is left out, never shown as 0.
- Percentages can be whole numbers. `display.percent_decimals: 0` in `config.yaml`, or
  **Percentages** on the Customize screen, prints `57%` instead of `56.7%` on every screen and
  in the workbook, CSV folder, HTML report, PDF, period report, alert cards and on-device
  insights. Rounding is to the nearest step; stored figures, thresholds and alerts keep full
  precision. A figure printed beside the threshold it missed keeps one more decimal, so 89.6%
  never reads "90% (below 90%)", and changes read in whole percentage points. The default stays
  one decimal, and the cross-workspace fleet reports keep one decimal.
- A Jamf Security Cloud login you set up with `jamf-cli security setup` can be added to a Jamf Pro or Jamf School environment from Data Sources. Each collect then saves every device's risk category and a few status fields (never a user, phone number, location or device name); `jamf_cli.collect_skip: [security-risk]` leaves it out. The daily summary then records how many devices Security Cloud lists, how many match this environment's devices (by UDID) and the count per risk category; Trends and metric alerts (`security_cloud_device_count`, `security_cloud_matched_pct`, `security_cloud_high_risk_count`) use them.
- Jamf Reports now notices when the jamf-cli login can see only some Jamf Pro sites. The collect log, Run History and Config Doctor say so, and the HTML report, workbook, webhook cards, fleet workbook and period report note that they cover only the sites that login sees.
- A Jamf School workspace with Jamf Protect connected now backs up Protect: the Backups screen,
  `jamf-reports backup` and scheduled backups run `protect backup` alone, with the same
  synced-storage choice, shared-config check and retention as a Jamf Pro workspace. Such a
  backup reads as having no Jamf Pro part, not as a skipped one, and Diff stays off for it. A
  School workspace without Protect is still refused. (#305)
- The first-launch setup screen for existing jamf-cli profiles now offers **Use demo data**, so you can look around before creating a workspace. Turning demo mode off brings the setup screen back.
- The daily summary records which products an environment holds and, with Jamf Protect, how many
  Protect computers it sees, how many of those match this environment's inventory, and how many
  alerts are open (and how many of those are high). It also records counts by macOS major version,
  Mac model family, mobile device type and last-seen age. Trends can chart the three Protect
  figures, and alert rules can use `protect_computer_count`, `protect_matched_pct`,
  `protect_open_alert_count` and `protect_high_alert_count`. A figure the day's run could not
  measure is left out, and an earlier run's value for it is kept. (#305)
- Config Doctor warns when fewer than half of the identified Jamf Protect computers match this
  environment's inventory, which usually means the Protect profile belongs to another
  environment. (#305)
- A Jamf Protect-only environment is listed and run as a workspace, its Data Sources list shows
  only the Protect sources, and the health strip expects only the Protect data. (#305)
- The health strip now watches a Jamf School workspace's own data (devices, users, classes and
  the rest), not only SOFA and Protect. (#305)
- An environment with only a Jamf Protect profile collects Protect and records a daily summary;
  backups, audits and device lookups still need Jamf Pro and say so. (#305)
- The Add sheet adds a Platform API profile to the current environment, either one jamf-cli
  already holds or a new one (Connect new), after checking that it reaches the same Jamf Pro. (#305)
- Re-check on the Add sheet suggests where a new Platform API profile belongs when it reaches
  the same Jamf Pro as an existing workspace. (#305)
- The Add sheet offers an unassigned Jamf Protect login as its own environment (Jamf Protect
  only), never preselected. (#305)
- The Overview of a Jamf Protect-only environment shows the Protect screen. Tabs follow the
  environment's products: Jamf Protect only with Protect, Compliance Benchmarks and the Config
  Platform tab only with a Platform API profile, Trends and Mobile Devices only where there are
  data for them. (#305)
- The once-a-day collect guard and the shared-workspace claim now stop every product of an
  environment together, Jamf School included. (#305)
- HTML reports list the environment's products and their profiles under the title, and the
  success and daily heartbeat webhook cards in full detail name the products (never the profile
  names). (#305)
- Data Sources lists the jamf-cli profiles that no workspace uses, with a button to add them. (#305)
- The Environment card can merge a Platform API workspace into this one, after checking that
  both reach the same Jamf Pro. The sheet lists what is copied, what stays as it is and which
  folders are read but not moved; the source folder moves to a `_merged` folder and is never
  deleted. A merge that stops, because the app quit or a step failed, shows a Resume button.
  Config Doctor's note about two workspaces for one Jamf Pro now points to this button. (#305)
- Data Sources has an **Environment** card listing the products this workspace's environment holds
  (Jamf Pro or Jamf School, Platform API, Jamf Protect) with their profiles, auth method, newest
  data and whether a shared-config change waits for your Confirm. Check tests a profile's
  connection, Remove disconnects Platform API or Jamf Protect and names the copy of config.yaml it
  kept, and Add and Change open the usual Add sheet. (#305)
- Config Doctor explains a `profiles:` block that cannot work: both Jamf Pro and Jamf School set,
  old profile keys left beside it, a Platform API or Jamf Protect profile jamf-cli does not have,
  one profile used by two workspaces, and a Platform API profile that reaches a different Jamf
  Pro. (#305)
- Jamf Protect can be connected and disconnected in a workspace that already has a `profiles:`
  block; the change is written to `profiles.protect`. (#305)
- The app now speaks **French, Spanish, German, Brazilian Portuguese, Italian and Japanese**, following your Mac's language, or the one you
  pick for Jamf Reports in System Settings › General › Language & Region. Language support is best effort: these are machine translations nobody fluent has reviewed, so please
  report wording that reads wrong. Reports, CSVs,
  log lines, webhook cards and the command-line tool stay in English, so workbooks and anything
  that reads them are unchanged, and so does demo data.
- A **CSV folder** report format writes one CSV per workbook tab into a folder beside the
  workbook, for tools that read CSV. Tick it in Generate, run `jamf-reports generate
  --csv-folder`, or set `output.csv_folder: true` to get it with every workbook, scheduled runs
  included. `.xlsx` stays the default; the folder follows the workbook into the archive. Reports,
  run status files, collect state files, snapshot manifests, the macOS update feed cache and
  config.yaml are all put in place with one safe replace, so a link someone planted at their
  name is replaced, never written through. (#305)
- The setup screen lists the Jamf Pro privileges the commands a collect runs need, each marked
  jamf-cli (read from the installed jamf-cli) or Jamf Reports (added for report and Classic
  commands, where jamf-cli names none), instead of a fixed list. (#305)
- The Platform API region list now has Other, which takes a gateway host such as
  `gateway.example.org` or `gateway.example.org:8443`, with or without `https://`. It works in
  setup, Update credentials, and Add environments for a connection set up that way. (#305)
- The Overview has a Mobile Devices section for iPads and iPhones: the managed device count, the
  current-OS and passcode shares (each saying how many devices it counts, with a dash for a
  share no device reports) and a Needs attention count of jailbroken, unmanaged and
  update-error devices that opens the Health Audit. An environment with no Macs leaves out the
  Mac-only sections (Customize lists them with the reason) and shows mobile score cards; a saved
  Overview layout gets the new section at the end. (#305)
- The Health Audit has a Mobile Devices card with seven findings: jailbreak detected, not managed,
  passcode not compliant, data protection off, OS behind the current release, software update
  errors, and no inventory update within the stale window. Each shows the change since the
  previous daily summary, and its count opens Mobile Devices filtered to those devices; the
  devices table has a Needs attention menu with the same filters. The HTML report's Needs
  attention lists the same conditions. A device that does not report a field is never counted
  as failing, and the card is hidden when the workspace has no mobile devices. (#305)
- config.yaml can name each product's jamf-cli profile in one `profiles:` block (Jamf Pro or
  Jamf School, Jamf Protect, and the Platform API and Security Cloud profiles for later
  releases). A workspace without the block keeps working exactly as before. (#305)

### Changed

- **Workbook layout, for anything that reads the workbooks automatically.** When a sheet could not be built and was left out, the Cover now says so in one new row below its list of tabs: "Not in this workbook: Patch Failures (could not be built in this run; the run log says why)". The Jamf School workbook has the row below the School Overview table. A workbook with every sheet has no such row, and no tab, column or other row moves.
- Workbook charts have larger text, an axis title (Macs or percent of Macs), whole-number or
  0–100% axes and one label per day. The OS chart is now "macOS Adoption by Major Version": each
  bar is named from the SOFA feed ("macOS Tahoe 26"), shows its Macs and share, and says how many
  run the latest release. The compliance donut's title reads "<baseline> — compliance bands, all
  Macs", and the compliance trend notes how many Macs it leaves out for having no data.
- The Overview's metric pages and tile trend lines draw every percentage and score on a 0 to 100 axis, so a small move no longer looks drastic. Device counts keep an axis fitted to their data.
- Every percentage trend on the Trends screen now uses a 0 to 100% axis, so a small change no longer looks like a drop. Device counts keep an axis fitted to their data.
- Every report the app writes now starts with `jamf_`: workbooks and CSV folders are named `jamf_report_<profile>_<date>` like the HTML and PDF reports, the Jamf School workbook `jamf_school_report_…` and the inventory CSV `jamf_inventory_…`. Reports made under the old names (`report_…`, `school-report_…`, `inventory_…`) still show in Reports with their kind and profile, and older workbooks still move to the archive as new runs replace them. The command-line `html` command and the HTML-only export, which still wrote `report_…html`, now use `jamf_report_…` too. Scripts or flows that watch the reports folder for `report_` names need the new prefix.
- The workbook, its CSV folder, the inventory CSV and the run manifest are named with this Mac's
  local time, like the HTML, PDF and chart images of the same run. They used UTC, so one run's
  files could read hours apart (`report_…_214708.xlsx` beside `jamf_report_…_164709.html`).
- A Jamf Pro fleet with no iPads or iPhones no longer collects the mobile device reports, and one
  with no Macs no longer collects the Mac reports, until Jamf Pro counts a device of that kind.
  Each is still checked once a week, and Data Sources says which sources are left out and why.
  Jamf School, Jamf Protect and Jamf Security Cloud are not affected.
- `jamf_cli.collect_skip` now accepts any source except the ones the daily summary is built
  from, and every collect honours it, Jamf School and Jamf Protect included. On a shared folder
  each Mac follows the list it confirmed in Config Doctor.
- The weekly per-device scan of a Jamf Pro fleet (DDM status and MDM command health) now runs in
  passes. A scheduled or automatic pass takes one site's Macs before the next, those scanned
  longest ago first, and stops after 30 minutes or when someone waits to refresh in the app; the
  rest of the fleet follows in one pass a day until every Mac has had its turn, and the next round
  starts a week later. The DDM screen and the Health Audit keep showing the whole fleet, and say
  "Scan in progress: N of M Macs scanned this round" while a round is open; the data freshness
  strip does not call the two sources missing meanwhile. A Mac that did not answer keeps its
  earlier result for up to 21 days; an older one is dropped rather than shown as current. The
  more-than-a-quarter-failed rule is judged over the whole round. `jamf_cli.scan_budget_minutes`
  (5 to 240) changes the limit; Collect now still scans the whole fleet. A fleet that fits in one
  pass scans as before.
- The workbook's DDM Device Status and MDM Command Health tabs gain one column at the end,
  Scanned: when that Mac was last scanned. No other tab, column or row moved.
- The weekly per-device scan of a Jamf School fleet runs in the same passes: those scanned
  longest ago first, stopping after `jamf_cli.scan_budget_minutes` or when someone waits to
  refresh in the app, the rest in one pass a day. The Device health card says "Scan in progress:
  N of M devices scanned this round" while a round is open. A device that did not answer keeps
  its earlier result for up to 21 days, and the more-than-a-quarter-failed rule is judged over
  the round. Running out of time is no longer a failed scan. A School fleet that fits in one pass
  scans as before.
- The Jamf School workbook's Device Inventory tab gains one column at the end, Scanned: when that
  device was last scanned. No other tab, column or row moved.
- Run History shows a run in progress with a grey RUNNING pill instead of a gold one, which read
  as a warning.
- Jamf Protect Insights are removed, because Jamf removed the Compliance feature from Jamf
  Protect on 2026-11-03. The Jamf Pro and Jamf School workbooks lose their Protect Insights tab,
  the HTML report loses its Protect insights drift section, and the Protect screen loses its
  Insights card, its insight count and its Failing Insights tile. Jamf Reports no longer collects
  Protect insights; snapshots already on disk are left alone and not read. A saved Custom report
  selection or `sheets` list that names the Protect Insights tab simply skips it.
  `html.section_limits.insights_drift_snapshots` is no longer read; saving the Customize screen's
  HTML report card removes it from `config.yaml`, and Config Doctor words it as retired until then. No other tab, column or
  row moved.
- The Jamf School workbook's Device Inventory tab gains three columns at the end, Enrollment,
  Storage (GB) and Battery (%) when scanned, blank for a device not scanned yet; its Device
  Health tab gains the scan's summary rows. No existing column or tab moves. (#305)
- The Jamf School workbook has one new tab, Device Health, at the end; no existing tab, column
  or row moved. (#305)
- The report workbook has one new tab, **Management Health**, after Check-in Health, and the
  Protect computers tab has two new columns at the end (Signatures version, Last disconnection
  reason). The tabs after Check-in Health move one place to the right; no existing column or
  row changed. (#305)
- A new workspace's config.yaml records its products in the `profiles:` block from the start:
  setup, adopting jamf-cli's profiles, Add environments and `jamf-reports scaffold --out` into a
  workspace folder all write it, in place of `jamf_cli.profile`. A workspace collects the same
  sources as before. A Mac on 2.11 or older that shares the folder sees Jamf Pro only, so update
  every Mac that shares a workspace together. `scaffold --out` to any other folder still writes
  the old shape, since a block must name its workspace.
- The Jamf Security Cloud match counts each device once: a second risk row for a device that
  already matched leaves the share's denominator, as the Jamf Protect match does.
- The Overview's Mobile Devices section now counts every mobile device by type on its Devices
  line ("12 iPads, 1 iPhone"), from the day's summary. A summary written before 2.12 recorded
  device types still shows the managed mobile device count.
- A Jamf School environment with Jamf Security Cloud no longer records a Security Cloud match
  share. School devices reach Security Cloud by management ID, not UDID, so the match read close
  to 0 of every device; the device count and risk counts are still recorded, and Trends and the
  `security_cloud_matched_pct` alert get no figure for School instead of a wrong one.
- A cell that is only a plain negative number, such as an unresolved app ID of -5 or an mSCP
  "no baseline" count of -1, now reads exactly as Jamf reported it in workbooks and CSV files,
  without the hidden tab the formula guard used to put in front of it. Anything else that starts
  with a minus sign, `-1+1` for example, is still guarded.
- The Health Audit's "Failed MDM commands" finding now reads "Failed MDM commands (commands,
  all device types)" on the Health Audit screen, in its CSV export, on the workbook's Audit
  Summary tab and in the HTML report, because its count is every failed command in Jamf Pro's
  history on computers and mobile devices, not a count of Macs. It still gives way to "Devices
  with failed MDM commands" once the per-device scan has run.
- A share just below 100% or just above 0% no longer prints as 100% or 0%, on screens and in
  reports: 99.96% reads 99.9%, 0.04% reads 0.1%, and where a figure was already whole (the
  workbook's Executive Summary compliance and patch cells, chart labels, the Trends headline)
  99.6% reads 99% instead of 100%. An exact half now rounds up (56.25% reads 56.3%) where it
  sometimes rounded down. Security and stability scores follow the same precision as
  percentages. An Overview score card whose figure did not move reads "±0", as the Trends pills
  do, instead of "+0pp" or "+0". With `display.percent_decimals: 0`, workbook text cells that hold a percentage,
  and the CSV folder, hold whole numbers, and percentage number cells use the `0%` format with
  their stored values unchanged. If a tool reads these workbooks, check it against a new one.
- **Workbook layout, for anything that reads the workbooks automatically.** When the jamf-cli login sees only some Jamf Pro sites, every Jamf Pro tab carries a sentence saying so in the header row just above its table (the row that was blank). No tab, column or table row moves, and a login that sees every site writes nothing new. Separately, rows that tie on a count (Mobile Fleet Summary, Hardware Models, text extension attribute tables) now sort by name, so their order no longer changes between runs. If a script or a tool such as Power BI reads these workbooks, check it against a new report.
- Device Security State writes "No Data" in every control column for a Mac that never sent inventory, where it was blank.
- The workbook's DDM Device Status tab counts only invalid declarations in its Failing column; an
  inactive declaration no longer counts there. (#305)
- Workbooks: when Jamf Pro reports no Managed Software Update data (no statuses, no plans), the
  Update Status tab holds one sentence saying so instead of a "Total Devices 0" row, and Update
  Failures says the same instead of "No update failures found." (#305)
- Workbooks, Cover tab: the Sheet Manifest lists the tabs the workbook holds, in tab order
  (after `sheets.order`, the custom EA tabs and Charts included), each with a description. It
  used to list every tab the app can write, in the app's own order. The numbered "Sheets 9–12"
  guide lines under "How to read this workbook" are replaced by one line. (#305)
- Workbooks, custom EA tabs: a blank value is no value. The percentage and version tabs list
  blanks in one last row, Unknown/Blank, with no status; a percentage value that is not a number
  is listed after the numbers with no status. On a boolean tab the first row reads
  `<true value> (pass)` instead of the value alone, and its Percent is of the Macs that reported
  a value (blank when none did). (#305)
- Workbooks: the Software Installs tab fills its Name and Count columns from jamf-cli's title
  and device count (they were empty and 0), and EA Coverage fills Computer, plus Serial where
  only one Mac has that name. A software row with no count leaves Count blank. No column moved.
  (#305)
- A new app icon in Apple's Liquid Glass style: the same four compliance bands on the dark
  background, now as glass shapes. On macOS Tahoe 26 and later it also follows the Mac's
  tinted and clear icon styles.
- Jamf Pro commands are refused for a Jamf School environment, and a Protect-only environment
  whose `profiles.protect` change you have not confirmed on this Mac is refused as a run that
  does not start, with the reason, instead of failing partway. Until you confirm it, this Mac
  treats the workspace as it was. A Protect-only environment has Trends with the Protect figures
  only. (#305)
- A Jamf School workspace now collects once a day unless the collect is forced (Refresh or a
  full schedule), as Jamf Pro does, and a Mac that stands down for another Mac in a shared
  workspace no longer collects Jamf Protect either (#305).
- First launch proposes one workspace per environment, shown as one card each. A Platform API
  profile that reaches the same Jamf Pro as an OAuth profile joins that workspace as its Platform
  API connection instead of leaving the OAuth profile out; Remove on the card takes it off, and
  each Jamf Protect login can be placed in an environment, starting from the one its name
  suggests. (#305)
- The workspace menu lists workspaces only; jamf-cli profiles without one are on Data Sources. When a profile becomes another workspace's Platform API, Protect or Security Cloud login, the app opens that workspace. (#305)
- Scheduled runs for all workspaces and the catch-up collect run only workspaces. A jamf-cli profile without one no longer gets a workspace made for it by a run; add it from Data Sources or the Add sheet. (#305)
- The Platform API twin suggestion now says to keep the Jamf Pro (OAuth) workspace and add the
  Platform profile to it. (#305)
- A workspace whose config.yaml has a `profiles:` block now collects the compliance benchmark, DDM and blueprint reports with the Platform API profile named in `profiles.platform`, and skips them when none is named. A Platform API profile that reaches a different Jamf Pro is skipped with a warning, and on a shared workspace a new one waits for a Confirm in Config Doctor.
- In a workspace with a `profiles:` block and a separate Platform API profile, an expired Jamf Pro sign-in is now reported as such even when the Platform API reports still arrive, instead of the run finishing as Partial. (#305)
- Small monospaced labels (the sidebar's sync time and workspace monogram, the Security Score
  "of 100", the schedule mode tag and the jamf-cli path heading) are 10 pt, the macOS minimum.
- A workspace whose config.yaml names a different `jamf_cli.profile` than its own, such as a
  copied or renamed workspace folder, now generates reports instead of refusing; every command
  runs as the workspace's own profile, and Config Doctor still points the stale name out.
  Folders, schedules, report groups and run history keep their names. A backup started from
  Backups on a Jamf School workspace now stops with the reason instead of sending a Jamf Pro
  backup to the School login. (#305)
- Charts now keep one colour for the same thing everywhere: a macOS version, a patch title, a
  metric or a compliance band is the same colour on the Overview, Trends, Computers, Patch
  Compliance and Security Posture screens, in the workbook's charts and in the HTML report's
  bars and history chart. Metrics no longer borrow the red, amber and green used for status,
  and compliance bands are one colour that reads on both the dark app and a white page. (#305)
- The daily summary's mobile software update errors now count devices, so a device with errors
  for two products counts once. (#305)
- When a schedule that covers every profile has a same-day retry, it now re-collects only the
  profiles that failed or came back Partial, not the ones that finished cleanly or failed in a
  way a retry repeats. Run now and each new day's run still cover every profile. (#305)
- The Computers screen no longer filters and sorts the whole inventory again on every redraw, so
  scrolling, selecting and resizing stay quick on a large fleet; Trends reads each day's date
  once instead of per chart point. (#305)
- On a workspace in a sync provider folder, on a network volume or in a shared workspace, the
  Jamf Pro part of a backup is now a choice, as the Jamf Protect part already was: turn on
  **Back up Jamf Pro in this folder** in Backups (or set `backup.pro_on_synced_storage`). A
  workspace that already ran scheduled backups there keeps backing up for three more scheduled
  runs while Needs attention asks, then skips Jamf Pro and shows each backup as Partial until
  you choose; a new workspace asks before its first backup. Choosing no skips Jamf Pro without
  a Partial run. Local storage is unchanged. (#305)
- Eleven screens no longer block the window while a large snapshot decodes: Mobile Devices,
  Extension Attributes, Jamf Protect, Patch Compliance, OS Updates, Groups & Searches, Policy &
  Profile Health, Compliance Benchmarks, Declarative Device Management, Audit and Device Lookup.
  Nine of them show a loading card until the data is ready, and switching profile or turning demo
  mode on or off shows the new data only. Security Posture, Compliance Posture, School Devices,
  School Overview, Trends, Overview, Fleet Overview, Backups and Computers do the same: while a
  profile loads they show a loading state (Computers keeps its page and shows "Loading
  inventory"), not the previous profile's data or "nothing collected", and a read that finishes
  after you have switched is dropped. Backups no longer offers the previous profile's backups
  for Delete or Diff while it loads, and Config › Scoring waits for the profile's own data
  before it lets you edit the factor list. (#305)
- Demo mode shows each demo workspace as its own environment: meridian-prod has Jamf Pro, the
  Platform API and Jamf Protect, meridianedu is a Jamf School district with its own devices on
  the School Overview, School Devices, Trends and Fleet Overview, meridian-sandbox has Jamf Pro
  only, and meridian-msp has Jamf Pro and Jamf Protect. The sidebar, the Environment card, Data
  Sources and Run History follow the workspace you pick. Trends and the Overview's score cards
  offer the mobile and Jamf Protect figures, Fleet Overview fills its device tiles (Mac models
  included) for every demo workspace, and Reports lists the workbooks' CSV folders.

### Fixed

- The log excerpt that Explain this run hands to the AI model now hides workspace names, logins, tenant IDs and server hosts, the same as a copied or exported log.
- The Overview's Live Workspace card counts every trend summary, the same number as the sidebar's Trends badge, and says since when. The jamf-cli tile shows the version. File paths moved into the tiles' tooltips, so they stay off a presented or captured screen.
- Counts of one no longer read "1 devices" or "1 versions" on the Overview, Compliance, Patch, Extension Attributes and Trends screens or in the profile menu. Recent Activity's count now names its unit ("10 of 482 Macs"), and the failing-rules link reads "View all 38 rules".
- On the Overview, days now follow your language and region ("13 déc." in French) instead of always printing an English month.
- An Overview security agent card at exactly 80% coverage no longer shows an amber bar while saying nothing is wrong. Below 80% the bar is amber and the card names the Macs without the agent; at 80% or above it is green.
- The French Overview subtitle no longer repeats "Référentiel" when no baseline label is set.
- Five translated strings now use the glossary's word for a tenant: "tenant" in Spanish and
  Brazilian Portuguese, "Mandant" in German.
- After New workspace from the Add sheet, Open Overview shows the workspace just set up instead
  of the one that was open before.
- Generate on a Jamf School workspace opens on the School template again. It had opened with no
  template, the Jamf Pro sheet list and a `jamf_report_` file name.
- A workspace whose jamf-cli profile no longer exists is skipped by the background refresh,
  self-repair and catch-up, as scheduled runs already skip it, instead of failing every hour. A
  Refresh you start says jamf-cli has no profile by that name rather than asking you to
  re-authenticate.
- The Jamf Protect card in setup and the Add sheet no longer mentions compliance signals or
  insights, which Jamf removed from Protect.
- The setup output box reads "No output." once a step has finished with nothing printed.
- Setting up a profile jamf-cli already has, from the Add sheet or the first launch, waits for a
  background refresh or scheduled run to stop at its next source before the first collect,
  instead of reporting the first collect as failed.
- A workspace set up again under a name used before no longer shows "Shared config needs
  confirming" for settings only the old config.yaml had. Setup now confirms the whole file it
  writes, settings it leaves unset included.
- The inventory CSV fills every column again. Computer fields are written as `section.key`
  columns (for example `general.name`, `hardware.serialNumber`) instead of leaving all but the
  ID and UDID blank, and extension attribute values are matched to Macs by name.
- In the PDF report, a group heading is no longer left alone at the foot of a page with its
  chart on the next, and the closing integrity note no longer prints by itself on a last page.
- An app or configuration profile that jamf-cli could not name (shown as its own negative ID)
  now reads "Unknown app (ID -5)" in the workbook, the HTML report and the Policies screen. It
  is still counted, since its install errors are real.
- The Missing Secure Token tab and other Boolean EA tabs show a percentage on the "Other" row as
  well as on the pass row. The Compliance Posture tab no longer writes an empty "Framework:"
  line when no framework is set (the row stays, so the table below does not move).
- The HTML report's Mobile devices group no longer repeats the device count as a tile, and
  counts of one read "1 policy", "1 snapshot", "1 error" and "1 day".
- A single device now reads "1 device" instead of "1 devices" on the Overview mobile card, the failing-rules list, the Security Agents card, Recent Activity and the unused-groups pill.
- Run names such as "CLI Generate" keep their acronyms upper case in Reports and Run History.
- The file prefix example on Config > Output shows the Jamf School name (`<prefix>_school_report_...`) on a School workspace.
- Check on a Jamf Security Cloud login runs the same read-only `security risk list` the collect runs and reports whether it answered, instead of "Unreachable" (`jamf-cli doctor` has no connection probe for a login without a URL).
- The "Profiles not in an environment" card no longer shows the "not a workspace" explanation above a Security Cloud login's Add to this environment button.
- The Security Posture template description in the catalog matches the template again.
- Overview: the Recent Activity table fits its card at the narrowest window, and a Mac with no inventory shows a dash in every empty cell.
- Data Sources: the jamf-cli card now takes the full width on a Jamf Pro workspace, so command lines no longer wrap mid-word.
- Overview: the hover arrow no longer covers the "versions" pill on macOS Distribution or the "View all" pill on Top Failing Rules.
- Backups: Reveal, Diff Latest and Delete stay reachable at narrow widths (icons alone when the row is tight), and the Created column no longer truncates.
- Health Audit: the Finding and Recommendation columns use the available width.
- Data Sources: the Snapshot Archive Families table fits its card and shows every row.
- Recent Activity, Reports, Computers, Mobile Devices, School Devices, Patch, Policies and
  Profiles, OS Updates, Groups & Searches and Offline Outreach size their tables from the
  narrowest column widths and share out the width that is left, so they scroll sideways only when
  the window is narrower than those columns (before, they scrolled at a 960-point window).
- Health Audit: the Recommendation column gets the width the fixed columns leave, and its full
  text shows on hover.
- Tile rows are filled evenly: four tiles where three fit sit two and two (the Jamf School
  Overview's Stale tile no longer sits alone on its row).
- The Jamf School Overview's device health card names the enrollment type ("Automated Device
  Enrollment", "Manual") instead of School's raw `dep` and `manual`. The workbook keeps School's
  value.
- Right-click menus use one capitalisation everywhere (Copy Name, Copy Serial Number, Copy User Email, Copy Email); Computers, Offline Outreach and Device Lookup used sentence case.
- A metric's detail page measures Change against the Previous figure shown beside it, as the Overview tiles do, instead of against the first day in the history.
- Jamf Protect's Kill-Chain Stage card says it counts all alerts, open and resolved, so it no longer reads as disagreeing with the open-alert card above it.
- On a selected row in Computers, Mobile Devices, the Overview's recent activity and Backups, grey text turns to the system's secondary colour instead of grey on blue.
- Short tables, such as a device's configuration profiles on Mobile Devices, are sized for the space macOS keeps above the first row and below the last, so their first row is no longer clipped under the header.
- Collecting patch release dates stops at the first title Jamf Pro refuses (expired credentials, a missing privilege, throttling or a refused command) instead of asking for every title, and a run where no title answered is recorded as failed, shown as Partial in Run History, and keeps the previous release dates. Before, a rejected token made one call per patch title and then saved an empty set of release dates as a success, so Patch Compliance's Released and Days Behind columns went blank until the next good run.
- The summary tiles on Backups, Computers and Generated reports line up at the top and share one height. A tile whose value wraps, such as the latest backup's date, no longer sits higher than its neighbours.
- The "needs attention" banner asking for a Jamf Pro backup choice on a synced folder now goes away as soon as you make the choice on the Backups screen, instead of staying until the next backup or until you dismiss it. Turning on "Back up Jamf Protect in this folder" clears its warning the same way.
- The workbook's charts (and the PNG copies written beside reports) no longer put the legend on
  top of the title, show 0.8 or 3.2 Macs on a count axis, repeat a date, or stop a percentage axis
  at 90%. A compliance trend with one day of history was drawn as empty axes; it now shows that
  day with a note. The OS chart's unlabelled bar was Macs with no reported version, and is named.
- PNG exports of the patch titles table list the first 12 titles and say how many are left, the mobile OS bars show 8 versions, a long mSCP baseline name no longer wraps over the export title (titles shrink to fit one line), the donut export buttons are disabled when there is nothing to draw, and an Extension Attribute value chart with every count at zero draws instead of failing.
- A link or button that pointed at a screen the sidebar does not show (hidden in Settings, or not offered for a Jamf School workspace) no longer opens that screen. The app says why instead, with a button to Settings when you hid it yourself.
- The HTML and PDF report charts read cleanly: the history chart's legend no longer overlaps the dates, its first and last dates are always shown, repeated axis values and same-day duplicate points are gone, and the Mac count history chart is named for what it shows. Long bar labels are shortened with an ellipsis instead of pushing the bar off the page.
- Patch Compliance lists every patch title. It stopped at 50 with no way to see the rest. The
  Total Titles tile now reads "Patch titles tracked" instead of "Patch policies tracked". The
  EA definitions table (it stopped at 100) and the OS Updates failed-plans and error-devices
  tables (50 each) also show every row.
- Report workbooks are now compressed. They were written uncompressed, so a workbook for a
  fleet of 6,000 Macs with many extension attributes was 89 MB.
- The background item no longer retries, the same day, a data source that timed out twice in a
  row. Each try can run for an hour, so on a large fleet the retries kept a scheduled run going
  most of the day and every manual refresh was turned away with "A scheduled run is in
  progress". The next day's run and Collect now still try the source.
- The app's own background refresh, which runs when the app opens or comes to the front with
  data more than a day old, now leaves alone a data source that keeps timing out, as scheduled
  runs do, and skips sources collected recently. Before, it tried the stalled source each time
  and waited its full time. Collect now still collects everything.
- A data source that Jamf Pro never answers (jamf-cli reports "the server did not answer in
  time") is tried once per run instead of twice, and after two such runs in a row it is left to
  the next day like any other timeout. On one large server this source alone held each run for
  24 minutes, several times a day.
- Run History no longer tells you to "pass a smaller --page-size or narrow it with --section or
  --filter" when Jamf Pro does not answer in time. That advice is jamf-cli's, and the app chooses
  those flags itself. The line now says what the app does next: Collect now tries again at once,
  automatic runs wait a day after two timeouts in a row, and the source can be turned off in Data
  Sources.
- A data source that timed out two runs in a row is now left to the next day's run (20 hours)
  by every automatic collect (schedules, self-repair and catch-up), not only by the retries.
  Before, a source that had never landed counted as due in every collect, so each one waited on
  it again. The run log names it under "timed out repeatedly, left to the next day's run", and
  Collect now still tries it.
- Refresh and Collect now no longer get "A scheduled run is in progress" or "A refresh is
  already running" while an automatic collect is going (a scheduled run, or the app's own
  background refresh). The app asks it to stop after the source it is on, waits for it (the
  status bar says so), then refreshes. The stopped run logs why and collects what is left on its
  next run. Generate with "Collect fresh data" still waits its turn.
- An automatic collect gives the lock back after 45 minutes per workspace and leaves the rest for
  its next run (a scheduled run comes back an hour later) instead of holding it until every
  source is done. `jamf_cli.run_budget_minutes` (10 to 240) changes the limit for a slower server.
- Jamf Protect and Jamf Security Cloud are no longer collected again by every automatic collect
  in a day: after the day's first run they wait 12 hours, and a source that timed out two runs in
  a row waits like any other.
- The day's summary is written before a run's slow sources and the per-device scan, so the
  Overview and Trends have today's figures in the first minutes of a run; the end of the run
  updates it with what landed later.
- Config Doctor suggests turning on retention when saved snapshots use more than 20 GB.
- A data source that took more than two minutes on its last run now runs after the others,
  shortest first, so one slow source no longer holds up the rest of the day's data. The run log
  names them in a "running last" line. Jamf School sources are ordered the same way.
- A snapshot too large for the app to read (over 256 MB) is now named, with its size, wherever
  a report leaves its data out: in the run log, on the skipped tab's line, in the HTML report's
  "Not included" list and as a Needs attention item. Before, the report said no snapshot had
  been found and lost the tab without saying why. The per-device scan snapshots now share the
  256 MB limit instead of 64 MB.
- **Patch data on a server that cannot answer the patch report.** When Jamf Pro never answers
  the patch report, the app now collects the patch titles one at a time instead, through two
  smaller requests that return the same figures. For the next week it goes straight to that
  path, then gives the report one more try. On a test server 65 titles took 18 seconds and
  matched the report row for row. The patch failures scan has no such path and is left out
  while this is in effect. It reads the same patch titles the report reads; if a login can run
  the report but not this path, the run log says which request was refused.
- When the patch report and the patch title list both time out in one run, the patch sources
  are held straight away instead of after a second run like it. A source that has timed out four
  times in a row is then tried once a week rather than once a day.
- A daily summary holding a negative device count is now refused as damaged, like any other
  out-of-range summary, instead of being read.
- A compliance tab left out because the extension attribute results hold no values for the
  configured baselines now says so. It said no snapshot had been found, which sent people to
  collect again.
- The patch title report and the patch failures scan now share one timeout count, because both
  start with the same request to Jamf Pro. On one large server each of them waited 12 minutes
  on it, twice, before being left alone; now two timeouts between them hold both.
  `collect_skip: [patch-status]` skips the failures scan as well.
- Patch release dates are no longer reported as "not collected yet" while the patch title report
  itself has never landed; that kept an hourly background refresh running.
- `jamf_cli.collect_skip` accepts `patch-status`, for a Jamf Pro server that cannot list its
  patch titles in time; the patch release dates that depend on it are skipped with it. Patch
  screens and the patch score factor then have no data.
- An Overview score card no longer shows an older day's figure as today's when the newest daily
  summary has none (FileVault read 0.0% from days earlier); it shows a dash and "Not reported by
  this profile", and the card's detail screen says "No data yet".
- A Jamf School workspace can turn the weekly deep scan off and choose its day on the Automation
  screen; the caption no longer says School has no deep scan. Settings now says "Skip expensive
  collections" applies to Jamf Pro workspaces only.
- The Computers detail panel shows Last check-in and Last inventory as dates like Last contact,
  and Jamf's management values (external boot level, attestation, enrollment type, battery
  health) read as words ("Allow booting from external media") there and on the Management
  health card. Workbook and report cells keep Jamf's values.
- The Config Doctor subtitle no longer mentions the CSV export.
- The workspace menu in the sidebar now shows each workspace's device count; it always read
  nothing before. (#305)
- A Jamf Pro server with no mobile devices no longer shows a Partial run: an empty mobile
  device list is saved as empty instead of failing the lost-mode text check. (#305)
- `jamf-reports school-check` no longer lists Jamf School blueprints as missing on a profile
  without Platform API fields; it says the collect skips them and why, as the collect log does.
- Each collect now logs "wrote summary_….json" once instead of twice, and the command line
  prints each skipped workbook tab, and a few report warnings, once instead of twice.
- In French, Spanish, Brazilian Portuguese, Italian and Japanese, sidebar names that were cut off
  with "…" (Fleet Overview, Compliance Benchmarks, OS Updates, Offline Outreach) are shorter and
  fit. The macOS chart's caption on the Overview no longer runs across the ring in German, Spanish
  or Brazilian Portuguese, and Japanese warning badges read 警告 instead of the English "WARNING".
- Fleet Overview's four tiles are one height when a caption wraps, and its Stability Trend
  says a trend starts with a second day's summary instead of drawing empty axes for one. In demo
  mode the trend shows the same 26 weeks of history as the Overview.
- With the app in a language other than English, reports, run logs, stored failure hints and
  the Offline Outreach clipboard copy stay in English, and a translated label no longer stays in
  whichever language read it first until the app is relaunched. The Health Audit's jump links
  and open-finding count also work in every language.
- After a workspace merge, a day's summary no longer pairs one workspace's open Jamf Protect
  alert total with the other's severity counts, which made Trends drop that day.
- Switching workspaces on the Health Audit no longer leaves the previous workspace's findings
  on screen.
- Adding profiles jamf-cli already holds no longer offers a second workspace for a fleet that
  has one: a Platform API profile joins the existing Jamf Pro workspace before a profile that
  has none. Setup also checks all Platform API profiles at once instead of one after another.
- A scheduled collect no longer runs jamf-cli when it checks the configuration, and no longer
  reads the full inventory and Extension Attribute snapshots for checks whose result it
  discards.
- A Jamf School, Jamf Protect or Jamf Security Cloud snapshot that cannot be saved is recorded
  as failed, so the health strip names it.
- Large workspaces do less file work: a report reads each inventory snapshot once, a backup on
  shared storage no longer freezes the window, and a workspace merge renews its shared-workspace
  claim every five minutes instead of on every step. A merge also refuses a workspace folder
  that is a link, and leaves hidden staging files behind.
- `jamf-reports verify` and `--help` no longer register the background item, and setup no
  longer drops all of jamf-cli's output when it holds one invalid byte.
- In a language other than English, the health banner, the Overview mobile tiles, the Data Sources
  run counts, the schedule summary and the stale-date wording in tables and tooltips read as whole
  translated sentences, with plural forms, instead of English fragments joined to translated words.
  Demo-mode and button tooltips are translated too.
- The Health Audit's mobile finding details count the devices behind the finding. A list cut at 200 names counted its "and N more" line as a device, and two unnamed devices with no serial no longer clash.
- The Overview's mobile Needs attention count opens the Health Audit on its Mobile Devices card instead of the top of the screen.
- The Overview header shows no device count until a daily summary exists, instead of "0 Macs", and on a fleet with only mobile devices it shows their count without a compliance baseline.
- Jamf School's Managed and Supervised tiles show a dash and "Not reported" when no device reports the field, instead of 0. Supervised is now a share of managed devices that report it, as the daily summary counts it.
- Fleet Overview's Stale tile and issue name the workspace's own stale setting instead of a fixed 30 days.
- On Data Sources, removing Jamf Security Cloud from an environment asks about Jamf Security Cloud, not the Platform API.
- In the Add sheet, a profile added while the first check was still running now leaves its Add row, and making a Jamf Protect login its own environment can no longer run twice from a double click or be closed while it runs. The Platform API card's text now describes Connect new and the list below it.
- The Patch titles table's Failures column counts failing devices for each title, joining a patch policy to the title it is named after, and shows a dash when no failure scan was collected. It used to count failure rows and read 0 for any title whose policies carried a version in their name.
- The Generate sheet lists the day's summary file for a Jamf School collect too, under its real name.
- The first-launch screen says Jamf Protect can be its own environment, and that Jamf Security Cloud is added to a Jamf Pro or Jamf School environment for its risk counts. The README and the setup message for a tenant that is not Jamf Pro now say the same instead of "not supported yet" or "planned".
- The Mobile Devices table lists every matching device instead of the first 50.
- Deleting a backup no longer freezes the window on a large or synced folder, and the Generate sheet and Data Sources no longer check files on every redraw.
- Resuming an interrupted workspace merge that is refused no longer offers a new merge.
- The Connection card on Data Sources no longer keeps an error from the previous workspace.
- Mobile device OS versions are counted as one release however Jamf spells them, so `17.5` and
  `17.5.0` are one row on Mobile Devices, in its PNG export, in the HTML report and on the
  workbook's Mobile Fleet Summary and OS Currency sheets, and an `Unknown` version is left out.
  The Mobile Devices version list says how many versions it holds when it shows only the top 10.
- A Mac that never inventoried and never checked in now counts as "Jamf binary missing" even when Jamf marks it managed, so it gets the Computers filter and remediation steps and is listed apart in Offline Outreach, the HTML report and the Check-in Health sheet instead of as a stale Mac.
- Workbook rows that tie on a count now come out in the same order every run. The Mobile Fleet Summary's distributions and Top Models list, the Hardware Models tab and each text extension attribute's value table ordered tied rows at random, so the top ten models could change between two runs on the same data.
- A Mac that never sent inventory reads No Data for FileVault, SIP, Firewall and Gatekeeper on every screen and report, not Jamf's placeholder values (firewall off, FileVault unencrypted), so it no longer appears under Failing controls. A Mac with real inventory and the firewall off still reads off.
- A Mac whose FileVault (or SIP, firewall or Gatekeeper) Jamf reports as not applicable now counts as not reported, not as off: it shows neutral and adds no risk.
- A patch title Jamf reports as "N/A" shows a dash in muted grey, sorts last and no longer reads as 0% compliant.
- A Mac with no known macOS version ("Unknown") is left out of the Overview's macOS distribution, the Security Posture table and donut, and the report's OS table and chart, instead of counting as a version.
- The Protect screen showed "Unknown OS" for every computer because jamf-cli sends the version as three numbers; it now shows the version. The workbook's Protect tab is unchanged.
- An iPhone or iPad with no passcode set no longer counts as passcode compliant, though Jamf calls it compliant when no profile requires one. This redefines the mobile passcode figure (`mobile_passcode_pct`): an alert rule on it may fire once, and Trends mixes the two definitions across the change.
- The macOS-current share (`osCurrentPct`) in the daily summary now leaves Macs with no known version out of both its count and its total, so it changes on fleets that have such Macs.
- The HTML report's patch chart no longer draws titles Jamf reports as \"N/A\" as 0%.
- Jamf Protect alerts that are Resolved or AutoResolved no longer count as open: the Protect
  screen's High Alerts tile and Open Alerts by Severity card, the HTML report's Protect alerts
  section and the workbook's Protect Alerts and Threat Overview colours count New and InProgress
  alerts only. The HTML list shows each alert's status and says how many closed alerts it left
  out. An AutoResolved alert that reopens counts again from the next collect. (#305)
- The DDM screen's Declaration failures tile counts invalid declarations only, so a fleet of
  inactive declarations no longer reads as failures in red; inactive and mixed show neutral, and
  the "DDM enabled" label is easier to read. (#305)
- A backup's `manifest.json` records Jamf Pro's object counts per resource folder under
  `products.pro.object_counts`, as it already did for Jamf Protect (#305).
- The Cover tab listed tabs the workbook did not have (Environment Stats, the Platform tabs)
  and showed "(Function)" in place of seven descriptions (#305).
- A custom EA percentage tab counted a blank value as a row graded OK, and a value that is not a
  number as 0 and OK; a version tab graded a blank Outdated; a boolean tab's share counted blanks
  as failing, so three of three passing Macs read 75% (#305).
- The Software Installs tab listed only versions, every count 0, and EA Coverage had no Mac
  name on its rows: both read keys jamf-cli does not write (#305).
- When the compliance figure is the estimate built from FileVault, SIP, the firewall and
  Gatekeeper rather than a benchmark's results, the Overview card, its detail, Trends and the
  Customize Overview list now call it "Compliance (4-control proxy)" instead of the benchmark's
  name. Trends says "Not comparable" when there is only one figure to compare, or when the
  newest figures were measured differently (the Security Score's factors, the proxy against a
  benchmark, patch compliance's definition), where it used to say "No change". The Overview
  cards and their detail now do the same for compliance and patch compliance, and the AI
  insights no longer compare across those changes. (#305)
- **Diff Selected** on the Backups screen is now off when one of the two backups has no Jamf Pro
  part, instead of failing after the click. (#305)
- The Jamf Protect screen showed "Unknown OS" for every computer: jamf-cli sends the macOS version
  as separate numbers, which are now read. Its Jamf Pro match card counted a Mac twice when two
  Protect records matched it; each Mac now counts once and the card says how many records repeat
  one. The daily summary's Protect match share counts each Mac once too. (#305)
- Setup's last step no longer strands you after a first report that worked. Once it finishes, the button reads **Open Overview** and the Skip card goes away; before, a workspace added from the Add sheet stayed on the step with only **Skip & finish setup** to leave by. A Jamf School setup is no longer told its profile did not validate: its Connect step is the check.
- A new workspace starts close to empty. Setting one up from an existing jamf-cli profile, or with Initialize, copied the whole example configuration: seven example security agents, seven example extension attributes and mSCP compliance columns no tenant has, so the EDR card read "--" and the Overview named a benchmark that was not there. It now gets the same short config.yaml as onboarding, and agents, extension attributes and compliance are set up from the app.
- A Mac that enrolled but never sent Jamf Pro an inventory (no Jamf binary yet) no longer reads as FileVault, SIP and firewall off and Gatekeeper on. It still counts as a Mac, reports no security control, and is left out of the compliance figure and the stability index; its Device Security State row is blank. It now counts as stale (never checked in) in the daily summary, Active Computers and the Check-in Health sheet, as it already did on Computers. A control no Mac in the fleet has reported shows a dash instead of 0%, and an alert rule on that control does not fire until a Mac reports it.
- The Add sheet checks a Platform API profile's ID before adding one jamf-cli already holds, as
  Connect new does, so a profile it would have refused can no longer be added from the list.
  (#305)
- Copied `jamf-cli config remove-profile` commands work for a profile name that starts with a
  dash. (#305)
- A merge copies only the scheduled backups the target would keep, so the target's next scheduled
  backup no longer deletes its own oldest ones; a copied status file no longer replaces the
  target's open attention items; and when both workspaces were excluded from a schedule, running
  that step again keeps the target excluded. (#305)
- Snapshot retention now also runs for Jamf School and Jamf Protect-only workspaces. (#305)
- In French, a jamf-cli update whose brew, tar or unzip step ran past its time limit could crash
  the app while it wrote the message.
- HTML and period reports, Fleet Drift and other dates the app writes or reads back no longer follow
  the Mac's language or calendar. A report on a Mac set to Japanese read "午後9:52"; on a Mac using
  a Buddhist or Japanese calendar, a fixed date could also read a different year. Report times now
  use one English format everywhere, so a report on a UK Mac reads "Nov 1, 2026" instead of
  "1 Nov 2026". (#305)
- On the Generate sheet, "CSV folder" and the template names, descriptions and audiences are now
  translated, and the Reports title in Japanese no longer reads "date generated". Reports keep the
  English template names. (#305)
- `jamf-reports generate --output` naming an existing folder now stops with an error. It used to
  replace the folder with the workbook, deleting what was in it.
- Jamf School workbooks now follow `output.keep_latest_runs` and move older runs to the archive, as
  Jamf Pro workbooks do.
- A cancelled or failed Jamf Pro backup no longer leaves its unfinished files in `backups/`.
- A cancelled jamf-cli call can no longer crash the app. `jamf-reports generate` on Jamf Pro dates a
  run that crosses midnight by its start, as every other entry point does.
- Shared logs and diagnostic bundles now remove the names of connected logins such as Jamf Protect,
  not only the workspace's own.
- On shared storage, a backup folder a peer planted no longer earns Jamf Pro backups before the
  storage choice: this Mac must have its own record of a backup schedule succeeding.
- `jamf-reports verify` no longer lets a timestamp token's certificates trigger a network fetch.
- Hovering the Trends chart redraws only its card. Removing a row on the Config screen keeps the other
  rows' edits with them. Overview reads another Mac's claim once a minute off the main thread, and
  searching School Devices no longer re-sorts the whole fleet on each keystroke.
- Generate no longer refuses with "A refresh is already running" when nothing shows one running.
  The automatic refresh and Device Lookup's refresh now appear in the status bar and in Run
  History, as do the collects behind Generate and first-time setup, and the Generate sheet says
  what is running (a collect, a report, a scheduled run or a jamf-cli update) and turns Generate
  off until it ends. A refresh that finishes with the data still out of date now backs off,
  instead of starting again each time you return to the app, and a Jamf School workspace no
  longer reads as out of date right after a collect. (#368)
- The HTML report's Purchase cohorts section now shows data. Collect never asked Jamf Pro for the
  Purchasing section, and the report looked for a field Jamf Pro does not have, so the section was
  left out on every workspace. It now groups Macs by the year of their PO date and says how many
  Macs have one. Only the PO date is saved in the snapshot; price, PO number and vendor are not.
  An earlier note here that Jamf Pro's API has no purchasing data was wrong. (#305)
- Finishing a collect, report or backup no longer freezes the window while workspace permissions
  are checked. Run History opens and switches runs without freezing too, and launch no longer waits
  on the once-per-version workspace check. (#305)
- Policies & Profiles keeps the most severe findings when a workspace has more than 100. A
  Critical finding past the 100th row used to be left out of the table. (#305)
- A Jamf School report that leaves a tab out for want of data now says so in plain words
  (`[skip] Blueprints: No cached school snapshot found for: school-blueprints`) and in the run
  log, as a Jamf Pro report does, and a few archive and summary warnings no longer print a raw
  error value. (#305)
- The Jamf School workbook's Device Inventory, OS Versions, Device Status and Stale Devices
  tabs and its Users tab no longer count devices and users in School's trash, as the Devices
  screen never did, so those counts are lower than before on a tenant with trashed records.
  Device Status shows the trashed devices on a line of their own. (#305)
- A Jamf School collect that runs past midnight now dates its summary by the day it started, as
  a Jamf Pro collect does. (#305)
- A collect-and-report run that crosses midnight, scheduled, from Generate or the command line,
  now keeps the one summary dated the day it started, instead of adding a second one from cached
  data, and its metric alerts judge that summary by the same day instead of skipping it as old.
  (#305)
- A profile on the retired `apigw.jamf.com` gateway is now refused up front, with the fix, in
  setup, Update credentials, Add environments, Start a connection and when existing jamf-cli
  profiles are adopted, instead of failing at the first collect. (#305)
- Adopting existing Platform API profiles now checks each one's environment or tenant ID: a
  wrong ID or a tenant with no Jamf Pro is refused with the reason, and a missing permission or
  an unanswered check shows a note and continues. (#305)
- Setting up an existing profile from the Add sheet now keeps the connection check's note, such as
  a missing permission, in the message shown after it finishes, instead of losing it when the
  profile leaves the list. (#305)
- A scheduled backup that skips Jamf Pro on shared storage and has no Jamf Protect part to keep
  no longer leaves an empty backup folder behind, and the run now marks as its own Mac's only
  the folder it wrote, never a newer folder another Mac added to the shared workspace. (#305)
- Config Doctor now warns when the notification webhook points at a host that is not a known
  Microsoft Teams, Power Automate or Slack webhook host. It shows the host only, and the app
  still sends. (#305)
- Data Sources › Connection health now says when a profile's credential is an
  environment-variable reference, which the app cannot use because it starts jamf-cli with a
  clean environment, and points to a keychain or file reference instead. (#305)
- The HTML report now says "dashboard page could not be read" when the jamf-cli dashboard page
  is there but cannot be opened (a link, a folder or a read error), instead of "not collected
  yet", and logs a warning. (#305)
- VoiceOver and Reduce Motion fixes: score cards say whether a change is better or worse (a
  falling stale count reads "down, better"), the Adopt EAs sheet no longer closes itself and
  announces its result, animations stay still with Reduce Motion on, page titles follow text
  size and read as headings, and loading spinners are named. (#305)
- The `jamf-reports` command-line tool now adds a warning from `collect`, `generate` or `html` to
  "Needs attention" in the app, as a scheduled run does, and clears it when a later run passes
  the check. (#305)
- A scheduled run that is skipped because the profile belongs to another product now shows in
  Run History with the reason, and the schedule's last run reads as a warning, not a success.
  Automation still shows it as failing with the reason. (#305)
- When the background item cannot record that a wake was turned away, or cannot read that
  record, it now logs a warning naming the file instead of staying silent. (#305)
- A custom `XDG_CONFIG_HOME` is now honoured when the app or the `jamf-reports` command sees it
  (an app opened from the Dock does not inherit a shell `export`): the app starts jamf-cli with
  it and reads the profiles in `$XDG_CONFIG_HOME/jamf-cli/`, so both agree on which profiles
  exist. (#305)
- When the login keychain is locked, a failed run now says so and tells you to unlock it
  (Keychain Access, or `security unlock-keychain`), instead of showing jamf-cli's raw error or
  asking you to re-authenticate. (#305)
- A Jamf School or Jamf Protect source refused for a missing permission is now named as such in
  Run History and is not retried every hour, as a Jamf Pro source already was. (#305)
- Run now and the background item stop the jamf-cli call they are waiting on when they give up
  after six hours, so a stalled call no longer keeps running beside the next scheduled run.
  (#305)
- A scheduled run started by an outside scheduler, and the included command line, now give up the
  same way after six hours: the jamf-cli call is stopped, the Run History of the workspace the
  run was for says why, and the run ends. A jamf-cli call that ignores the first stop signal
  while the app is exiting is now force-stopped too. (#305)
- A scheduled run behind a proxy now uses the HTTPS proxy and bypass list set in System Settings.
  The background item starts without a shell, so it had none; a proxy with a user name is skipped
  with a warning. Collects started from the app do not read the System Settings proxy; an app
  opened from Finder has no proxy variables.
  (#305)

### Security

- A workspace merge now re-checks its journal folder before every journal write and removal, and
  refuses a source workspace that has become a link. Snapshots, backup manifests, the device
  cache and config.yaml backups are installed without following a link at their name, and
  `jamf-reports scaffold --out` no longer removes other tools' leftover temp files from the
  folder you chose.
- Config Doctor and the Add sheet no longer ask jamf-cli for a Jamf Pro address as a login another Mac named in `profiles.jamf_pro`, and saving the webhook, report folders or logo now confirms exactly what this Mac wrote, so a peer's copy that lands just after is still flagged for confirmation.
- Shared logs and diagnostic bundles no longer carry your report file prefix, other workspaces' names past the first 200 folders, or the Extension Attribute names in a `_csv` report folder's listing. Copying a schedule's live output is now redacted like Run History's, and an error logged by the tips setup stays private.
- A planted file in a shared workspace can no longer crash every collect with an absurd device count
  (overview, inventory summary, patch summary, security report, policy status or update status),
  and mobile snapshots a peer Mac on an older build writes with lost-mode text are cleaned on later
  collects too. Config Doctor no longer names this Mac's other workspaces for a login a peer wrote
  into a shared config.yaml and this Mac has not confirmed.
- A file another Mac writes into a shared workspace can no longer stop this Mac collecting: a
  source's last run or timeout dated in the future, a device-scan progress file with impossible
  counts, or a future-dated empty device list now reads as no record, so the source is collected
  as usual instead of held, skipped or crashing the scan.
- Run History and the schedule list now take a run's Partial status from the run's own log
  only, so a file another Mac drops into a shared workspace can no longer make a partial run
  read as clean. (#305)
- Snapshot readers now refuse a snapshot folder that has been replaced by a link, so a Mac
  sharing the workspace cannot point a report at another folder on this Mac. (#305)
- New snapshots no longer hold account names and contact details that no screen or report
  reads: local account names and last-logged-in usernames on Macs, FileVault-enabled user names,
  real name, phone, position and room, the management account's username, Shared iPad user
  lists, usernames in the app and profile status device rows, and the administrator and
  organization contact fields of an Automated Device Enrollment instance. The cached copy of a
  Device Lookup is reduced the same way. Username and email stay, because Offline Outreach uses
  them. An organization that wants the names kept sets `jamf_cli.keep_account_names: true`; on
  a shared folder that setting must be confirmed on each Mac in Config Doctor before it applies
  there, so one Mac cannot switch it on for another. Snapshots saved by earlier builds are not
  rewritten. (#305)
- On a shared workspace, another Mac's files can no longer stop this Mac's scheduled runs or
  weaken what it reports:
  - A daily summary with an impossible Jamf Protect or Security Cloud match count is refused,
    rather than crashing Config Doctor and every scheduled run. A summary dated in the future
    is no longer read as the newest.
  - The switches that let a Jamf Pro or Jamf Protect backup go to synced storage now take effect
    only once you have confirmed them on this Mac. Before, a quick change to config.yaml could
    slip an unconfirmed "yes" past the check.
  - A timestamp server address in config.yaml is hidden in shared logs only when it is a real
    host name, so it can no longer hide a word such as "partial" and its `[partial]` marker.
  - Setting up a workspace, or `jamf-reports scaffold --out`, confirms on this Mac only the
    values it wrote. A config.yaml another Mac put in its place straight after is not confirmed.
- A CSV folder run no longer deletes a folder of yours that has the same name as the CSV folder
  (`Q3_csv` beside `Q3.xlsx`). It replaces only a folder that holds nothing but CSV files;
  otherwise it leaves the folder alone and logs `CSV folder not written`.
- `jamf-reports verify` no longer accepts a timestamp whose signing time has an exponent in its
  fraction of a second, which could print a date years off.
- If a file cannot be put back after a failed save on a network share, the earlier copy is kept
  as `<name>.recovered-<time>` and logged, instead of under a hidden name the next day's cleanup
  deletes.
- Copying a Backups diff now also masks passwords, secrets and tokens in plain-text values, such
  as a configuration profile's payload or a `key: value` setting, not only in JSON.
- A diagnostic bundle's `config.yaml` now keeps only keys, booleans, numbers, dates and fixed
  settings such as the webhook provider, retention mode and control levels as written. Every other
  text value, such as a sheet, extension attribute, agent, profile or folder name, is replaced by
  its length (`<string 14 chars>`), whatever the Keep usernames option says.
- The SOFA feed is read up to 8 MB; a bigger answer counts as a failed fetch and the cached feed
  stays in use.
- Saving an HTML report, or choosing a folder on the Generate sheet, refuses system and
  credential folders, as the PDF and CSV exports already did.
- Settings offers the `sudo` command for the command-line tool only when the app is in
  /Applications; otherwise it asks you to move the app there first, so the shared link never
  points at a copy your account can change.
- A jamf-cli update refuses a download whose archive holds a link, and jamf-cli, Homebrew and
  the archive tools started without `TMPDIR` use your own temporary folder, not `/tmp`.
- `jamf-reports verify` says only what it can show:
  - A manifest that lists no files fails.
  - A file named after the run that the manifest leaves out is reported as `EXTRA`.
  - A valid timestamp always comes with a note that it shows when the manifest existed, not who
    wrote it.
  - It warns when the timestamp is more than five minutes from the manifest's own time.
- A merge resumes only when this Mac started it, and every path in a merge plan must lie inside
  the workspaces folder. A merge plan found in a shared folder that this Mac did not start offers
  Start over only, which moves the two files aside and runs nothing. The source's per-Mac pin is
  removed after the move, not before. (#305)
- The Platform API and Jamf Protect profile names in a shared config.yaml are checked where they
  are used: a name is used only when it is the one you confirmed on this Mac, so a name a peer
  wrote and then reverted while a run was loading is not run. A Jamf Protect profile that names
  the workspace itself waits for a Confirm the first time this Mac sees it. (#305)
- Shared logs and diagnostic bundles now also hide the IDs of the Platform API and other
  connected profiles, and a connected profile named like a log word (`partial`) no longer
  hides that word. (#305)
- Shared logs, copied logs and webhook failure cards now hide the names of the other workspaces
  on this Mac. (#305)
- A scheduled run behind the System Settings proxy no longer leaves the proxy's host name in
  copied or exported logs and diagnostic bundles when jamf-cli's errors name it.
- A webhook that answers with a redirect to another host now fails, with the HTTP status in the
  log, instead of the app following the redirect with the report data.
- The unified log (Console.app, `log show`) now shows `<private>` for profile names, paths and
  error text the app logs; the in-app log viewer and exports are unchanged. In a signed release
  the background item's launch agent is also restricted to this app's own signature, so launchd
  will not start a different or altered executable in its place.
- Report runs now write a manifest beside their files with the SHA-256 of each workbook, HTML,
  PDF and CSV file they wrote (chart images and the period and fleet reports are not listed),
  and `jamf-reports verify` checks a run against it, including files added afterwards. Set
  `output.timestamp_authority` to have each manifest timestamped by an RFC 3161 authority:
  only the manifest's hash is sent, and on a shared workspace each Mac sends only once the
  address is confirmed there. A failed timestamp is a warning, never a failed run.
  `jamf-reports verify --signer-sha256 <hex>` also fails a run with no timestamp, or one signed
  by any certificate other than the authority's you name. (#305)
- Shared logs and diagnostic bundles now mask international phone numbers written with spaces,
  dots, hyphens or parentheses, such as `+44 20 7946 0958` and `+1 (415) 555 0132`. (#305)
- Mobile device snapshots saved by earlier versions no longer keep lost-mode phone numbers,
  locations or messages: the first refresh after updating removes them. (#305)
- A Jamf Pro backup holds LDAP, SMTP and API-client configuration and scripts that can contain
  secrets, so on storage other Macs reach it is no longer written without the organization's
  decision. Each Mac confirms the choice once before a shared `config.yaml` can turn it on;
  turning it off applies at once. A value the app cannot read as true or false, a `config.yaml`
  that does not decode, and a folder another Mac marked as not shared all keep Jamf Pro out. (#305)
- A link another Mac plants in a snapshot folder no longer hides behind "no cached snapshot" in a
  failed collect or makes a data kind look freshly collected, and a failed collect refuses a
  snapshot folder that is itself a link, with a warning. A snapshot named or touched for a date
  far in the future, a manifest or a sync conflict copy no longer keeps a data kind looking
  fresh, or makes Generate skip its collect. jamf-cli's config file, which
  `XDG_CONFIG_HOME` can move to a folder anyone can write, is now read with a size limit
  everywhere, including the diagnostic bundle and Start a connection. (#305)
- Snapshots, daily summaries, status files and the device cache another Mac can write are now
  read with a size limit, and a link, a pipe or an oversize file in their place is skipped with a
  log line naming it instead of freezing the app or a report run. A screen whose newest file
  cannot be read now says so, where it used to show "not detected" or zero. (#305)

## [2.11.0] - 2026-10-27

2.11.0 brings Jamf School workspaces up to Jamf Pro's: their own Devices screen, daily summaries
and history in Trends, and, as experiments, Jamf Protect and Platform API access for blueprints.
A Jamf Pro backup now includes Jamf Protect. Warnings you need to act on show as "Needs
attention" until the next run's check passes, and notifications can send a daily heartbeat.
Extension Attribute sheets come from what jamf-cli collects, so a workbook no longer needs a CSV
export. Scheduled runs and backups now need jamf-cli 1.29.0 or later. On a shared team folder,
the app no longer follows links or reads pipes another Mac could plant.

### Added

- A configuration profile can now turn AI off or limit it to on-device models with the
  `AIPolicy` key (`off` or `onDevice`), whatever each workspace's config.yaml says. See
  `application_management/` for every key an organization can manage. (#284)
- Jamf Protect now works with a Jamf School workspace (experimental): connect it from Data
  Sources and Protect is collected after each School collect, gets its own Jamf Protect screen,
  matches Protect computers to Jamf School Macs, and adds its tabs to the School workbook. It is
  not backed up, as a Jamf School workspace has no backups. (#284)
- Jamf School setup can also save Platform API access for blueprints (experimental): turn on
  "Do you also have Platform API configured for Jamf School?" and enter the region, tenant ID,
  client ID and secret, or add them later from Data Sources. The app checks them once and says
  if the tenant ID or a permission is wrong. Updating a School profile's credentials no longer
  removes Platform API access it already has. (#284)
- Warnings you have to act on no longer stay in the run log only: a webhook that rejected a card,
  a Jamf Protect backup that was skipped or incomplete, a Jamf School collect with no devices, an
  unreadable Extension Attribute snapshot, a large Fleet Drift change and a mobile device list
  that could not be saved now show as "Needs attention" in the health strip, with a button to the
  screen that fixes it. Each clears itself once the next run's check passes, and Dismiss hides it
  on this Mac until it clears and happens again. (#284)
- A Jamf Pro backup now also backs up Jamf Protect when Protect is connected to the workspace.
  On shared storage it is skipped by default, since the files hold action configurations with
  request headers and data-forwarding settings; if your organization's storage policy allows
  it, turn on "Back up Jamf Protect in this folder" on the Backups screen
  (`protect.backup_on_synced_storage`). On a shared folder each Mac confirms the setting once.
  (#284)
- Notifications can send a daily heartbeat: with `notify.heartbeat: true`, or the new "Send a
  daily heartbeat" switch under Notifications, the background item posts one short card a day
  per workspace saying it ran, with the newest summary's date unless detail is minimal; Run now
  sends none. Alert on a day without a card to notice a Mac or background item that stopped.
  Off by default. (#284)
- **Groups & Searches** now shows how many members each group has, its description, and flags
  empty groups and groups no policy or profile uses (from the Health Audit's **Analyze
  Groups**), with a summary row that also counts policies with no scope. Saved mobile
  searches spell out their criteria, and the list is no longer cut off at 30. All of it comes
  from data the app already collects.
- **Adopt EAs** on the Extension Attributes screen (and Data Sources) lists the Extension
  Attributes jamf-cli already collected, with a guessed type for each, and adds the ones you
  pick to `config.yaml` as tracked EAs or Security Agents. No CSV is needed. Importing a CSV
  export is now a one-time option inside the same sheet: you pick the file, and it is read
  once rather than from `csv-inbox`.
- Custom EA sheets and the EA Warnings sheet now come from the extension attribute values
  Jamf Reports collects, so a workbook no longer needs a CSV export for them. The EA Warnings
  sheet says whether an EA is missing from Jamf Pro or defined with no values, and Config
  Doctor reports the same.
- **Protect** now shows which Protect computers match a Jamf Pro computer (by hardware UUID or
  serial number, never by name), which have no Jamf Pro record, and which Jamf Pro Macs have no
  Protect record.
- **Devices** on a Jamf School workspace lists the devices Jamf School manages: name, serial,
  model, OS, managed, supervised and last check-in, with counts by platform, filters for
  managed, unmanaged and stale devices, and a search. Devices waiting in Automated Device
  Enrollment are listed below them.
- A Jamf School workspace now builds Trends history: each collect that reads its devices saves
  a daily summary of Macs, mobile devices and stale Macs, and Trends charts them.
  The first collect after the upgrade also fills in earlier days from the Jamf School device
  snapshots already on disk, so Trends starts at the workspace's first collect. (#284)
- Experimental: a Jamf School workspace whose profile also has Platform API fields collects its
  blueprints and writes a Blueprints tab (name, state, last deployed, created, updated). Without
  those fields Data Sources shows the source as skipped and says how to add them.
- A Jamf School workspace now builds Trends history: each collect that reads its devices saves
  a daily summary of Macs, mobile devices and stale Macs, and Trends charts them.
- The workbook's Compliance Rules sheet has a Rule ID column at the end; the other columns are
  unchanged. (#284)
- Trends now follows mobile devices as well as Macs, on Jamf Pro and Jamf School workspaces:
  managed, supervised, stale and on-current-OS mobile devices, plus passcode, data protection
  and jailbreaks where Jamf Pro reports them. Macs and mobile devices are always counted apart,
  and a figure a product does not report is left out, not shown as 0. Alerts can watch the new
  figures. (#284)
- A Jamf School collect now also reads the SOFA feed of current Apple OS releases, as a Jamf Pro
  collect does, so a School workspace can say which Macs and mobile devices are on the current
  OS. Add `sofa` to `jamf_cli.collect_skip` to leave it out on a network that must not reach
  sofafeed.macadmins.io. (#284)
- The Jamf School workbook has a Trends tab with one row per day, Macs and mobile devices in
  their own columns. The other School tabs are unchanged. (#284)

### Changed

- The command an empty screen suggests can now be selected and has a copy button. Every empty
  screen now suggests a `jamf-reports collect` command for the tiers that fill it; eight of them
  suggested a `jamf-cli` command instead, which prints to the terminal and never fills the
  screen. (#318)
- Jamf Reports now needs jamf-cli 1.29.0 or later to collect or back up, on every run, not
  only for full support. An older jamf-cli stops the run with a message saying to update it;
  Settings says the same. (#226)
- A scheduled run that fails the same way again posts its failure card once a day per schedule and
  profile, not on every hourly retry; a different failure still posts, and a card that could not
  be sent is tried again. (#284)
- Setting up a workspace from the onboarding wizard now asks, on the last step, whether to run
  automatically (on by default, same choice as when adopting existing profiles) and offers an
  optional Teams or Slack webhook, also when setup was started from demo mode. Finishing with
  the box ticked turns on the daily collection; before, a new workspace had no background item
  until you opened Automation. An existing automation setup is never switched off or changed.
- **Settings › Add connection** and the workspace menu's **Add workspace or product…** now open
  one **Add** sheet, which replaces Add workspace, Add Jamf School workspace and the Jamf
  Pro-only setup they started. Choose a new Jamf Pro, Platform API or Jamf School workspace, or
  add Jamf Protect to the current Jamf Pro workspace. The sheet also lists the jamf-cli profiles
  no workspace uses, including ones made in Terminal since the app started (**Re-check** reads
  them again), and sets one up or adds it to this workspace with a click.
- The Devices screen is now **Computers**, matching Jamf Pro's naming, and Mobile Fleet is now
  **Mobile Devices**. Your saved sidebar choices and export file names are unchanged.
- The sidebar's **Fleet** group now sits right under Reports and holds Computers, Mobile Devices,
  Device Lookup, Jamf Protect and Groups & Searches, so computers and mobile devices sit side by side.
- The HTML and PDF reports say **computers** where they mean Macs (the security tiles, the
  intervention group, the non-compliant list and the computer tables) and keep **mobile devices**
  for the mobile section. Workbook sheet names are unchanged, so tools that read them still work.
- **Fleet Drift** now compares the collected inventory from two different days, so it no longer
  needs a CSV export. It lists Macs that joined or left, macOS changes, and Macs that became or
  stopped being stale under your stale settings. The "Compliance Changed" section is gone from this
  sheet, since collected inventory carries no per-Mac compliance count. Until a second day of
  inventory has been collected, the sheet is left out.
- **Computers** no longer merges a CSV dropped in `csv-inbox/`; it shows what jamf-cli collected.
  The Failed Rules line in a Mac's detail panel and the failed-rules part of the Security filter
  are gone with it, since only a CSV supplied them.
- A Mac's risk rating now counts it as stale by your stale settings (`stale_device_days` and
  `stale_basis`) instead of a fixed 30 days, so Computers, the Priority filter and the risk pill
  agree with the stale counts elsewhere.
- `branding.logo_path` now puts the logo on the first tab of the workbook. It used to sit on the
  CSV-based tabs only.
- **Fleet Overview** shows the workspace selected in the sidebar, with its issues, stability
  trend and summary details, instead of a card for every workspace. Two workspaces can be
  different Jamf Pro servers, so their figures are no longer averaged or listed together on one
  screen; switching the workspace in the sidebar changes what it shows. Figures across
  workspaces stay in the report-group fleet CSV and workbook.
- On a Jamf School workspace the Automation screen's Data Freshness card describes School's
  daily collect and says the weekly deep scan applies to Jamf Pro workspaces only.
- A Jamf School workspace no longer shows Jamf Pro parts it has no data for: Fleet Overview,
  the Health Audit option and the `summary.json` line in Generate, the Agents, EAs, Platform API
  and Scoring tabs in Config (Thresholds keeps only the stale threshold), and the Extension
  Attributes card in Data Sources. Generate lists the School workbook's own tabs, and Settings ›
  Sidebar Visibility lists only the tabs the workspace has.
- The **Overview** on a Jamf School workspace now shows School's own data: device counts by
  platform, managed, supervised and stale devices, and each count Jamf School reports (users,
  classes, apps and the rest). It used to show the Jamf Pro cards with nothing in them. Its
  Getting Started list ticks off the collect step after a School collect and no longer asks you
  to track Extension Attributes.
- A Jamf Protect backup now runs even when the Jamf Pro backup fails, so Protect is still backed
  up. That backup is marked on the Backups screen and is not offered for a diff; the run still
  reads as failed. (#284)
- A backup whose Jamf Protect part failed is kept only until a newer backup's Protect part
  completes, so a Protect failure that repeats no longer stops old backups from being removed.
  (#284)
- **Add workspace or product…** now says when a Jamf Pro login reaches the same server as a
  Platform API workspace you already have (or the other way round), as adopting existing
  profiles does, so one fleet is not set up twice. (#284)
- Workbook sheets and screens that count Macs only (Security Posture, Executive Summary,
  Check-in Health, Active Devices, Patch Summary Dashboard, Extension Attributes and the Fleet
  Size Trend chart) now say **Total Computers** instead of **Total Devices**. Counts that include
  mobile devices, such as OS Updates and Jamf School, still say devices. (#287)

### Fixed

- Trends' **Managed Devices** is now **Managed Computers**: its figure and chart count Macs
  only, where before the figure counted Macs and the chart also drew mobile devices. Mobile
  devices have their own **Managed mobile devices** series. Device-count charts now scale to
  the data, so a small fleet no longer sits flat at the bottom of a 0–1,000 axis. (#284)
- The `jamf-reports` command run through its `/usr/local/bin` link now reads the app's
  settings and configuration profiles, including the workspace location. (#284)
- Every setting a configuration profile manages is now locked in the app and says so, and
  the app no longer writes over it; Workspace location no longer reports a change it cannot
  make. (#284)
- The bundled debug-logging profile now uses the layout macOS reads, and Settings › Logging
  shows when a profile sets logging for the app. (#284)
- Settings › Logging's two switches are gone: they wrote a per-user file macOS does not read,
  so they never changed what was logged. The panel now shows the profile's settings, the
  bundled profile, and the `sudo log config` commands an administrator can run on one Mac.
  (#284)
- Connecting Jamf Protect or Jamf School no longer changes jamf-cli's default profile: jamf-cli's
  setup makes the new profile the default, and the app now puts the previous one back. (#284)
- Connecting Jamf Protect or Jamf School now tries the credentials with one read before the
  connection is saved, so a wrong client secret or API key shows at setup instead of at the
  first collect. (#284)
- A Platform API profile that also has Jamf Security Cloud set up on it (`security setup` run on
  the same profile) is a Jamf Pro workspace again instead of being hidden. (#284)
- VoiceOver can reach the Retry and action buttons on empty and error screens, and more controls
  have names. (#284)
- A webhook that answers with an error now shows in the log as an error with the HTTP status,
  and the "notification failed" lines for the run digest, failure card, metric alert, overdue
  digest and heartbeat say why. (#284)
- A backup of a workspace whose config.yaml does not decode now says Jamf Protect was not backed
  up, with the reason, instead of leaving Protect out silently. (#284)
- A Jamf Protect backup that exits cleanly but exported nothing now reads as Partial, not as
  backed up with 0 objects. Retention still prunes those backups, so a Protect tenant with
  nothing to export does not keep every scheduled backup. (#284)
- A Mac that is on only part of the day now gets its daily summary. A daily collect runs at
  its scheduled time, or, after the Mac was off or asleep, at its first background check after
  waking, and that run is the day's run, so the scheduled time does not repeat it. A failed run
  is retried that day, until midnight. Run now never moves or cancels the scheduled run. (#284)
- A collect that has not produced today's summary after its three retries keeps retrying
  every hour until midnight, so a laptop that was off the VPN until the afternoon still gets its
  day; Jamf School workspaces too. It stops after the three retries when every source failed in
  a way another try repeats (a missing permission, a command the profile's API refuses), and the
  weekly deep scan does not retry for the summary. A collect that stood down because another
  Mac collected recently is retried the same way while today's summary is missing. (#284)
- A scheduled collect whose `config.yaml` exists but does not decode now fails with the decode
  error in Run History, instead of a Jamf School profile being skipped as "not a Jamf Pro
  profile" with no error; a scheduled backup still runs, with a warning. The failure card and the
  overdue digest can still be sent, because they read the `notify:` block on its own. (#284)
- A scheduled run stopped by a jamf-cli below the supported minimum now posts a failure card, and
  a run skipped because the profile belongs to another Jamf product posts one a day. (#284)
- A scheduled run that outlasts the six-hour lock limit now ends the background item, instead of
  leaving a stuck jamf-cli call running beside the next run. (#284)
- Jamf Pro commands no longer run against a Jamf School, Jamf Protect or Jamf Security Cloud
  login, or an organization-level Platform API profile. Collect, scheduled runs, health audit,
  group analysis, backup, backup diff and device lookup stop with one line naming the product,
  instead of a failed jamf-cli call. Generate with Include Health Audit ticked skips the audit
  for the School template. A scheduled run on such a profile is skipped rather than retried or
  counted as a failed run, posts one failure card a day when notifications are on, shows as
  failing in Automation with the reason instead of overdue, and `schedules add` refuses it.
- A Jamf Protect collect that fails after a successful Jamf Pro collect now marks the run Partial
  in Run History instead of reading as a clean run.
- A Jamf Pro collect that fails as a whole (dead credentials, every call failing) no longer
  stops Jamf Protect from being collected; Protect runs and the run still reports the Jamf Pro
  failure. (#284)
- A blank `protect.profile`, or one that names a Jamf Pro, Jamf School or Jamf Security Cloud
  login, now skips Jamf Protect with one warning line in collect, backup and the dashboard,
  instead of a Protect failure on every run. Config Doctor warns about the second case, and Data
  Sources lists the Protect commands as skipped. (#284)
- The workbook no longer keeps Protect tabs from old data after Protect is turned off. (#284)
- A schedule whose last success was recorded while the Mac's clock was set ahead is retried
  after a partial run, instead of waiting until that date. (#284)
- Importing a CSV in the Adopt EAs walkthrough no longer freezes the window while a large file
  is read, and a file that cannot be read now says why (not UTF-8 text, too large, a link).
  (#284)
- The same-day retry of a scheduled run no longer repeats for a Jamf Protect or Jamf School
  source that failed for a reason a retry cannot fix (a missing permission, a command the
  profile's API does not serve), or for a Protect collect that could not start. (#284)
- A scheduled run's same-day retry after a partial run now collects again instead of reporting
  "already collected today" and counting as a success.
- A Jamf Protect or Jamf School source that fails to collect now makes the run read as Partial,
  with a failure recorded for it, instead of a clean success.
- A collect that runs past midnight now dates its summary by the day it started, so the next
  day's scheduled collect is no longer skipped.
- A scheduled run that stood down because another Mac held the workspace is now retried later
  the same day.
- A background-item start time stamped in the future no longer stops that schedule from running.
- The OS-current share can no longer read above 100%.
- A damaged failure-count file no longer crashes the next collect.
- Run now no longer ends the background item's run when the app is quit while it streams.
- A setting in `config.yaml` written as `Don't stop # note` now reads as the text before the
  comment, instead of keeping the comment as part of the value.
- Saving a value that contains a line-break character other than a normal new line no longer
  splits that setting across two lines in `config.yaml`; the character is saved as a space.
- Saving **Config** no longer adds the report and archive folder settings to a `config.yaml`
  that never had them, so a shared workspace does not ask you to confirm a folder you did not
  change. A failed save no longer leaves a temporary copy of the file beside it.
- Settings → Intelligence now keeps a dated backup copy of `config.yaml` before it removes
  the retired `external` and `lock_on_device` settings.
- **Check now** and the daily update check give up after 30 seconds instead of showing
  "Checking…" for as long as GitHub keeps trickling an answer, and turning the check off with a
  configuration profile takes effect without a relaunch.
- The fleet report's Security Score no longer shows a change against an earlier period when the
  score factors changed in between, since the two scores were measured differently.
- Security Posture shows a dash, no grade and "No factor had data" when no score factor had
  data, instead of 0.0 and a grade F.
- The HTML report no longer shows two different stale-Mac counts. The Devices heading now
  uses the same figure as the At a glance tile and the Needs attention list, with the same
  note about Macs that never received the Jamf binary.
- "Patch titles under 50%" in the HTML report is now worked out from the device counts, so a
  title at 49.6% is no longer rounded up to 50% and missed; a title with no devices is skipped.
- Dates are read the same way in every report. A date that cannot be read now shows as
  Unknown or a dash instead of 0 or -1 days, and a Jamf School device with an unreadable
  check-in is no longer listed as stale on the Stale Devices tab.
- A Jamf School workspace no longer shows "Auth may be expired" in Generate or "Token: not
  authenticated" in Settings. School signs in with an API key, which has no token to check.
- `jamf-reports generate` and scheduled report runs on a Jamf School workspace now write the
  School workbook. They used to write an empty Jamf Pro workbook. `jamf-reports html` now says a
  School workspace has no HTML report instead of writing an empty one.
- In `jamf-reports`, `backup` and `device` on another product's profile now print
  the reason once and exit 1, where `backup` printed it twice and `device` added "auth, or
  device not found". `backup` on a Jamf School workspace says so instead of "jamf-cli not found",
  and `schedules add --mode backup` refuses one, as the scheduled run skips it.
  `jamf-reports school-check` now refuses a workspace that is not Jamf School instead of listing
  ten missing sources and exiting 0. `schedules list` shows the mode a schedule runs, so an old
  csv-assisted one reads `jamf-cli-full (was csv-assisted)`. The command help and the
  command-line guide now cover Jamf School, Jamf Protect and these refusals.
- A new Jamf School workspace's first report now collects before it writes the workbook. It
  used to write a workbook with no sheets.
- On a Jamf School workspace the weekly scan schedule no longer collects School a second time,
  and a School collect skips sources it fetched in the last 12 hours unless you click Collect
  now, so a morning no longer leaves ten copies of each snapshot. jamf-cli's "hint:" lines no
  longer fill School run logs, and `jamf-reports school-check` lists all ten School sources.
- One Jamf School profile on the Mac no longer makes **Test connection**, onboarding's
  **Validate** and **Reauthenticate** fail for your other profiles. They now judge only the
  config file and the profile being checked. A Jamf School profile also passes **Test
  connection** again; jamf-cli 1.33.0 reports its `apikey` sign-in method as invalid.
- The health banner now reports Jamf Protect data that has gone stale or keeps failing in a
  workspace with Protect connected; before, only Jamf Pro data was checked.
- A Jamf School collect where jamf-cli cannot be started for any source now fails, as the Jamf
  Pro collect does, instead of finishing as Partial with a success exit. (#284)
- A Jamf School or Jamf Protect collect whose `state` folder is a link or otherwise refused now
  logs one warning naming the folder, instead of not recording per-source results in silence.
  (#284)
- If the mobile device list from jamf-cli cannot be read well enough to remove the lost-mode
  phone number, location and message, it is no longer saved with them in it. The previous
  snapshot stays in use and the run logs a warning. (#284)
- A Jamf School collect that gets an empty device list now logs a warning ("Jamf School returned
  0 devices") instead of an info line, so an empty tenant or a wrong login stands out in Run
  History. (#284)
- When an `ea-results` or Extension Attribute definitions snapshot exists but cannot be read, the
  report now logs a warning and lists each custom EA on the EA Warnings tab as "snapshot
  unreadable" with the reason, instead of leaving out the EA tabs and the warnings tab with no
  message. (#284)
- A custom EA date tab no longer shows "Expiring (0d)" for a date that passed less than a day ago.
  It now reads Expired, with the day count rounded down. (#284)
- The Mobile Devices supervision chart uses a blue and orange pair that color-blind readers
  can tell apart.
- The Fleet Overview stability trend and the second OS version slice are easier to see on
  the dark background, and the stability pill says Healthy, Watch or Low as well as showing
  the number.
- Workbook compliance charts and the app use the same color for each compliance band, and
  the chart legend no longer cuts long labels short.
- OS version chart colors for a macOS release without a set color no longer change between runs.
- **Fleet Drift** still lists every Mac that joined or left when the change is large, and now
  says so at the top of the sheet and in the run log, with the counts and the share of the fleet:
  a planned mass enrollment or retirement is normal, but a collect that did not finish can make
  Macs look departed. (#284)
- **Fleet Drift** no longer lists a Mac as both a new enrollment and departed when its serial
  number is on two Jamf Pro records and it has no Jamf ID; such Macs are counted in a note
  instead. An inventory collected without check-in dates no longer lists every Mac as newly
  stale: the stale sections say they were not compared. (#284)

### Removed

- The boot-drive risk factor ("Boot Drive >95% Full") is gone: only a CSV export supplied the
  boot-drive figure, and jamf-cli data has none. (#281)
- The **Columns** tab on Config, the column-mapping step in setup, the **CSV Inbox** card on
  Data Sources and the Re-scaffold and Run check buttons are gone. Reports no longer need
  column names mapped to a CSV: Extension Attributes and security agents are adopted from the
  data jamf-cli collected (**Adopt EAs**), and a CSV export can still be imported once from
  the same sheet or with `jamf-reports scaffold --csv`, which now writes only
  `custom_eas`. New workspaces no longer get a `csv-inbox` folder; files already in one are
  left alone.
- `columns`, `mobile_columns` and `charts.archive_current_csv` are no longer read. Config
  Doctor lists them as no longer read, and the next Config save removes `columns` and
  `mobile_columns` (and the next Customize apply removes `charts.archive_current_csv`) from
  `config.yaml` after keeping a dated copy of the file. A `config.yaml` that still has them
  loads as before.
- The **CSV Assisted** schedule mode is retired. A schedule that used it runs as
  **Refresh + Generate** (`jamf-cli-full`) from now on, and Run History notes that on each run.
  `jamf-reports schedules add --mode csv-assisted` is refused and names `jamf-cli-full`.
- Workbooks no longer have tabs built from a CSV export. Custom EA tabs and EA Warnings come
  from the collected extension attribute results, and `charts.archive_current_csv` has no effect.
- `csv-inbox/` is no longer read by reports. Config Doctor suggests deleting the folder when it
  holds files.
- `exceptions[].control_id` is no longer read; Config Doctor says it can be deleted. (#284)
- A workspace whose jamf-cli profile does not exist, such as one left by a setup you did not
  finish, no longer makes every scheduled run fail. Scheduled runs skip it with one warning, the
  health strip names the workspace whichever one is open, and collecting it says jamf-cli has no
  profile of that name instead of "server unreachable or jamf-cli broken". (#284)
- Teams notification cards have a colored header (green for a finished run, amber for a partial
  run or a metric alert, red for a failure or an overdue schedule, gray for the heartbeat and the
  test) and titles that say what happened, such as "Scheduled run failed — prod". Slack messages
  carry the same "Jamf Reports" label above the title. Every card ends with a line naming the
  Jamf Reports application, your organization name from Config › Output & Branding (left out
  at minimal detail) and when the card was sent. The facts a card sends are unchanged. (#284)
- Trends, Overview, Security Posture, Compliance Posture, Offline Outreach and Fleet Overview
  say "computers" where a figure counts Macs only, and counts of one read in the singular
  ("1 archived summary", "1 device"). (#287)
- Mobile Devices says Jamf Pro reports no mobile devices when a collection found none, instead
  of asking you to collect. (#284)
- OS Updates calls its totals update statuses (one per device and update), since jamf-cli
  returns one record per device per update; it no longer reads as a device count. (#284)
- The DDM screen lists declaration identifiers by how many Macs they fail on, with a device
  count for each, shows 15 at a time, and folds healthy identifiers that sit on one Mac each
  into one line. Failing ones always stay listed. (#284)
- On a Jamf School workspace, Automation hides the Jamf Pro-only deep-scan controls, Data
  Sources describes School's archives, and Sidebar Visibility names the Devices tab and no
  longer offers to hide it. (#284)
- Fleet Overview and Compliance Benchmarks show accurate title-bar subtitles, and the Customize
  Reports chart note no longer mentions the retired compliance bands. (#284)
- The Notifications card now says when notifications are on but no webhook URL is set. Nothing,
  the daily heartbeat included, was sent, and nothing on screen said so. (#284)
- A scheduled Jamf School **Refresh + Generate** run now always collects first, so its workbook
  is no longer built from data up to 12 hours old after an earlier refresh. (#284)
- The workbook logo (`branding.logo_path`) now sits beside the first tab's title instead of
  covering the title and the first rows, and keeps its proportions. (#284)
- Opening **Add workspace or product…** while a setup is part way through now asks you to finish
  it first, so a jamf-cli profile that setup already saved is no longer left unassigned. (#284)
- The **Add** sheet's buttons now name the product or profile they act on for VoiceOver, and its
  success and error messages are read out. (#284)
- The sidebar no longer re-reads summary and report files each time the pointer moves over it.
  (#284)
- OS Updates' Failed Plans table says when it lists a sample: jamf-cli looks up a random
  sample of failing plans, so "200 total" sat beside a Failing Plans tile of 3481. The header now
  reads "200 sampled of 3481". (#284)
- OS Latest Versions and the OS Currency sheet name iOS releases "iOS 27" instead of a bare
  "27". (#284)
- Setup's last step no longer calls a workspace fully set up when its profile did not validate;
  it says the first run will probably fail and where to fix the connection. (#284)
- A Jamf Pro server with no managed software updates no longer reads as two failing data
  sources. jamf-cli answers "No managed software update data found." there, which the app counted
  as nothing collected: a red banner, a Partial run and same-day retries. That answer now lands
  an empty report, and OS Updates says Jamf Pro reports no managed software updates. When jamf-cli
  printed a fetch warning first (Managed Software Update Plans turned off, a failed request), it
  is still a failure. (#284)
- A Jamf Protect tenant with nothing to export now counts as backed up. It used to mark every
  backup Partial and keep a Needs attention item open. (#284)
- When the Protect part of a backup fails, the Partial line now says how the Jamf Pro backup
  ended. Before, it always said the Jamf Pro backup was complete, even when it had failed. (#284)
- Backups held because their Protect part failed are capped at the number of backups you keep.
  While Protect kept failing, every Jamf Pro backup was kept and none was ever pruned. (#284)

### Security

- Another Mac sharing the workspace can no longer crash this Mac's runs by planting a status
  file with a huge Needs attention count. Counts read from status files are held to a sane range,
  and counting up stops at the top instead of overflowing. A status file stamped past the year
  3000 is ignored, so it can no longer hide every later update. (#284)
- The `jamf-reports` command-line tool now shows control characters in a device lookup, a log
  line or an error as `\u001b`-style text when it prints to a terminal, so a device name or a
  server error can no longer clear the screen, change the window title, write the clipboard, or
  reorder or split the line with right-to-left or line-separator characters. Output piped to a
  file or another program is unchanged.
- The webhook URL is now hidden as you type it, in setup's **Run automatically** step and on the
  Notifications card in Automation and Schedules, since anyone who has the URL can post to the
  channel. (#284)
- Shared logs and diagnostic bundles now remove the host of every server in your own jamf-cli
  configuration, Jamf Protect tenants included, however many labels the host has, and the Logging
  export removes the host and tenant IDs of every workspace, not only the active one. Which hosts
  are removed no longer depends on the workspace's config.yaml, which other Macs can edit. (#284)
- Logs shared from the app (Run History's Copy and Export, the Logging export) now replace the
  workspace's profile name, as diagnostic bundles already did. The webhook card's Profile line
  still names it. (#284)
- The Jamf School Platform API check shows jamf-cli's error text redacted and cut to 200
  characters. (#284)
- Settings › Logging says so when a configuration profile writes private values (server names,
  paths, account names) to this Mac's log. (#284)
- Config Doctor warns when the workspaces folder is on a network or synced volume, where the app
  cannot check who owns it or who can write to it. The example configuration profile now installs
  for the user, not the whole Mac. (#284)
- A workspaces folder set by a configuration profile now wins over `JRC_WORKSPACES_ROOT`. (#284)
- The Jamf School history backfill skips snapshots dated in the future instead of writing a
  summary for a day that has not happened. (#284)
- The SOFA cache and the mobile device, patch and Extension Attribute snapshots Trends and the
  Mobile screen read now have a size limit; a file over it, or one that is not a regular file, is
  named in the log instead of read. (#284)
- A backup whose manifest says the Jamf Pro part failed is pruned only when the folder really
  holds no Jamf Pro files; otherwise it is kept and the prune log says why. (#284)
- A file the app reads with links refused is now also refused, and logged, when it has a second
  hard link. (#284)
- Protect and School secrets are cleared as soon as jamf-cli has saved them, and when the
  jamf-cli signature check fails; a typo in the name or URL keeps what you typed. School setup
  with the Platform API switch on is refused until a tenant ID is entered. The Add sheet checks
  each profile once and stops checking when it closes. (#284)
- Files the app reads from a workspace that others can write to are now opened so that a folder
  swapped for a link after the app checked it is refused, and the daily summaries, backup manifests
  and snapshot manifests are read with a size limit. (#284)
- A workspace in a Desktop or Documents folder that iCloud Drive syncs
  (iCloud Desktop & Documents) is now treated like a workspace in any other cloud folder:
  settings other Macs could change wait for a Confirm on this Mac in Config Doctor, Jamf Protect
  is left out of its backups so credential-bearing files do not sync, unless turned on in Backups
  (`protect.backup_on_synced_storage`), and backup pruning removes
  only this Mac's backups. Before, such a folder read as local disk. (#284)
- The saved mobile device inventory no longer keeps Lost Mode text (the phone number, location,
  message and footnote shown on a lost device). Nothing in the app read it, and the snapshot can
  sit in a shared folder. Whether Lost Mode is on is still kept.
- A link another Mac plants on a shared folder at `Generated Reports` or at the default
  `archive` folder no longer redirects where reports and archived runs are written. The app
  refuses the link, logs one warning naming the folder and writes nothing through it. (#284)
- A log copied or exported from Run History, the Logging export and the failure alert sent to
  Teams or Slack now lose the Jamf server address even when it is an on-premises host written
  without `https://` (for example `jss.example.org:8443`). The address is read from the
  profile's entry in jamf-cli's config file and is never logged. (#284)
- Run logs, per-run summaries, schedule status files, the retention marker, the cached device
  record and the cached audit snapshots are read with a size limit and refuse a link or a named
  pipe at the file's name. Before, a pipe planted there could freeze the screen or a scheduled
  run that read it. (#284)
- Shared logs and diagnostic bundles now mask phone numbers, in free text and under phone
  keys. (#283)
- A report run now stops with an error that names the profile when its report folder cannot be
  used, instead of writing to the working directory or the temporary folder. A refused
  `archive_dir` skips archiving old runs, with one warning, instead of moving them into a folder
  beside the reports. (#284)
- Cached snapshots used by reports and the daily summary, Fleet Drift, Adopt EAs, group
  inventory and backup manifests are read with a size limit and refuse a link or a named pipe at
  the file's name. Before, a pipe planted in a shared folder could freeze a report, a scheduled
  run or the backup prune. (#284)
- A backup manifest with an out-of-range Jamf Protect object count no longer crashes the Backups
  screen. A count that is not a whole number from 0 to 2,147,483,647 is ignored. (#284)
- A diagnostic bundle now replaces the workspace (profile) name with a placeholder in every
  file and in the file names, the zip's own name included, since the name is often the
  organisation's. A name as short as two characters is replaced too.
- Client secrets and API keys typed during setup are now wiped from memory when setup ends,
  fails, starts over or is closed, instead of staying in the app's memory. (#284)

### Dependencies

- Reviewed jamf-cli 1.34.0 (2026-10-23). From this version jamf-cli leaves out the hidden
  one-off policies Casper Remote and Jamf Remote created ("<date> at <time> | <user> | N
  Computer"), so on a server that still has them the Policy Health totals, the unscoped-policy
  count and the audit's policies-with-no-scope finding drop once after the upgrade. Your
  policies did not change. Nothing else in the release changes what the app collects.

## [2.10.1] - 2026-10-17

2.10.1 tells you when a new stable release is out, without ever installing one. It fixes Jamf
School setup and credential updates that a School tester reported, keeps an imported CSV from
overriding what jamf-cli collected, and stops one unexpected value from blanking the Jamf
Platform API screens. On a shared team folder, the app no longer follows links another Mac could
plant among its snapshots and state files.

### Added

- Jamf Reports tells you when a new stable release is out. Once a day it asks GitHub for the
  latest release and, when it is newer than yours, shows a notice with a link to the release
  notes. It never downloads or installs anything, and never offers a beta or release
  candidate, so you decide when to update. **Skip this version** hides the notice until a
  later release. Turn the check off under **Settings → App updates**, or for every Mac with a
  configuration profile (see Security and Operational Considerations in the wiki).

### Fixed

- Clearing a number on **Config → Thresholds** (or the number of runs to keep) no longer breaks
  the workspace. The field was saved as text that reports could not read, so every refresh,
  report and scheduled run failed until config.yaml was edited by hand. A cleared field now
  uses the default, and text that is not a whole number is refused with a message, saving
  nothing. A threshold typed by hand that is not a whole number, such as `30.0`, now costs only
  that setting, which uses its default, and Config Doctor names it.

- Devices and the Overview show what jamf-cli last collected when an imported inventory CSV
  still counts as current. Before, the CSV won: a Mac imported as an unenrolled "DEP - serial"
  record kept that name, its old security state and a 1970 check-in after it enrolled. The CSV
  now only fills in what the collected data leaves blank, such as department names, and the
  check-in and inventory dates show the later of the two. (#290)
- **Help → Jamf Reports Help** (⌘?) opens the project wiki in your browser. It used to say help
  was not available. (#292)
- Every folder picker for the workspace location, including first-launch setup and the
  Overview's "Configuration incomplete" banner, now has a **New Folder** button and opens at
  the current workspace folder, or the nearest folder above it that exists. (#289)
- Compliance Benchmarks, DDM Blueprints and the Overview's top failing rules no longer go
  blank when one row of a Jamf Platform API report carries a value of an unexpected type, such
  as a count written as text. Only that value is left out, and a failure count that is
  negative, fractional or out of range shows as unknown, never as a pass. (#284)
- Jamf School setup removes a trailing `/api` from the School URL, as copied from School's
  API settings page. jamf-cli adds `/api` itself, so with it every list command failed with
  "not found" while the overview still worked. A School URL typed without `https://` is
  accepted, as jamf-cli accepts it.
- **Data Sources → Update credentials** on a Jamf School workspace shows the School form (URL,
  Network ID and API key) and re-runs School setup. It used to show the Jamf Pro connection
  types and a "Jamf Pro URL" field that rejected the School address, so School credentials
  could not be changed in the app.

### Security

- Devices, Offline Outreach and the Overview's recent activity no longer read a snapshot,
  snapshot folder or inventory CSV that is a symbolic link, even one pointing inside the
  workspace, where another Mac on a shared folder could plant it. Each file is checked and read
  through one open, so it cannot be swapped between the check and the read. A snapshot folder
  or `csv-inbox` that is a link is named in a warning on Devices instead of leaving the screen
  blank. A `config.yaml` that is a link is still read, as everywhere else in the app. (#207)
- Scheduled runs no longer follow a symbolic link, or read an oversized or non-regular file,
  where they keep their once-a-day markers, alert record, shared-folder claim and per-source
  collect state. Another Mac on a shared folder could plant one, for example to mark today's
  overdue notice as already sent. Such a file now counts as no record. (#207)

## [2.10.0] - 2026-10-15

2.10 connects Jamf Cloud through a Jamf Account integration (the Jamf Platform API) and makes
Jamf School a workspace of its own. It answers seven community reports: live logs colour lines by
what they report, Devices sorts by check-in, patch, security and risk, the HTML report gains a
Mobile devices group, its Needs attention lines lead to the Macs they count, and Macs enrolled
without the Jamf binary are shown apart. Reports leave out the AI summary unless you turn it on.
On a shared team folder, each Mac now keeps the report folders, retention, Protect and webhook
settings it was set up with until you confirm a change in Config Doctor. Every jamf-cli call has a
time limit, so a server that stops answering no longer holds scheduled runs for hours, and two
scheduled runs can no longer start together. Diagnostic bundles move to this Mac's Logs folder,
HTML reports carry their own content-security policy, and Teams notifications no longer format
text inside names.

### Added

- Connect Jamf Cloud with a Jamf Account integration. The first-launch screen now leads with
  **Connect with Jamf Account** (the Jamf Platform API, which jamf-cli recommends for Jamf Cloud),
  and the older card is now **Connect a Jamf Pro server**, for on-prem, GovCloud or any instance.
  Onboarding and Update credentials pick a region (United States, Europe or Asia-Pacific) instead
  of asking for the gateway URL, and the setup text explains that a profile holds one environment.
- Jamf Platform API connections are grouped on this Mac. A Platform profile that validates during setup is recorded under a connection, and the sidebar workspace menu and Fleet Overview list the profiles of one connection together under its name; profiles in no connection list as before. The grouping is kept in the app's own Application Support folder, holds no credentials, and its IDs are removed from diagnostic bundles.
- Data Sources has a **Connection** card for a Jamf Account integration. It lists the connection's
  environments with their product and whether each has a workspace, and **Add environments**
  takes one or more environment IDs (one per line, each with an optional label) and the client ID
  and secret once. Each ID gets its own jamf-cli profile, is checked, and joins the connection with
  a workspace; an ID with no Jamf Pro behind it (probably Jamf School) is not added and points to
  a Jamf School workspace. **Update credentials for all** re-registers every environment with a new
  secret, **Rename** changes display names, and **Remove** takes a profile out of the connection
  without deleting its jamf-cli profile or workspace. The app does not keep the secret.
- The Devices table now sorts by Last Check-in, Patch, Security and Risk as well as Device,
  Serial, macOS and User. Click a header to sort and again to reverse: Last Check-in starts with
  the most recent Mac and puts a Mac with no check-in date last, and the other three start with
  the lowest count or score. (#272)
- The HTML report has a **Mobile devices** group: iPad, iPhone and Apple TV counts, how many are
  managed and supervised, passcode, Activation Lock and jailbreak counts (shown as Unknown when
  no device reports the field, never 0) and the iOS and iPadOS version spread. It lists no
  individual device. Every HTML report template includes it, as does a Custom report that picks a mobile
  sheet. When no mobile data was collected, the audit appendix says so, with the recorded cause
  when the last attempt failed. (#275)
- Under Security agent health, the HTML report lists the Macs missing each agent with their
  serial and the value seen, or "no value". A row that carries only a device name is marked
  "name only". (#276)

- Data Sources can disconnect Jamf Protect. **Disconnect** sits beside Reconnect on the Additional
  Products card; after a confirmation it sets `protect.enabled: false` and removes
  `protect.profile` in the workspace's config.yaml (a copy is kept when the block held a comment),
  and tells you the jamf-cli profile stays until `jamf-cli config remove-profile <name>` removes
  it. A line under the Protect control says Jamf Protect uses its own API client from Jamf
  Protect, not your Jamf Account integration. (#271)
- Add environments can try an ID again with the same label. A jamf-cli profile that this app
  registered in an earlier attempt, and could not confirm the ID for, is registered again when it
  is in no connection and has no workspace. A profile made any other way, such as in Terminal, a
  member, a name with a workspace or one that is not a Platform profile, is refused and left
  untouched. (#271)

### Changed

- The AI summary is no longer added to reports just because AI insights are on. Reports keep to
  the figures unless you also turn on **Include the AI summary in reports** in Settings › AI
  Insights (`ai.include_in_reports`). The model can misstate a figure, and a report is often
  forwarded.
- The Platform API is no longer experimental. Compliance Benchmarks and DDM Blueprints unlock for
  any profile that uses a Jamf Account integration, with no setting to turn on, and Settings →
  Experimental Features lists only the Jamf Protect deep dive.
- When a Jamf Account environment answers but holds no Jamf Pro, setup now says its MDM is probably
  Jamf School, offers to set up a Jamf School workspace, and no longer lets you continue with that
  profile.
- Device and group links to Jamf Pro are no longer shown for a Jamf Account profile, whose address
  is the API gateway and not a Jamf Pro console.
- The integrity note at the foot of an HTML report now says it is a check for damage or a partial
  copy, not a signature, and points to the `[ok] sha256:` line in the run log as the copy kept
  outside the file.
- Documentation refresh: the threat model is updated to 2.9.0, the architecture notes match the
  current code, and the third-party notices now list swift-argument-parser and IBM Plex Mono.
- The diagnostic bundle zip is now written to `~/Library/Logs/JamfReports/diagnostics/<profile>/`
  on this Mac instead of the workspace's `diagnostics` folder, so it is no longer synced to the
  Macs that share a team folder. Settings, the command-line tool and the guides name the new
  folder; bundles made by earlier builds stay where they are.
- The per-title patch definition files the patch release-date lookup used to save under
  `jamf-cli-data/patch-definitions/` are no longer written; nothing read them.
- The minimum supported jamf-cli is now 1.29.0. Jamf Account environments need 1.28, the
  renamed resources need 1.29, and 1.24 to 1.27 cannot run the security report. An older jamf-cli
  from 1.18.0 still runs: Settings shows a notice and each scheduled run logs a warning, so no
  schedule stops. Update jamf-cli from Settings.
- The Charts tab no longer draws the Compliance Band Distribution chart. It compared each day's
  compliance percentage with failure-count bands, so it never showed device counts. The mSCP/STIG
  band trend chart shows the devices in each band over time and now follows the first baseline
  that has data. `charts.compliance_trend.enabled: false` leaves that chart out, and the
  `charts.compliance_trend.bands` setting is no longer read; the next Customize save removes it.

### Fixed

- First-launch setup has a way back. **Start over** returns to the welcome screen, so you no
  longer quit and reopen the app to try another connection. It asks before removing what setup
  created so far (the new workspace folder goes to the Trash, the new jamf-cli profile is removed)
  and never touches a folder or profile that was already there, or one it could not confirm was
  new because jamf-cli's profile list could not be read. The Authenticate step no longer
  repeats the connection-type choice on this path, and several setup screens are worded more
  plainly (the Jamf Account heading, the jamf-cli installer package, the Jamf School step).
- The HTML report's "Macs to follow up" table lists the Macs with a reason first (no Jamf binary,
  then a contact gap), then the Macs that are only stale. With more than 100 stale Macs, the table
  used to show stale Macs only, so the contact-gap lines in "Needs attention" led to rows that
  were not there.
- A Jamf School workspace shows only the screens that apply to it. The Jamf Pro screens, which
  could never fill from School data, leave the sidebar while it is active; Generate opens on the
  School template with the workbook only; the Reports PDF and CSV exports and the Fleet Overview
  "No summary" issue no longer appear for it; and the app stops running a Jamf Pro audit and
  judging its data health by Jamf Pro reports at launch.
- The Jamf Protect screen offers **Connect Jamf Protect** when Protect is not connected, instead
  of a list of jamf-cli commands that put nothing into the workspace.
- Every screen now reads a profile's sign-in method the way jamf-cli does, from one place, so
  Config, Compliance Benchmarks, DDM Blueprints, the console links and collect agree. A profile
  the app cannot use is no longer taken for a Platform API profile because its name contains
  "platform", and changing a profile's credentials in Data Sources takes effect without a
  relaunch.
- Data Sources lists what a collect runs for the workspace you are on. It used to show the same
  Jamf Pro commands everywhere, including on a Jamf School workspace and on one without Jamf
  Protect. Now each product has its own group (Jamf Pro, Platform API, Jamf Protect when it is
  connected, Jamf School), with when each was last cached, and a command a collect leaves out
  says why (for example, the Platform API reports on a Jamf Pro OAuth profile). A Jamf School
  workspace no longer shows the Jamf Pro command list or the Connect Jamf Protect card.
- The PDF report prints cleanly. Each section starts on a new page, a heading is no longer left at
  the foot of a page with its content on the next, long values such as email addresses wrap
  inside the page instead of cutting off the last columns, and a long list prints as one table
  without a "Show all" link that does nothing on paper. Its integrity note now names the PDF and
  the manifest beside it; it used to describe checking a temporary HTML file the reader never had.
- Jamf School setup no longer offers to map a CSV. That step read a Jamf Pro export's column
  names, which a Jamf School workspace does not use; it now only writes the workspace's
  config.yaml, since Jamf School reports come from jamf-cli.
- A fleet with iPads and iPhones but no Macs now gets its daily summary. Before, the summary was
  written only when at least one Mac was counted, so every collect on such a fleet logged
  "summary not written", Run History showed each run as Partial and the background item retried
  it three times a day. The summary now records the mobile device count with every Mac figure
  left unmeasured (shown as "--" or "Not reported", never 0%), and a fleet with neither Macs nor
  mobile devices still writes nothing. Where a figure counts Macs only, the Fleet Overview, the
  fleet rollup and workbook, the period report, metric alerts and the Overview insight now say
  "Macs" instead of "devices", and a day with no Macs is a gap in those figures, not a 0. The
  Executive, Operational, Compliance and Security Posture HTML reports also list the Mobile
  devices group.
- A tenant-level (legacy) Jamf Account integration whose tenant is not Jamf Pro is no longer
  assumed to be Jamf School: setup says it may be Jamf School, Jamf Protect or Jamf Security
  Cloud and what Jamf Reports can do with each. The first-launch screen also says that Jamf
  Reports reports on a Jamf Pro or Jamf School fleet, that Jamf Protect is added to a Jamf Pro
  workspace, and that Jamf Security Cloud is not supported yet.
- A Jamf Protect, Jamf Security Cloud or Jamf School login in jamf-cli is no longer treated as a
  Jamf Pro workspace. The app now reads which product a profile logs in to (the `product:` key in
  jamf-cli's config file, then its auth method, then its host) and no longer lists or collects a
  Protect or Security Cloud login, even if an earlier version made a folder for it; the folder is
  left alone and Config Doctor says it can be removed. A Jamf School login is set up as a Jamf
  School workspace. If the open workspace was a Protect login, the app opens the workspace that
  uses it.
- A Jamf Account integration at organization level, which reaches only Jamf Account, is no
  longer set up or collected as if it could report. Setup lists it with the reason, a collect
  stops at one clear error line instead of failing every source, and Config Doctor fails a
  workspace that uses one. The fix is an environment-level integration.
- A gateway profile and an OAuth profile for the same Jamf Pro are no longer both set up and
  collected, which split history and counted the fleet twice in consolidated reports. Setup asks
  Jamf Pro for its address through the gateway profile, keeps that profile and leaves the OAuth
  one out unless you tick it; if the lookup fails nothing changes. Config Doctor suggests
  excluding the twin where both workspaces already exist. A Platform API profile can link to its
  Jamf Pro console once the address is known.
- A profile still pointing at the retired `apigw.jamf.com` gateway is now named as the cause in
  Run History with the fix (use your `api.jamfcloud.com` host) and is no longer retried every
  hour. A request sent at a scope level the endpoint does not accept is reported as a scope
  problem with a hint.
- The setup guides now recommend `jamf-cli platform setup` for Jamf Cloud at environment level,
  give the re-authenticate commands with `--profile-name`, and say jamf-cli keeps credentials in
  the keychain and caches tokens on disk.
- The Additional Products card no longer shows Jamf Protect as CONNECTED when the jamf-cli
  profile named in `protect.profile` is no longer in jamf-cli: it reads "Profile <name> not found
  in jamf-cli" with Reconnect and Disconnect. (#271)
- The CSV Inbox card now says what leaves a file in Pending: a scheduled CSV-assisted run marks
  the CSV it used as Consumed, Archive moves a file out of the inbox, and generating a report
  from the app does not read the inbox. (#270)
- Connecting Jamf School from a Jamf Pro workspace no longer stops that workspace collecting. It
  is not offered there any more: Jamf School uses its own workspace, which the sidebar's workspace
  menu now adds (Add Jamf School workspace), and onboarding's Add products step and Data Sources
  point there. A Jamf Pro workspace that already holds a School
  login in `school_cli.profile` collects Jamf Pro again, and Config Doctor warns that the School
  profile is not used there; set `school_cli.enabled: false` to clear it. That School login no
  longer shows up as a Jamf Pro workspace of its own. Config Doctor's note that School and Protect
  are both on now appears only when School is the workspace's own product. (#278)
- A Mac that enrolled through Automated Device Enrollment but never received the Jamf binary (the
  "DEP - <serial>" records) is no longer counted as stale. Jamf lists it as not managed and it has
  never checked in, so Devices, Offline Outreach and the HTML report now show it as "Not managed:
  Jamf binary missing" instead: a Binary missing filter on Devices, a line in the Mac's detail
  panel, and a "Needs attention" line in the report that links to its row in the follow-up list.
  It is found from Jamf's data, not its name. To fix one, mark the computer as managed in Jamf
  Pro, deploy the binary through the API or another tool, or run
  `sudo profiles renew -type enrollment` on the Mac. Totals that come from Jamf's own summaries
  still include these Macs. (#274)
- The Stale figure at the top of the HTML report and its first Needs attention line now say how
  many of those Macs have no Jamf binary and are listed apart ("includes 2 without the Jamf
  binary, listed apart"), so they agree with the follow-up table. The appendix definition says
  the same. (#274)
- Once Jamf Protect or Jamf School is connected, Data Sources shows it as connected with its
  profile name and a Reconnect button instead of "Add" again. The jamf-cli profile Protect creates
  is no longer listed as a workspace in the sidebar, in schedules or in all-profiles runs, unless
  it has a workspace of its own (#271).
- The CSV Inbox on Sources no longer shows every file as Pending for good. A scheduled
  csv-assisted run now marks the CSV it built a report from as consumed (the file stays in place,
  so the next run can reuse it), and each file's menu has an Archive action that moves it, with
  its marker, into `csv-inbox/archive/`. (#270)
- A workbook sheet left out because its data was never collected, such as the mobile device
  sheets, is now named in the run log the app shows, with the snapshot it needed, instead of
  only in the terminal output (#275).
- The Generate sheet's and Schedules' live logs no longer show a line in red because it mentions
  a report such as `patch-device-failures`: lines are coloured by their `[ok]`, `[warn]` or
  `[error]` marker, and jamf-cli's own `Error:` lines stay red; `[partial]` lines stay amber (#273).
- Microsoft Teams notifications no longer format or link text inside profile and schedule names:
  Teams reads Markdown in cards, so names such as `**x**` or `[a](https://x)` are now escaped
  (an underscore inside a word, as in `prod_east`, is left alone).
  Slack notifications are unchanged.
- Fleet Drift in a CSV-assisted report reads the same chart-history folder the CSV archive writes
  to, so a relative `charts.historical_csv_dir` such as `snapshots` finds the workspace's folder
  and an absolute one follows the absolute-path opt-in.
- Connecting Jamf Protect from Data Sources on a shared workspace no longer leaves Protect
  collection waiting for a Config Doctor confirmation.
- Two scheduled runs can no longer start together, and a Mac that slept in the middle of a run no
  longer has that run taken over when it wakes.
- A hung Homebrew or archive step during a jamf-cli install or update now times out with a message
  naming the step, instead of blocking collects for hours.
- Onboarding gives up with a clear message if jamf-cli stops responding, and sends its answers to
  the prompts one at a time.
- The scheduled overdue digest now goes to each profile's own webhook, so one tenant's channel no
  longer lists another's schedules.
- Exporting the inventory CSV from cached data is no longer blocked by an expired or rejected
  token.
- When a Generate run's refresh fails, the message now says how to generate from the cached
  snapshots instead.
- Looking up a device no longer waits for ever on a jamf-cli that never answers: it stops after
  three minutes and shows the cached copy.
- A jamf-cli process left running by a command it started can no longer hold up version checks
  and Homebrew steps after that command has finished.
- Checking the jamf-cli version after an update or install no longer freezes the window.
- A collect, the per-device scan or the sign-in check that gets no answer from jamf-cli is stopped
  (after an hour for a report, three minutes for a device or a patch title, one minute for the
  sign-in check) and logged as timed out, instead of holding the scheduled-run lock for hours.
  The next run tries the report again.
- The device scan and the patch release-date walk give up after three timeouts in a row instead
  of timing out on every device or title. The automatic hourly retry leaves a report alone after
  two timeouts in a row; Collect now still tries it.
- A sign-in check that times out is no longer read as expired credentials. The run says the check
  timed out and carries on.
- Each report's collect time is logged, so the time limits can be judged against real runs.
- A program that jamf-cli leaves running no longer holds a collect, a scan or a sign-in check open
  after jamf-cli itself has finished.
- The "a scheduled run is in progress" message no longer lingers when a run crashed and another
  program reused its process number, or left a defunct process behind.
- An old list- or filter-scoped multi-profile schedule found in ~/Library/LaunchAgents is no longer
  imported as a schedule for every profile. The import skips it, the log names it, and you can
  rebuild it in the app.
- A patch snapshot with impossibly large device counts is skipped instead of crashing collects and
  the Patch screen.
- A refused output folder is reported once per run, not once for every file format.
- An inventory CSV with more than 10,000 rows now says how many rows were left out.
- The period report waits for a running refresh or report, as the other reports do.
- Sheet names that end in a quote mark no longer produce a workbook Excel refuses to open.
- A blueprint that is not deployed shows a dash instead of zeros on the DDM screen.
- Missing counts on the Compliance Devices and Compliance Rules sheets are blank instead of 0.
- A mobile device whose supervision state is unknown reads "Unknown" instead of "Unsupervised".
- Demo mode no longer reads the real home folder for Device Lookup or the Run History log paths.
- Snapshot retention goes by the date in each file name, so a sync provider that re-stamps
  downloaded files can no longer get newer snapshots archived or deleted. A summary whose name
  holds a date that does not exist is aged by its modified time instead.
- Backup pruning only touches this Mac's own backups on network volumes and shared workspaces,
  and also when config.yaml will not load, so another Mac's backups are kept.
- A webhook URL that cannot be parsed counts as a failed send and is retried, instead of being
  marked as sent.
- The background item exits with an error when its lock file cannot be written, and says so in
  Run History, instead of reporting that another run is in progress.
- The onboarding tip now says jamf-cli keeps the credentials in the keychain.
- jamf-cli output lines that were split across reads, or that ended with CRLF, no longer vanish or
  break in two, which had hidden the cause of some failures.
- A hung `jamf-cli config list` no longer freezes a collect or the profile list.
- The diagnostic bundle's jamf-cli checks no longer hang when jamf-cli writes a lot to stderr.
- Check for update no longer blocks the window.
- A pre-release jamf-cli now counts as older than its release, and the dashboard and the newer
  command-name behaviour treat a release candidate of their minimum version as below it.
- Scheduled runs no longer move a run log over 5 MB aside at the start of the next run, which
  left that run in Run History with an empty log and a file nothing cleaned up. Run History
  already reads only the end of a long log, and the newest 50 logs are kept. Log files an
  earlier build already moved aside (`.log.1`) stay where they are and can be deleted.
- The installer package is now built so the app always installs into /Applications and cannot
  be relocated by the installer, whichever macOS version builds the package.
- The sign-in check that runs before a live command (a collect, Generate, a connection check)
  and the shared doctor, config-list and help probes now stop after one minute, and a backup
  after two hours, when jamf-cli gets no answer, instead of holding the scheduled-run lock for
  hours. A sign-in check that times out logs a warning and the command carries on. A backup that
  times out fails, is logged with its limit, and leaves no folder behind for the Backups screen
  to list.
- The HTML report's "Needs attention" links now land on the Macs they count. The Macs list also
  holds the Macs MDM reaches whose Jamf binary or inventory has fallen behind, with their Last
  Contact and the kind of gap, and the security controls block lists the Macs behind the P0 count
  (and says how many of those gaps the device rows name). The Security Posture screen's Action
  Items card has an Open Devices button that opens Devices on the security-gap filter. (#276)
- The overdue-schedule notification is no longer posted twice when the app and the background
  item find a schedule overdue at the same moment. Whichever starts first claims the send, the
  other waits for the next pass (and logs that it did), and a failed send still retries. A
  leftover claim file dated in the future, or a folder at its name, no longer holds the
  notification back.
- A diagnostic bundle's config.yaml no longer carries free text. The IDs and linked findings of
  exceptions are replaced like their descriptions and sign-offs already were, every copy of a
  repeated `exceptions:` key is covered, and the `#` comments are left out of the staged copy,
  including one that follows an apostrophe (`Don't stop # note`).
- Devices stays fast when thousands of Macs carry the same placeholder serial number. A serial
  or ID that more than 50 Macs share no longer joins rows from different sources; a row left
  with nothing else to go on is matched by computer name, as a row with no serial is.
- Setting up a Jamf Account integration no longer reads a refused check as "could not confirm".
  When the gateway accepts an environment or tenant ID but refuses the check with a permission
  error, setup says the integration holds no Jamf Pro permission for that environment or no
  Jamf Pro answers behind it, names a permission when jamf-cli does, does not suggest Jamf
  School, and offers **Continue without validating**. Add environments lists the ID as not
  added and says why. An ID the gateway rejects still stops setup.
- On a real tenant the Compliance Benchmarks screen lists the worst rules and Macs first. It
  showed the first 20 rules and 30 Macs in the order jamf-cli printed them, so a failing rule
  could sit outside the list. The rules now run from most failures down and the Macs from most
  failed rules down, a rule or Mac with no count last, then by name, and the headings say so.
  The DDM screen no longer drops or repeats rows when two declarations share a source, or two
  blueprints share a name or have none.
- The workbook's Compliance Rules sheet no longer colours a rule red when jamf-cli gives it no
  pass rate. A blank or unreadable rate now has the plain cell style, as a rule with no
  figure to grade should, and a patch title with no compliance figure reads the same way.

### Security

- Power Automate webhook URLs on the government clouds (GCC `api.gov.powerplatform.microsoft.us`,
  GCC High and DoD hosts) are now masked whole in shared logs, diagnostic bundles and config
  backups, as commercial ones already were; before, only their `sig=` value was masked.
- A report run for one profile now reads and writes only that profile's folders. If the shared
  config.yaml names a different `jamf_cli.profile`, the run stops with an error naming both
  instead of using the other profile's summaries, chart history and archive.
- Config Doctor now fails a workspace whose config.yaml names a different `jamf_cli.profile`
  (a copied or renamed workspace), telling you which line to fix before a scheduled run stops.
- When a workspace's `automation` folder is a link, metric alerts, the overdue digest and
  self-remediation no longer go silent. This Mac keeps their once-a-day and once-an-hour records in
  its own Application Support folder, and Config Doctor and the health banner say so. Run History
  logs are still not written through it.
- The fleet report folder and log, the folders below an archive and the cached device lookups are
  refused when they are links, with one warning, and the fleet log is never appended through a
  link or opened if it is not a plain file. A refused device cache still gives a live lookup, just
  not cached. The device lookup cache now follows a custom `jamf_cli.data_dir`, and a cache from
  the old fixed folder is still read. Retired background-item plists are now archived under this
  Mac's Application Support folder instead of the workspaces folder.
- Report and archive folders in /Users/Shared or ~/Public are refused, because every account on
  the Mac can read them. Reports fall back to the workspace folder and the run log says why.
- Output folders under /tmp and /var/tmp are refused like /Users/Shared and ~/Public.
- On a shared workspace, each Mac now remembers the report, archive, data and chart-history
  folders, the absolute-path opt-in, the retention switch, mode and archive folder, the Protect
  profile, the notification detail level and the webhook (host, port and a fingerprint of the
  URL) it was set up with. If another Mac changes one in the shared config.yaml, everything on
  this Mac (screens, Generate, the period report, exports, background runs and the command-line
  tool) keeps to safe values until you confirm it in Config Doctor: reports go to the workspace's
  Generated Reports folder, retention archives instead of deleting, Protect is skipped, and no
  webhook is sent. A change you make by hand to one of these keys on this Mac needs the same
  confirmation. A folder outside the workspace or delete-mode retention already in the file the
  first time this Mac sees it also waits for one confirmation. Turning off shared-workspace mode
  in the shared file does not switch this off. The run log names each changed key and the run is
  not marked partial; a Generate from the app names them too.
- Config Doctor's shared-config row now shows each changed value in full (monospaced, selectable,
  control characters removed, cut only at 1024 characters), where a folder really lands and
  whether that is inside the workspace, and has a Confirm for each key. Only a pin that cannot be
  read keeps one Confirm all. A value that changed again after the row was shown is not
  confirmed and the app says so, and a value with hidden characters is labelled and cannot be
  confirmed from the row.
- A shared workspace is now also recognised on a network volume (SMB, NFS) and in a folder that
  Syncthing, Nextcloud, ownCloud or Resilio Sync manages, for the per-Mac pin, backup pruning and
  collect coordination. A tool that leaves no marker still needs shared_workspace.enabled: true.
- The config.yaml.bak copies made before onboarding, a scaffold or a block rewrite no longer hold
  the notification webhook URL, or any other webhook URL in the file: the copy reads url: ""
  with a note naming the host, so after a restore the URL has to be entered again.
- A custom workspace folder must be owned by you, not writable by its group or everyone, and have
  no access control list. Folders under /Volumes and cloud storage are exempt. A folder you
  already use keeps working, and Config Doctor flags it.
- Run logs have credentials masked in the file itself, not only when you view them.
- Secrets and IP addresses in quoted JSON are now redacted in diagnostic bundles and in logs you
  copy or export, and names are redacted only when they match as whole words.
- jamf-cli is checked again right before your credentials are sent to it, and again after its file
  changes in place.
- A jamf-cli download that is redirected off GitHub's hosts is refused.
- The raw token JSON is no longer kept in memory.
- The Security Score no longer trusts a macOS SOFA feed with future-dated releases: a release
  dated more than a day ahead is ignored, a macOS version with only such releases scores as
  unknown rather than current, and a future-dated XProtect release gives older XProtect
  versions no grace period.
- The issue-triage workflow no longer lets its model post anything: the model returns its
  comment as text, and a separate job that runs no model posts it on the triggering issue only,
  with a length cap and a refusal if it looks like a token, and a run that returns no comment
  fails instead of passing quietly. The model's job holds a read-only token. The model also cannot read the
  runner's process environment or credential folders, and the checkout token is no longer left
  on disk. The model reads the issue's title and body from the triggering event and has no shell
  at all: before this, it was never told which issue to read and could not fetch it.
- HTML reports now carry a content-security policy of their own: no network requests, no
  frames, no web fonts and no `<base>`, with images only as embedded data. The embedded jamf-cli
  dashboard gets the same policy as the very first thing in its frame, so a page cannot slip
  content ahead of it.
- Copy in Backups > Diff now masks passwords, tokens, recovery keys and similar values in Raw
  mode and when a diff cannot be read as a summary. The Raw view still shows the payload as
  received and can be selected and copied on purpose.
- Credentials are now masked in the text a scheduled run prints to the terminal (including its
  error lines), in what the command-line tool prints from jamf-cli, in the
  consolidated-report failure line and in the error in a failure notification, which also
  drops the profile's tenant and environment IDs.
- A workspace folder the app uses by a fixed name (`automation`, `backups`, `_archive`, and the
  `state`, `sofa` and `summaries` folders inside the data and chart-history folders) is refused
  when it is a symbolic link, so another Mac sharing the folder cannot send this Mac's run logs,
  backups, archives, snapshots or markers somewhere else. A marker or alert record in a refused
  folder counts as already used, so the overdue card, the hourly re-collect and the metric alerts
  are skipped instead of repeating on every pass. The run log names the folder; a diagnostic bundle
  skips it and lists it in its manifest. A workspace folder that is itself a link, a synced cloud
  folder or a network volume works as before.
- Every read of a workspace's config.yaml now stops at 4 MB, not only the main load, so an
  oversize file shared by another Mac reads as unreadable instead of being pulled into memory.
  A pipe or other non-file at the name is refused without waiting on it.
- `html.history_file` is refused in /Users/Shared, ~/Public and /tmp even with the absolute-path
  opt-in, and is looked up in the profile's own config.yaml when the data folder is not the
  default one. A history file over 8 MB, or one that is not a regular file, is left as it is
  with a warning.
- `html.history_file` and `branding.logo_path` are now part of the per-Mac shared-config pin: a
  value another Mac changes is ignored (the history is written beside the report, and no logo is
  embedded) until you confirm it in Config Doctor, whatever profile name the shared config.yaml
  gives. Changing the logo on the Config screen confirms it.
- A logo must now be a regular PNG file of at most 2 MB and cannot be in a system or credentials
  folder, so a logo path pointing at a device or a pipe no longer hangs a report. A logo outside
  the workspace still works without the absolute-path opt-in, and a relative path is read from
  the workspace, and a workspace logo that is a link to a file outside it is refused. A logo kept
  in /tmp or another system folder is no longer embedded.
- The patch release-date snapshot and the SOFA feed cache are written atomically, so a symbolic
  link planted at their file names is replaced instead of followed.
- A CSV-assisted run, Devices and Config Doctor no longer pick a link, pipe or folder named
  `*.csv` in `csv-inbox/` (each is named in a warning), and the report reads the CSV through one
  safe open that refuses a link and stops at 256 MB, so another Mac on a shared workspace can no
  longer plant a link that pulls a file from this Mac into the workbook, or a pipe or huge file
  that hangs the run. A run whose CSV is too large or not a regular file fails with an error
  naming the file.
- Setting up a Jamf Account integration checks the environment or tenant ID for stray
  characters, as Add environments does. An ID that could read as a jamf-cli option, or holds
  anything but letters, digits, dots, hyphens and underscores, keeps Continue disabled and shows
  why, instead of being passed to jamf-cli.

### Dependencies

- Reviewed jamf-cli 1.33.0 (2026-10-09). Its bulk-operation, setup-scope, blueprint-import and
  MCP changes do not touch the read-only commands the app runs, so nothing changed here.

## [2.9.0] - 2026-10-05

You choose what the Security Score counts, your organization defines what makes a Mac stale, and
Macs that MDM reaches but the Jamf binary does not are flagged. Each workspace sets its own security
policy, a hand-edited config.yaml is understood, Reports gains a Generate sheet, the HTML report is
shorter and carries jamf-cli's fleet dashboard, and patch compliance is one figure everywhere.

### Added

- Security policy. A `security_policy` block in config.yaml decides, per workspace, whether
  FileVault, System Integrity Protection, Firewall and Gatekeeper count as failures, count as
  warnings (amber, not a gap, scored as compliant) or are not counted. It applies on every screen,
  in every report and in scheduled runs: the Compliance Posture and Security Posture screens,
  Devices and its risk ratings, the Overview, the daily summary's P0 and P1 and security score,
  the workbook and the HTML report. Without the block nothing changes. Config > Scoring has a
  Security Policy card that edits it, and keeps the rest of the file.
- Hardware-encrypted Macs. `security_policy.filevault_off_hardware_encrypted` sets the level for
  FileVault off on a Mac whose disk is encrypted by hardware (Apple silicon, or an Intel Mac with
  a T2 chip). Those Macs are named "FileVault off (hardware-encrypted)" and counted apart. It
  needs the Mac's hardware details from the latest inventory collect. A Mac is never treated this
  way when its record disagrees with another record for the same serial number, or when it is a
  virtual machine.
- CSV reports can tell a T2 Mac from other Intel Macs. A new `columns.model_identifier` key maps
  the export's "Model Identifier" column (`columns.model` stays the marketing name), and the
  default `columns.architecture` is now "Architecture Type", the header Jamf Pro's computer export
  uses. Scaffold and re-scaffold fill both, and Config Doctor warns when the hardware rule is set,
  a CSV is present and either one is unmapped.
- Macs that did not report a security setting are no longer counted as failing it. FileVault, SIP,
  Firewall and Gatekeeper figures, the security score and the P0 and P1 action items count the
  Macs measured off, and the Security Posture screen, the workbook and the HTML report show "not
  reported: N" where some Macs did not report. A tenant where Jamf collects every value sees no
  change.
- Your own on and off words. When your organization maps its own extension attribute or CSV
  column to FileVault, SIP, Firewall or Gatekeeper and it says `Pass` and `Fail`, or `Compliant`
  and `Non-Compliant`, list those words under `security_policy.on_values` and `off_values` for
  that control and every screen and report reads them; before, those Macs counted as not
  measured. A value must match whole, a value in both lists reads as off, and Config > Run check
  warns about one that is empty, not text or in both. The totals jamf-cli's security report
  carries keep jamf-cli's words.
- You choose what the Security Score counts. Config > Scoring lists the score's factors, each
  with today's share of Macs, its part of the score and a weight: remove one, add one from a
  menu, or go back to the defaults. Every configured security agent can count, each as its own
  factor (CrowdStrike, Nessus and Splunk UF together, say). The list is saved to the workspace's
  `security_policy.score_factors`, so Security Posture, the Overview, Trends, alerts and reports
  score the same way.
- The default score counts what Jamf Pro itself reports: FileVault, SIP, Firewall, Gatekeeper,
  Secure Boot at full security, an escrowed bootstrap token, macOS current (within 30 days of a
  release), XProtect current (within 14 days), patch compliance and checking in recently. The
  primary mSCP baseline and each security agent join when they are configured. Security Posture
  shows each factor's share and points under the score ring, and the workbook's Executive Summary
  lists them.
- Your organization decides what makes a Mac stale. Config › Thresholds picks which dates count:
  last check-in, last inventory, last contact, or any mix (`thresholds.stale_basis`); a Mac is
  stale when any of them is more than Stale device days old. With nothing set it stays last
  check-in, so counts do not move until you choose. Every stale count, Offline Outreach's tiers
  and the security score's check-in factor follow it.
- Macs MDM can reach but the Jamf binary cannot. Jamf Pro 11.30 records Last Contact, any contact
  over the binary, MDM or declarative device management. When a Mac's Last Contact is current
  but its last check-in lags it by more than two weeks (`thresholds.contact_gap_days`), the
  Health Audit lists it as "Jamf binary silent", and when it checks in but its inventory lags,
  as "Inventory not updating". Devices can filter them and shows all three dates, the workbook's
  Check-in Health sheet lists them, and the HTML report counts them under Needs attention.
- SIP, Firewall and Gatekeeper score cards on the Overview, and trend lines for them on Trends. A
  control your policy does not count has no card, and the card returns if you count it again.
- A hand-typed config.yaml is understood. The Config Doctor lists every key the app does not read,
  with the key you probably meant (`os_version` for `operating_system`), and says when a value you
  typed was not used as written: an unrecognised provider or detail, a webhook that cannot send, a
  retention setting that would never remove anything, limits that were clamped, sheet names that
  match no sheet, dates that are not `yyyy-MM-dd`, thresholds out of order, colours that are not
  hex, settings that do not fit their type, and a security policy level it could not read (with
  the level it used instead).
- The Config screen and the Config Doctor list each line of config.yaml the app did not read as
  written, by line number: a line indented differently from its neighbours, a line with no
  `key: value`, a tab in the indentation, a key set twice, a `|` or `>` block value, a `[` or `{`
  list not closed on its line, and list items with no key above them.
- The Config screen has a read-only **From config.yaml** tab. It lists the settings no tab edits,
  the keys the app does not read (with the nearest known key) and the lines it skipped. Anything
  that looks like a URL, token or password shows `(set)` instead of its value.
- The Config screen's Columns tab lists the nine optional columns it was missing (full name, asset
  tag, building, position, last logged-in user, Recovery Lock, battery health, Entra SSO status,
  purchase date). A mapping in config.yaml shows there, survives a save, and clearing it removes
  the key. The CSV scaffold recognises the first eight, on first setup and on Re-scaffold from
  CSV.
- The Reports screen's **Generate...** opens a sheet to choose a report template or your own set
  of sheets, the formats (XLSX, HTML, PDF, CSV), whether to collect fresh data first (unchecked
  when the data is under an hour old) and whether to run a Health Audit first. A run scrolls to
  its live log and ends on its result, and the log lists the Health Audit's result and a SHA-256
  for every file written. It replaces the Generate HTML button.
- On-device insight cards (macOS Golden Gate 27, off until AI insights are turned on for the
  profile, hidden in demo mode): Trends summarises how your metrics moved over the selected range;
  Audit says which findings to work first and what changed since the previous audit; Security
  Posture and Compliance Posture say which control, and on Compliance which macOS version,
  accounts for most of the gap. The posture cards follow your security policy, so a
  hardware-encrypted Mac with FileVault off is described as a warning, never as unencrypted.
- The HTML report includes jamf-cli's fleet dashboard. With jamf-cli 1.31.0 or later,
  collect saves the dashboard every two days: one page of fleet-wide totals across Jamf Pro
  and, where your profile reaches them, the Jamf Platform API, Jamf Protect and Jamf Security
  Cloud, with no device names, serials or usernames. The report shows it as its last section,
  as jamf-cli made it, with its own filters, in the report's light or dark theme; the PDF export
  says where to find it. Add `dashboard` to `jamf_cli.collect_skip` to stop collecting it.
- Write the HTML report with every workbook. Turn on **Write the HTML report with every
  workbook** on the Customize screen, or set `html.with_workbook: true`, and each run that
  writes a profile's workbook also writes its HTML report beside it, with the same name: the
  Generate buttons, scheduled runs that generate, and `jamf-reports generate`. If only the HTML
  report fails, the workbook is kept and the log says so. When older runs are archived, the
  HTML report moves with its workbook; other HTML reports stay where they are. The fleet and
  period workbooks and Jamf School workbooks are not included.
- The top of every run log says what the run will collect: `[plan]` lines list the sources it will
  fetch, the ones it leaves alone and why (a `collect_skip` entry, a source that is not due, a
  tier not selected), and whether the per-device scan runs. This applies to scheduled runs and
  the command line as well as the app.

### Changed

- The HTML report is shorter to read. It now opens with a header (profile, when the data was
  collected, jamf-cli version, how many Macs, template, reporting week), six figures with their
  change since about a week earlier, and a short "Needs attention" list whose lines link to the
  part of the report that lists them. The jamf-cli dashboard follows, open. Everything else sits
  in collapsed groups (Security and compliance, Patching, Devices needing intervention, Policies
  and profiles, Trends, Recent failures) whose headings carry their numbers, and an audit
  appendix lists the data sources and their dates, what each figure means, the security policy in
  force and what the report leaves out. Lists show ten rows with the rest under "Show all".
  Expand all and Collapse all are at the top right; printing and the PDF export show everything.
- Templates set how much of the HTML report you get. Executive is the header, the figures, the
  attention list, the dashboard and the appendix. Operational starts with the failure, patch and
  intervention lists open, Compliance and Security Posture start with Security and compliance
  open, and Full Instance starts with everything closed.
- With the jamf-cli dashboard in the report, the report no longer repeats the OS version
  distribution, the audit findings or the catalog counts. Sections with nothing to show (empty,
  not configured) are left out and listed in the appendix instead of drawn as empty boxes.
- The HTML report has no Asset Map or other full device list. A report is forwarded, and the
  workbook has the inventory. The Asset template's HTML now shows purchase-date cohorts and
  building and department breakdowns.
- Policies and profiles list only what is failing: policy findings with errors first,
  configuration profiles and apps that reported install errors, and a count of the healthy
  profiles. The Executive Summary paragraphs are gone; the figures and the attention list replace
  them. The Exception List appears only when `exceptions:` is configured: it used to list custom
  extension attributes under that heading.
- The HTML report's two charts, patch compliance and OS versions, are now plain bars drawn by the
  page itself. A report no longer carries the 200 KB Chart.js library, and PDF exports show the
  charts instead of "Chart unavailable in PDF".
- Patch compliance is now one figure everywhere: the share of devices on the latest version,
  counted over every patch title that has devices. The daily summary, Trends, the workbook's
  Compliance Posture sheet, the Executive Summary and the Patch screen used three different
  calculations. Trends works out earlier days again from the daily patch snapshots where they
  exist, so the chart does not step at the upgrade. The first alert comparison after the upgrade
  skips a patch-drop rule rather than report the change of definition as a drop, and a period
  report shows no change for patch compliance across it and says why.
- `sheets.only`, `skip` and `order` in config.yaml now shape every report workbook: the Jamf Pro
  tabs, the CSV tabs, the Charts tab and Jamf School workbooks. Before, only the CSV tabs followed
  them. `order` can put a CSV tab ahead of the Jamf Pro tabs. A non-empty `only` also drops the
  Charts tab unless "Charts" is listed, and an `only` list that names no tab of the workbook is
  ignored with a warning.
- Reports are written to the `output_dir` the Reports library reads: `~` is expanded, an absolute
  folder outside the workspace is used when `output.allow_absolute_paths` is on (`true`, `yes`,
  `on` or `1`), and a folder the app will not use is named in the run log with the reason. A
  folder setting holding a number, `true` or a quoted `null` uses the default folder.
- `retention.archive_dir` can no longer reach outside the workspace through a relative `../` path,
  and the run log names a folder it refuses. With `output.allow_absolute_paths` on, an absolute
  folder can move raw snapshots out of the workspaces folder (system folders stay refused).
  Without it, an absolute path elsewhere in the workspaces folder, which used to work, falls back
  to `_archive`.
- Both reports take an `accent_color` of `#RRGGBB` or `#RGB` and use the default colour for
  anything else (the HTML report used to accept four- and eight-digit values too).
- Collect now fetches mobile devices once instead of twice, and asks Jamf for the hardware,
  security and user sections, so the Mobile Fleet screen and the workbook's mobile sheets show
  passcode, activation lock, jailbreak and data-protection counts, serials, models and assigned
  users. Managed apps still show a dash. A snapshot from an earlier collect is read until the next
  collect.
- The app runs one collect at a time. A Refresh, Collect now, scan, first collect, Generate with
  fresh data, Archive now, Device Lookup or setup started while another collect or a scheduled run
  is collecting says so and starts nothing, instead of opening a second collection against the
  same Jamf server. Automatic collects wait for the running one, and a scheduled run that comes due
  meanwhile waits for the next wake instead of being reported overdue. jamf-cli is not updated
  while a collect runs, and no collect starts while it is being updated.
- `jamf-reports collect`, `generate`, `html` and `backup`, and `--scheduled-run`, take the same
  lock as the app. When a collect, a report or a scheduled run holds it, they print one line and
  exit 75 instead of running alongside it.
- A collect you start from a button appears in Run History as "Manual collect": Refresh, the
  Overview prompt, Collect now and the first collect. The last 20 are kept so they do not push
  scheduled runs out of the list, and a collect turned away leaves no entry. One that finishes
  with a source missing says "Refresh finished with warnings" and points to Run History; that
  message and the reminder to allow JamfReports under Login Items are amber, not red.
- The Config screen keeps more of a hand-edited config.yaml on save: the blank lines and section
  comments between blocks, keys the screen does not show on a security agent or custom EA, and
  keys the Notifications and AI panels do not show in their blocks. A `custom_eas` or
  `security_agents` block typed as something other than a list is left as typed, and the screen
  says why. A save no longer writes over config.yaml when the file changed on disk after the
  screen opened it; the screen says so and offers Reload.
- Before onboarding or `jamf-reports scaffold --out` replaces an existing config.yaml, and on any
  save that drops comments or unreadable lines inside the blocks it edits, the app keeps a copy as
  `config.yaml.bak-<date-time>` (the newest five), and says where it is: on the Config screen,
  and on the Customize screen, the Notifications card, the AI panel and the Scoring tab. Recording
  a jamf-cli profile in its workspace's config.yaml, and connecting Jamf Protect or Jamf School,
  keep a copy the same way, named in the run log and on the Protect and School setup screens. A
  new workspace created from the example configuration is written with its profile already
  recorded, so it gets no copy.
- config.yaml indented by 3 or 4 spaces, or a mix, reads as a 2-space file does. A key typed twice
  is read as its last value everywhere, and a Config screen save changes only that copy. A
  security policy level can be written `warn`, `failure`, `gap`, `ignored`, `skip` or
  `not counted`, in any case.
- A `notify.detail` that is neither `full` nor `minimal` now sends the minimal digest. It sent the
  full one before.
- Keys older builds wrote that nothing reads now get a "does not read this key" note:
  `ai.lock_on_device`, `ai.external`, `collect_cadence`, `columns.warranty_expires`,
  `output.export_pptx`, `protect.data_dir`, `school_columns`, and six that earlier builds of the
  Config screen or the scaffold wrote: `jamf_cli.enabled`, `jamf_cli.allow_live_overview`,
  `charts.os_adoption.enabled`, `branding.accent_dark`, `platform.enabled` and
  `thresholds.profile_error_critical`. Config Doctor lists them as suggestions, not warnings,
  worded "No longer read since" the release that dropped them, and a config.yaml that still holds
  them works as before. A Config save removes settings the app no longer reads, and says so on
  the screen (a Customize Apply does the same for `charts.os_adoption.enabled`); the file is
  copied to `config.yaml.bak-<date-time>` first. New configs no longer get
  `allow_live_overview`.
- The Config screen no longer has the "Accent dark" colour field, the "Enable Platform API sheets"
  switch or the "Profile error critical" threshold. None of them changed a report.
- The Check-in Health sheet counts a Mac as overdue when the dates your stale rule counts are more
  than `thresholds.checkin_overdue_days` days old (default 7), and its header states that number.
  It used jamf-cli's own stale flag under a header showing the stale-device threshold, so the two
  could disagree. The Config screen's "Check-in overdue" field now does what it says. A Mac with no
  date is still counted from jamf-cli's flag.
- `charts.compliance_trend.enabled: false` now leaves the compliance band chart out of the Charts
  tab. The key was read by nothing before.
- The OS adoption chart is drawn on the Charts tab unless `charts.os_adoption.per_major_charts`
  is `false`. A workspace with no `charts:` block now gets it, which is what the Customize screen
  already showed for the switch. `charts.device_state_trend.enabled` is unchanged: that chart
  still needs an explicit `true`.
- The AI Insights settings no longer mention Private Cloud Compute, and the never-built
  `ai.tier: external` option and its `external:` block are removed. A config.yaml that still names
  `external` (or `pcc`) keeps working and runs on-device; the next save from Settings drops the
  old keys.
- Config Doctor names the `entra_sso_status` column by its real key and can suggest a
  better-matching header for it.
- Building from source: a build from a shallow git clone stops and says to run
  `git fetch --unshallow`, `package-dmg.sh` names the DMG from the built app's version,
  `build-app.sh` prints the Swift and Xcode versions and warns when a release build uses a
  toolchain older than Swift 6.4 (it has no AI Insights on macOS 27), and `config.example.yaml`
  documents `exceptions`, `sheets.order`, `compliance.framework`, `html.section_limits` and the
  extra inventory columns.

### Fixed

- The small lines on the Trends metric buttons showed only the last eight snapshots, stretched
  to fill the button, so a one-device change looked like a jump and the line could rise while
  the change beside it fell. Each line now covers the selected range on the chart's own scale.
- A Health Audit run from the app was saved with a UTC time in its name, which the app reads as
  local time, so the HTML report's "Data collected" showed a time hours after the report was
  made, and that audit was taken as newer than later ones. It is now saved in local time.
- Stale counts agree. Every screen and report counts a Mac as stale when the dates your
  organization counts are more than Stale device days old (30 by default). The daily summary,
  Overview, Devices and the HTML report counted a Mac at exactly 30 days while Offline Outreach and
  the workbook did not (128 against 127 on one fleet), and the workbook's Active Devices,
  Compliance Posture, Device Compliance and Patch Summary Dashboard counted jamf-cli's 14-day flag
  under a 30-day label. The Compliance Posture table lists each Mac's days since check-in, longest
  first, and the Device Compliance sheet fills its days column. The Health Audit's own stale
  finding still comes from jamf-cli, which counts by calendar date.
- Two Macs with the same computer name are two Macs. Devices and Offline Outreach merged them
  into one (one Mac fewer than Jamf had), because inventory rows were joined by name when a
  serial was not yet known. Rows now join on the Jamf ID, management ID, UDID or
  serial number, and never by name alone; a row that names more than one Mac and carries no
  identifier is left out and counted in a Devices warning. The CSV import also reads the
  `JSS Computer ID`, `UDID` and `Management ID` columns.
- A report and a collect no longer overlap. Generate (the Overview and the Generate Reports
  sheet), Export PDF, Export Inventory CSV and Trends' archive are refused while a refresh or a
  scheduled run collects data, and a Refresh, an automatic collect or a scheduled run asked for
  while a report is being written waits ("A report is being generated — try again when it
  finishes"). A report made mid-collect read the morning's summary beside newer snapshots, so
  its tiles and its text disagreed.
- PDF exports hold the whole report, not only its first page. Bars and severity labels keep their
  colours, each section prints as a ruled section, a heading stays with a block that fits on the
  next page, the five security tiles share one row, a long compliance baseline name wraps inside
  its tile and the disclosure arrows no longer print. The Compliance and Security Posture
  templates keep the summary on the first page and start each section on a new one. The HTML
  report's AI summary no longer crowds the heading under it.
- The Reports list's "Source schedule" column guessed from file names and called manual reports
  "Weekly Executive". It is now "Type" (workbook, HTML report, PDF report, inventory CSV, patch
  compliance CSV, period report) and names a schedule only when that schedule's last run wrote the
  file. A workbook's device count shows only when the day's summary still matches it.
- jamf-cli's page progress reads "fetched 147 of 147 records" as an info line in the Logging
  viewer and Run History, not raw JSON in warning colour.
- Trends' 26- and 52-week charts label each month once (one month showed twice); the All range
  labels by year once.
- Extension Attributes' value bars fill their row with the labels beside them, on screen and in
  the PNG export; they were hairlines.
- The Health Audit findings table no longer draws an empty striped row under its last finding.
- Top failing rules on the Overview keep a long rule ID on one line, cut in the middle, with the
  whole ID on hover.
- Backups › Diff shows each changed value as before → after, with the field name when a change
  touched more than one field; long values are shortened in the middle with the full value on
  hover.
- Data Sources explains the Limited / Full Admin label beside the profile name: a note kept on
  this Mac that changes nothing about the credentials.
- Config: the Security Agents header lines up with its fields, and the timestamp example under
  Output shows the current date and time.
- The HTML report header printed "Profile: —", "jamf-cli: —" and "Enrolled: — devices". It now
  shows the profile, the installed jamf-cli version and the number of Macs, and leaves out a
  fact the app does not have.
- The HTML report's profile list was every configuration profile with zero errors, so a failing
  profile never showed. It now reads the profile and app install-error reports.
- Audit findings in the HTML report had blank check, policy and detail columns. They now show the
  finding's name, category, recommendation and affected count.
- Severity labels, bar charts and the Cleanup Analysis tabs in the HTML report had no styling.
  They do now.
- `html.track_history` did nothing in any report the app produced. With it on, the Trends group
  now adds the OS adoption trend and keeps the history file.
- Adding a workspace from the sidebar profile menu no longer crashes the app. Setup looked for
  jamf-cli while the screen was still being built; it now looks after the screen is up and shows
  "Checking for jamf-cli" until it has an answer.
- AI insights no longer call a drop in stale devices a warning, or a 0.1-point FileVault change a
  regression. Each change reads "up 0.1 pp, better" or "down 2.0 pp, worse", the severity follows
  better or worse rather than the direction of a number, and a card with nothing earlier to
  compare with is told not to describe trends at all.
- AI posture insights state each control once, mention warnings only when a Mac is in a warning
  state, and label the oldest and newest macOS in the fleet, so Monterey is no longer called the
  latest. Stale devices are described as devices with no recent check-in, and the model is told
  the app has no device age to talk about.
- An AI insight's last bullet no longer stops in the middle of a sentence, and the card's corner
  label reads "On-Device · Apple Intelligence" instead of "MACOS 27". Settings names the model
  "On-Device Foundation Model (Apple Intelligence)".
- Trends shows a percentage metric's change in percentage points with one decimal ("2.0 pp"), not
  "2% (-3.7%)", colours it by whether up or down is good for that metric, and shows no arrow or
  colour when the change rounds to nothing. Device counts with no good direction stay grey. The
  chart legend names the real snapshot cadence, the page header no longer shows a folder path,
  and the Snapshot Archive note says summaries are written by collect, not by generate runs.
- Profile Status and App Status list the profiles and apps that reported install errors, with
  error and device counts, instead of one blank row. Profile Status highlights a profile at
  `thresholds.profile_error_warning` errors or more. Package Lifecycle drops the upload date, age,
  bucket and size columns when Jamf reports none of them, and says so, instead of showing
  "Unknown" on every package.
- The HTML report no longer says "100% of devices meet all compliance requirements" when Macs
  have security gaps. The summary names the gaps the tiles show, and the compliance score tile
  appears only when the data has per-device failure counts. Security Agent Health counts each
  agent from the extension attribute results, so a fleet with agents connected no longer reads 0
  of N, and the department and building breakdowns and Asset Map show names instead of
  "(unassigned)" and a dash.
- OS Updates reads the update failure scan again. jamf-cli writes an empty list as `null`, which
  made the whole scan unreadable: the screen said "Failure scan not run" and the chip "never"
  while the failures sat in the snapshot. The HTML report's Recent Failures lists those plans
  instead of one empty line, and rows with no date sort after dated ones.
- Offline Outreach shows when each Mac last contacted Jamf. Last Contact read "Unknown" on every
  row because the Jamf timestamps carry fractions of a second.
- Top Failing Rules lists each rule once. The mSCP failed-rules list is one rule per line, which
  the card read as a single rule; a Mac with no scored baseline ("No Baseline Set", "Multiple
  Baselines Found") was ranked as a failing rule. The count-versus-list check in Config Doctor
  no longer reports every Mac as a disagreement.
- macOS Distribution, the Devices legend, the Security Posture chart and the workbook and HTML OS
  tables list a release once. Jamf reports it as both `26.7` and `26.7.0`; both now show as
  `26.7`.
- A security agent value that says the agent is absent or off ("Not Installed", "not running",
  "Disconnected") no longer counts as connected because it contains your `connected_value`. The
  Overview agent card, the daily summary, Devices, the workbook and the HTML report use the same
  rule.
- Config > Columns no longer reports a warning that was not there. Every live workspace carried
  one phantom "Bootstrap Token" warning copied from the demo data, so "Run check" listed three
  OK lines and nothing about it. A column is now mapped or unmapped by its value alone. Where a
  warning does show (in demo mode), it names the column it counts, and "1 warning" and "1 column
  mapped" read correctly in the singular.
- Settings > Data & Charts names all six per-device commands that "Skip expensive collections"
  skips (it listed four), and starts with the switch's position ("On: ..." or "Off: ..."), so the
  text shown with the switch off no longer reads as the opposite of its label. It also says
  scheduled collects still run them.
- The Open Source card in Settings no longer says the command-line tool ships independently. It
  says the app includes its own `jamf-reports` command-line tool, which uses the same config.yaml
  and report engine, and that jamf-cli is installed separately; the version line is labelled
  "jamf-cli:".
- Settings > Sidebar Visibility lists Groups & Searches, so it can be hidden like the other
  screens. The list is built from the sidebar's own groups, so a screen added later gets a switch
  too.
- Config > Branding shows the accent colour you typed in its swatch, instead of always gold. A
  value that is not `#RGB` or `#RRGGBB` shows the colour the reports use then, `#2D5EA2`.
- Data Sources: the snapshot families table has set column widths so it no longer shows a stray
  horizontal scroll bar, and the CSV Inbox folder path and file names shorten in the middle
  instead of breaking mid-word.
- Config > Scoring lines up its pickers: the "FileVault off on a hardware-encrypted Mac" picker
  ends on the same edge as the other four controls' pickers, beside its label when there is room
  and under it when not, instead of starting at the left edge.
- A message that appears at the bottom of the window while another is still up now clears after
  four seconds like the first. Before, it stayed over the page, covering tiles such as Patch on
  the Overview, until you closed it.
- The tiles at the top of an Overview drill-down (a security agent, or a metric such as Patch)
  are all one height, whichever of them carries a caption.
- Offline Outreach, Patch Compliance titles, Policy findings and Extension Attribute definitions
  tables use the window's height instead of stopping at about seven rows with empty space below;
  a short list shows only the rows it has.
- Health Audit > Command health keeps its "Most failed" label on one line; the command pills wrap
  to a second line when they do not fit beside it.
- Devices no longer cuts the Risk pills ("ATTE", "CRIT") or hides the Risk column and the legend
  under the detail panel. The table's columns have set widths, and in a window too narrow for the
  table and the panel side by side the panel sits under the table.
- Backups and Reports headers no longer run their buttons off the window. When the buttons do not
  fit beside the title they wrap onto a second line under it. In the Backups table, Reveal, Diff
  Latest and Delete are shown in full on every row, and report file names that are too long to fit
  shorten in the middle so the date at the end stays visible.
- Reports shows a dash in the Sheets column for HTML, PDF and CSV reports, which have no sheets,
  instead of a 0.
- Backups shows when each backup was made. A backup with no files and no manifest took the date
  its folder was last touched, so backups from May to August read as early September; it now
  uses the date in its name. "Diff Latest" and "Diff Selected" are no longer offered on an empty
  backup, and "Diff Latest" compares with the newest backup that has files.
- Devices rates each Mac one way. The Risk pill in the list and the detail panel's Priority Risk
  section showed different ratings (a Mac not seen for 90 days read Critical in the list and Low
  beside its risk points). Both, the Priority filter, the CSV export and the inventory order now
  use the risk score's bands: Critical, High, Medium, Low and Clean. Not checking in is still a
  risk factor, but it is no longer a rating of its own; patch failures keep their own column and
  filter.
- Patch compliance and Stability read the same on every screen. Overview and Trends showed the
  patch figure re-derived from each day's patch snapshot while Fleet Overview, its profile view
  and the AI insight showed the older recorded figure (35.4% against 31.3% on one fleet, with
  Stability 59.7 against 58.0). The Overview insight, Fleet Overview, the fleet report and
  workbook, the period report and metric alerts now use the re-derived figure too.
- The Overview's EDR score card fills in on the first collect after an update. A day's summary
  written by an older build had no EDR figure, and later collects that day kept it, so the card
  read "No value" next to a Security Agents card showing the coverage.
- Compliance Posture says what each number is out of. The subtitle no longer repeats the first
  baseline's evaluated count for all of them: it gives the range when baselines evaluate
  different numbers of Macs (each counts the Macs that report its own column). Each baseline card
  shows its compliance rate as "465 of 632 evaluated", its evaluated count as "of 664 devices,
  32 No Data", and the donut legend says its percentages are of all devices, No Data included.
- Extension Attributes counts match their labels. The "Total EAs" tile counted the attributes
  that had results (89) under a caption about definitions, next to a definitions table listing
  147. It is now two tiles, "Defined EAs" and "EAs With Results", and the header gives both.
- The Overview says what each device count is. The Top Failing Rules card read "across N active
  devices" next to a smaller Active tile; N is the Macs whose compliance results the card read,
  and it now says "across N Macs with results". The security agent detail says "of N managed
  Macs".
- The Overview's security agent detail no longer says "Trend: Flat" for every agent. The first
  configured agent shows its real direction against the previous snapshot, and the other agents,
  which have no daily history, show no Trend tile.
- The Overview's compliance score card keeps one title. It read "mSCP Compliance" until
  config.yaml loaded and your baseline name after; it now shows the generic "Compliance
  Benchmark" until a baseline label (or Compliance Benchmarks title) is configured. A long
  baseline name is held to one line with the full name in a tooltip, so the card's figure stays
  level with its neighbours. Saving the Config screen no longer writes a baseline label you did
  not set.
- Health Audit numbers agree. The summary's "Affected" tile added commands, policies, groups and
  devices into one figure; it is now "Findings", a count of findings that need a look. The audit
  counts a stale check-in against your Stale device days setting (30 by default) instead of
  jamf-cli's own 14, so its finding name and count change on the next audit. When the Command
  health scan has run, the audit's "Failed MDM commands" row (CRITICAL, 6359 commands in Jamf
  Pro's whole history) is replaced by the scan's "Devices with failed MDM commands" (WARNING, 217
  devices), which now mentions the command total, so the same problem is no longer listed twice in
  two units at two severities.
- The Security Score counts every factor that has data. The score recorded each day weighed
  FileVault, SIP and Firewall only, although the Scoring tab listed eight weights, three of which
  (XProtect, CVE and Secure Boot) nothing in the app measured. Security Posture, the workbook and
  the daily summary now score the same list of factors the same way. The score steps on the day
  the new definition starts, and on any day its factors or weights change: earlier days keep
  their recorded value, the Overview card says the two are not comparable, Trends measures its
  change from that day and says so, the period report withholds the change, and a "drops more
  than" alert on the score skips the comparison. The daily summary now records the Secure Boot,
  bootstrap token and XProtect shares, so alert rules on them can fire.
- A second collect on the same day updates that day's trend point. Before, the day's first
  summary stood for the rest of the day, so Overview and Trends showed the morning's numbers
  after an afternoon collect fetched newer ones. A collect that fetches new data now rebuilds
  the day's summary from the newest snapshots, keeping any value the morning had that the later
  run could not measure; one that fetches nothing leaves it alone.
- Every configured security agent is tracked, not only the first. The daily summary records
  each agent's coverage (CrowdStrike, Nessus, Splunk and any others you list under Security
  Agents), the Overview offers a score card per agent in Customize, and Trends lists each one,
  labelled "<agent> coverage". History for days recorded before this is rebuilt from the dated
  extension-attribute snapshots of the last 21 days that have one, after the screen has drawn. In
  Config > Scoring, "Agent the EDR card shows" (or `security_policy.edr_agent`) chooses which
  agent the Overview's EDR card follows; the score counts each agent as its own factor. A name
  that matches no agent shows the first, and Config Doctor says so.
- A metric on the Overview with no data says "No data yet" instead of 0.0% current, 0.0%
  previous and +0.0pp over 0 summaries.
- The AI Fleet Insight no longer reads a percentage backwards (it said "SIP disabled on 1%" when
  1% of Macs had SIP on). Each device share comes with its other side, changes are given in
  percentage points and marked better or worse, and System Integrity Protection is named in full.
  The insight clears when the numbers behind it change, and the card is hidden, not shown as
  "off", when AI insights are off for a profile.
- Generate Report on the Overview includes the AI summary paragraph when it collects fresh data
  first, not only when it reuses recent data. The paragraph is written from the data the collect
  just gathered.
- Devices, risk ratings and the workbook read a security value one way. A value Jamf did not
  collect, or that the Mac cannot report (still encrypting, ineligible, waiting for a restart, SIP
  not available), is no longer a security gap; off, none, inactive, missing, decrypting, decrypted
  and a paused encryption now are. "No Partitions Encrypted" no longer counts as encrypted, the
  CSV export's FileVault partition counts (0/1, 1/1) are read, and "Running", "Connected" and the
  firewall's "Block all incoming connections" read as on, "Disconnected" and "Unconnected" as off.
- The Executive Summary's P0 count now includes SIP and Firewall gaps (it counted FileVault only,
  under a label that names all three). Device Security State shows UNENCRYPTED and a paused
  encryption as red (they were green) and shows values Jamf could not collect as neutral instead
  of red. The CSV Security Controls sheet counts values such as "Not collected" as Unknown instead
  of Non-Compliant, and reads Gatekeeper's "App Store" settings as compliant. The Devices CSV
  export labels a hardware-encrypted Mac with FileVault off as the screen does, instead of
  "UNENCRYPTED" beside a risk of OK.
- On jamf-cli workspaces the Devices screen read bootstrap token escrow from a field Jamf Pro does
  not send, and fell back to whether escrow is allowed. It reads each Mac's escrow status, so
  bootstrap gaps and risk points change: a Mac that has not escrowed its token gains them, and a
  Mac that cannot escrow one shows as unknown. A CSV export's empty "Bootstrap Token Escrowed"
  cell no longer borrows "Bootstrap Token Allowed".
- The Compliance and Security Posture screens read their snapshots in the background, so a large
  fleet no longer stalls them. With the policy's hardware rule at `ignore`, FileVault is graded
  over the Macs that are counted, as the score is; when no Mac is left, the score card says why.
- `output.keep_latest_runs` of 0 moved the report just written into the archive, and a negative
  value crashed. A value below 1 is now treated as 1.
- Saving a boolean custom EA whose expected value is the word "true" no longer makes config.yaml
  unreadable. `html.track_history` and `history_file` read as the rest of the file does (`True`,
  `"true"`, a trailing comment, Windows line endings, `html: {...}`), and the Devices screen reads
  `stale_device_days` under a `thresholds:` line with a comment, or in `{...}` form.
- A workbook generated with the shipped default config no longer comes out with no tabs: an empty
  `sheets.only` list means no restriction.
- EDR coverage counts Macs that share a computer name as separate Macs, on the Overview's Security
  Agents card and in the daily summary, so the recorded figure can rise slightly on fleets with
  repeated names. The card reads "N of M Macs". On Devices, an agent with no connected value set
  counts any reported value as connected, matching the Overview.
- Overview: changing profile or sections no longer lets an older read replace the cards. Top
  Failing Rules says how many Macs it counted, an agent card no longer shows "0 not installed",
  and the "data is out of date" prompt for inventory and scan data checks every report the profile
  collects, ignoring reports turned off with `jamf_cli.collect_skip` or the skip-expensive setting
  and reports that cannot be collected until something changes, such as a missing privilege, which
  the health banner names.
- Demo mode no longer runs jamf-cli when the app starts or when you refresh.
- The weekly scan refreshes DDM status and MDM command health even when Jamf refuses the patch and
  software-update failure reports (an API role without those read privileges); the run is still
  reported as failed for those reports, and an unreachable server still stops it before the scan.
  The background item no longer retries a collect up to three times in a day when every missing
  source failed in a way a retry cannot fix (Managed Software Update Plans off, a missing
  permission, a policy refusal); sources rejected for credentials are still retried once you
  re-authenticate. When the background item cannot save its own schedule state, Run History shows
  a failed "Background item" run that says why.
- `jamf-reports` with an unknown or removed command, such as `school-scaffold`, prints an error
  and exits non-zero instead of opening the app.
- The workbook's Mobile Fleet Summary and Mobile Inventory sheets agree with the Mobile Fleet
  screen: a count nobody reported reads "Unknown" instead of 0, devices with no management state
  are no longer counted as Unmanaged, and model, serial and device family are read from the
  sections that carry them. A chart label or patch title containing `<!--` can no longer hide the
  rest of the HTML report, a device name containing U+FFFE or U+FFFF can no longer corrupt the
  workbook, a corrupt snapshot number outside the integer range no longer crashes report
  generation, and patch failures without ids show as separate rows.
- First-launch setup says why a profile failed: a workspace the app could not create is no longer
  blamed on jamf-cli sign-in. When setup creates no workspace for any profile, the screen stays
  put with the causes shown and offers Skip. The Platform API connection check gives up after 60
  seconds and reports that no answer came. Settings no longer drops the "checking..." state of a
  profile's token check when you switch profiles.
- Protect shows Full Disk Access as "Unknown" when Jamf Protect has not reported a status, instead
  of "No", and the Protect alert timeline and Extension Attributes selection reset when you switch
  profile or demo mode.
- The built app no longer opts in to automatic or sudden termination, so macOS does not end it
  mid-run when it looks idle.
- Extension Attributes → EA Definitions shows each attribute's data type as Jamf Pro names it
  (Integer, String, Date). It used to label every Integer attribute "percentage".
- The workbook's EA Definitions sheet fills in the Data Type column, which was blank for data
  collected with jamf-cli. It uses the same names as the app's EA Definitions screen.
- Leaving Settings stops its connection checks. It used to keep starting a jamf-cli run for
  each remaining profile, and switching profiles while Settings was open could mark a
  connection's token invalid when it wasn't.
- The Reports screen lists the folder your `output_dir` names. Reports saved to a shared folder
  (with `output.allow_absolute_paths: true`) used to be missing from the list, and the header,
  Reveal in Finder, Open, Quick Look and the PDF and CSV save panels pointed at the workspace's
  Generated Reports folder instead. A folder the app will not use still falls back to Generated
  Reports, and a system or credentials folder is still never opened.
- Run History shows a run that has not finished as "Running", not as a warning with no duration,
  and dates every row at the run's start instead of its last write.
- The status bar shows a running collect for as long as it runs, including the automatic ones. It
  no longer goes back to "Ready" when you open Fleet Overview, and Fleet Overview no longer says
  "Fleet data refreshed" when it only reloads from disk.
- CSV files saved with Windows line endings import their rows. Before, a csv-assisted report
  came out with empty CSV sheets and Devices showed no rows from the CSV.
- A malformed value no longer crashes the app or a scheduled run: an alert threshold or a
  summary number far out of range, a huge disk-use or failed-rules cell in a CSV, or a
  config.yaml nested more than 64 levels deep (Config Doctor lists that line). An alert
  threshold above 1,000,000,000 is ignored and Config Doctor says so, a summary holding an
  out-of-range number is skipped as corrupt, and a config.yaml over 4 MB is refused with a
  message naming it.
- `output.archive_dir` set to the same folder as `output_dir` no longer deletes older reports:
  the run log warns and nothing is archived.
- One malformed release in the SOFA feed no longer drops the macOS-current and XProtect-current
  factors from the Security Score; only that release is skipped.
- The app no longer hangs at launch or in a scheduled run when jamf-cli prints a long profile
  list, or when `jamf-cli --version` never answers (it is stopped after 60 seconds).
- Compliance Benchmark reports work for a profile whose name starts with `-`.
- Re-scaffold no longer hides a config.yaml edit made after the Config screen opened: Save asks
  you to reload, as it does after any outside edit.
- A tick-lock file naming process 0 or 1 no longer holds off scheduled runs, and the health
  banner ignores a check that finished after you switched profile.

### Security

- Snapshot retention archives or deletes only files named like the app's own snapshots and daily
  summaries. A `jamf_cli.data_dir` pointed at another folder could have had its files moved into
  the workspace archive, or deleted.
- The HTML report and its PDF list at most 100 stale Macs, 25 recent failures and 10
  least-compliant Macs, as 2.8.3 did; the rest are in the workbook. A shortened list reads
  "Show 100 of 150". The report is forwarded, and these lists name Macs, serials and users.
- `html.history_file` must be a `.json` file, and the app adds to it only when it already holds
  report history. It no longer overwrites any other file it is pointed at, config.yaml included.
- With `output.allow_absolute_paths` on, report, archive and history paths can no longer reach
  `/Applications` or a file or folder directly in your home folder whose name starts with a dot
  (`~/.zshrc`, `~/.netrc`, `~/.docker`), however the path is capitalised and whether or not it
  exists yet. A workspace root keeps the 2.8.3 rule.
- jamf-cli must be signed with Jamf's Developer ID certificate. A binary that only carries
  Jamf's team identifier in an ad-hoc signature is refused.
- A backup always uses the workspace's own jamf-cli profile. A different `jamf_cli.profile` in
  config.yaml, which another Mac sharing the folder could set, is ignored with a warning.
- Copied and exported logs (Run History, Settings › Logging) remove the Jamf server address and
  the profile's tenant and environment IDs, as diagnostic bundles do. Teams Workflows and Power
  Automate webhook URLs are masked in logs and bundles. A bundle's config.yaml replaces exception
  approvers and descriptions with placeholders.
- `jamf_cli.collect_skip: [sofa]` stops the SOFA feed request, the only one the app makes to a
  host other than your Jamf servers. The last feed fetched stays in use.
- CSV exports quote and guard a value holding a Windows line break, so it cannot start a formula
  row, and the Health Audit CSV gets the formula guard the other exports have. Commands the app
  shows for copying quote every value.
- Device detail from jamf-cli is staged in a private temporary file, not a predictable name in
  the workspace, and jamf-cli never reads from your terminal.
- The copied email list in Offline Outreach skips an entry that holds more than one address.
- The jamf-cli dashboard embedded in the HTML report cannot make network requests of its own,
  change its base address or submit a form: its frame allows only its own inline styles and
  scripts and `data:` images.
- With `jamf_cli.require_manifest` on, report generation also checks the saved jamf-cli
  dashboard page against its manifest, and stops if the page was changed after collect. The
  page runs in the HTML report, so it gets the same check as every other snapshot.
- Diagnostic bundles remove the profile's tenant and environment IDs from logs and other captured
  text, including the ID jamf-cli repeats in "Environment not found" errors.
- The inventory CSV export guards a cell that starts with a tab or a carriage return the way it
  already guarded `=`, `+`, `-` and `@`, so a spreadsheet does not read such a cell as a formula.

### Dependencies

- Reviewed jamf-cli 1.32.0 (2026-10-03). Its credential and path hardening, MCP additions and
  identifier changes do not touch the read-only commands the app runs, so nothing changed here.

## [2.8.3] - 2026-09-29

Every jamf-cli profile name works in Jamf Reports, whatever it contains: spaces, dots, accented
letters and punctuation included.

### Fixed

- Every jamf-cli profile name works, whatever it contains: spaces (`Acme Prod`), dots
  (`acme.prod`), accented letters (`Zürich`), punctuation, or a leading `-`. Setup, collect,
  schedules, Run History and the Reports list use the name exactly as jamf-cli spells it.
  Workspace folders and file names keep the name and encode only what a folder name can't hold
  (`a/b` becomes `a%2Fb`), so existing workspaces keep their folders. The app still can't use a
  name with a line break or tab, one that starts or ends with a space, or a very long one, and
  setup says which. On the `jamf-reports` command line, give a name that starts with `-` as
  `--profile=-name`.
- A workspace folder for a profile with a dot in its name, which earlier versions stopped
  listing, belongs to that profile again.
- A copy of a workspace folder (Finder's `prod copy`) is no longer listed as a profile of its
  own, so runs across all profiles no longer try it and fail.
- A profile named `true`, `false` or `null` no longer makes its workspace's `config.yaml`
  unreadable.
- Names that differ only by letter case now include accented letters (`Zürich` and `zürich`),
  and the app keeps them apart the same way it keeps `Prod` and `prod` apart.
- The Reports list reads a profile name that contains a date, or is only digits (`2024`), from
  a report's file name correctly.
- Commands the app shows for copying quote a profile name that needs it.
- `--exclude-profiles` and `jamf-reports schedules add --exclude` take a comma inside a profile
  name written as `%2C`, and a percent sign as `%25`.

## [2.8.2] - 2026-09-29

First-launch setup works with jamf-cli profiles whose names have capital letters, and the Reports
screen keeps profiles that share a folder apart.

### Changed

- Tracks jamf-cli v1.31.1 (was v1.30.0). Nothing the app runs changed its flags or output. With
  jamf-cli 1.31.1 or later, group member counts from jamf-cli's audit and unused-groups analysis
  are correct; that fix is in jamf-cli.

### Fixed

- First-launch setup works with jamf-cli profiles whose names have capital letters, such as
  `Acme-Dev`. Setup used to fail every such profile with "Workspace not found", and the rest
  of the app treated them as unusable; since jamf-cli can't rename a profile, the only way round
  it was adding each connection again. Their schedules and Run History records work too.
- A jamf-cli profile the app still can't use, such as one with a space or a dot in its name,
  shows on the setup screen as unavailable with the reason, instead of failing when setup runs.
  Choosing it from the profile menu says why instead of doing nothing, the app no longer opens
  on it when another profile works, scheduled runs across all profiles skip it rather than
  failing every time, and managed automation no longer ends up with no runs at all when that
  profile is listed first.
- Two jamf-cli profiles whose names differ only by letter case (`Prod` and `prod`) would share
  one workspace folder, so the app uses one of them: the one that already has a workspace, or
  else the lowercase one. The other shows as unavailable with the reason, is never opened or
  scheduled, and can't bind or collect into that folder. Onboarding refuses a new name that
  differs from an existing workspace only by case.
- Setup and collect name what went wrong with a workspace instead of reporting it as not found:
  an unsupported profile name, a folder that couldn't be created, or a `config.yaml` that
  couldn't be read.
- The one-time permission tightening after an update touches only workspace folders (those
  with a `config.yaml`), so other folders kept in the workspace location keep their permissions.
- When several profiles save reports to the same folder, the Reports screen keeps each
  profile's reports apart: choosing `acme` no longer also lists `acme-dev` reports. The profile
  menu is now a checklist, so you can show one profile, several, or all of them.
- In that same shared folder, keeping only the latest runs no longer moves another profile's
  workbooks: `acme` used to count `acme-dev`'s workbooks as its own and move the older ones into
  its archive folder.

## [2.8.1] - 2026-09-26

Jamf Platform API profiles collect Compliance Benchmarks, setup catches a wrong environment ID,
and a source that fails for want of a permission says which one. The Overview shows your
tenant's real data in every section, and you choose what it shows.

### Added

- The Overview is yours to arrange. **Customize** (in its header) lists every section and score
  card: show or hide each one, move it up or down, and see which ones this profile can fill.
  Reset to Defaults puts back the standard layout, which is the order the Overview has always
  used.
- macOS Distribution, Top Failing Rules, Security Agents and Recent Activity now show your
  tenant's data. They used to appear only in demo mode. macOS Distribution comes from the
  inventory summary every collect writes; Top Failing Rules from Compliance Benchmarks on a Jamf
  Platform API profile, or from your mSCP failures-list extension attribute; Security Agents from
  the agents listed in Config; Recent Activity from the device inventory.
- A section your profile cannot fill says what it needs in one line, with a button to the screen
  that fixes it and a control to hide it.
- The EDR agent score card, its trend and the security score's EDR weight fill on jamf-cli
  profiles, from the first security agent in Config and its extension attribute. They were always
  empty there before. An agent with no connected value counts any value it reports as connected,
  as Run Check says.
- Run Check says when a custom extension attribute has no CSV export to build its report sheet
  from. It warns, or only suggests when that attribute is already collected and usable in period
  reports.
- The Managed Devices trend shows mobile devices for days before 2.6.0, from the dated mobile
  device snapshots already in your workspace.
- Click a slice of the Mobile Fleet supervision chart, or its legend row, to show only those
  devices in the Mobile Devices table. A chip above the table shows the filter and clears it.

### Fixed

- Compliance Benchmarks fill on Jamf Platform API profiles. Each collect lists the tenant's
  benchmarks and fetches rule and device results for each; with several, the screen has a
  benchmark picker, and the workbook sheets gain a Benchmark column. Leave
  `platform.compliance_benchmarks` empty to collect every benchmark, or list titles to collect
  only those. Titles must match exactly, case included; when none of them is on the tenant, Run
  History and the health strip say so and the last results stay.
- Validating a Jamf Platform API profile checks the environment or tenant ID with the gateway,
  in onboarding and in Update credentials. A rejected ID stops setup and says where the right one
  is; an ID with no Jamf Pro behind it, including an environment with no tenant in it, is a
  warning.
- Tenant-level Jamf Platform API profiles no longer try to collect Compliance Benchmarks or
  blueprint status, which Jamf Account does not let a tenant-level integration read. Run History
  and the Compliance Benchmarks screen say why.
- Onboarding and Update credentials no longer offer the Organization scope level, which reaches
  no Jamf Pro data. A profile already set up that way now reports that the gateway rejected its
  scope level, and is no longer retried every hour.
- A source that fails because the credential lacks a permission, or because the gateway rejected
  the ID, is named in the health strip and in the Run History warning line with jamf-cli's full
  hint, and is no longer retried every hour.
- When every source fails, the error says whether the gateway rejected the ID or nothing was
  readable instead of blaming the network, and a collect where commands exited 0 but nothing
  was saved is reported as failed.
- Setup instructions name Jamf Account's Integrations page and Jamf Protect's Administrative →
  API Clients. The permission-denied explanation names both the Jamf Pro API role and the Jamf
  Account integration; the expired-credentials explanation notes integrations last six months
  and that a gateway URL in another region fails the same way.
- An environment with no blueprints saves an empty blueprint list instead of failing every run.
- When DDM status comes back empty, Run History says the environment may have no declarations
  or the integration may lack Deployment > Declarations reporting, and it is no longer retried
  every hour.
- When Managed Software Update Plans is turned off in Jamf Pro, Run History and the health strip
  say so for OS update status and failures, and those sources are no longer retried every hour.
  Turn the setting on, or list them in `jamf_cli.collect_skip`.
- When jamf-cli cannot read patch policies, Run History gives its reason, and a missing
  permission is no longer retried every hour. It no longer calls the output unreadable.
- The device scan's permission warning names what jamf-cli reports as missing, or both the Jamf
  Pro API role privilege and the Jamf Account permission when it names nothing.
- Run History no longer drops the last warnings jamf-cli prints before it exits. When jamf-cli
  exits without an error code, those warnings are how the app recognises a missing permission,
  no blueprints or no DDM data, so each was sometimes missed.
- Jamf School workbooks show each device's OS, managed and supervised state, device group member
  counts and stale devices, and School Overview lists one row per line. Columns jamf-cli never
  provides (app install counts, profile categories, location addresses, user roles, teacher
  names) show what it does provide instead, and location columns are labelled as IDs. OS Versions
  counts each platform separately, so macOS 26 and iPadOS 26 are two rows.
- Jamf Protect alerts and computers appear on the Protect screen, which had never loaded them,
  and plans load even when a plan has telemetry assigned. A disconnected Mac reads Offline
  instead of Online, and the Protect sheets show what Jamf Protect provides (alert analytics, CIS
  IDs, plan telemetry) in place of fields it never returns.
- The HTML report's Protect Alerts and Insights Drift sections read the snapshots a collect
  writes, so they show collected data instead of an empty state. An alert row names the Mac, the
  event type and the day it arrived; Insights Drift compares failing-device counts per insight.
  Both empty states point at Collect now rather than a jamf-cli command that does not exist.
- The Protect screen counts High alerts where it counted a Critical severity Jamf Protect never
  sends, includes Informational alerts in the severity totals, and shows alert status as New,
  In Progress, Resolved or Auto Resolved with colours that match. Demo data uses values Jamf
  Protect actually sends.
- Demo mode no longer shows the health strip from the profile you were using before you switched
  to it, with its failing sources and a Collect now button that did nothing. Device Lookup's field
  and button are disabled in demo mode instead of offering a lookup that could not run.
- Demo mode's numbers agree with each other: the fleet is 524 Macs on every card (the Active
  Devices tile said 527), the EDR score card matches the CrowdStrike agent card, the Security
  Score card has a trend instead of "--", and demo headers no longer warn that a deliberately
  fixed dataset was "updated 151 days ago".
- Demo mode describes one 524-Mac fleet on every screen. Security Posture, Compliance Posture,
  Compliance Benchmarks, DDM, Extension Attributes, Offline Outreach, Health Audit, Jamf Protect,
  Patch Compliance, OS Updates, Policy & Profile Health, Mobile Fleet, Groups & Searches, Trends,
  Generated Reports and Backups now show the Overview's Macs, macOS versions, compliance bands and
  schedules, dated on or before the demo's own date. The sidebar badges count the demo's reports,
  trend weeks, profiles and schedules, and the Overview's Security Score ends on the Security
  Posture ring's value.
- Demo mode's Automation, Run History, Data Sources and Settings show the demo's schedules, runs,
  workspace and connections instead of this Mac's, and the toolbar chip says jamf-cli is not used.
- Demo mode no longer reads or writes this Mac's workspaces, even one that shares the demo
  profile's name, and no longer runs jamf-cli. Controls that would (reveal, export, save, run,
  delete, refresh, update jamf-cli) are disabled with a note saying they need a live profile.
- Turning demo mode off no longer deletes the workspace and schedules of a real jamf-cli profile
  that happens to be named like the demo's (meridian-prod), or of any workspace by that name that
  holds snapshots, summaries or backups, such as a shared folder another Mac collects into. This
  Mac's jamf-cli does not have to know the profile. Finishing setup from demo mode also
  clears what earlier demo sessions left behind, as turning it off in Settings always did.
- Offline Outreach's Dormant tier reads 181+ days instead of overlapping Inactive by a day. OS
  Updates labels its plan tile Total Plans, since it counts completed and failed plans too, and
  Compliance Posture marks its per-OS breakdown as a control-gap count when mSCP baselines are
  shown above it.
- Data Sources shows when `pro computers list` last collected. It said "not cached" on every
  workspace, because it looked under an older folder name.
- Opening a workspace folder that has not been created yet says so, instead of saying the folder
  is outside the app's allowed folders.
- In a window narrower than 1,100 pt the sidebar shows its icons only, which leaves the page more
  room; widening the window brings it back, and ⌘0 still sets it the way you want.
- At the smallest window size, Devices, Config and the first setup step no longer push the
  sidebar out of the window: the Devices search field moves above the filters, Config's tabs use
  shorter names, and the setup badges wrap.
- Mobile Fleet's Mobile Devices table and Config Profiles card list their devices and profiles.
  They showed only their titles.
- Trends charts with a single line no longer show a "Band" legend underneath, and the headline
  number no longer shortens to "5…" or disappears in a small window.
- DDM Blueprints' expanded device lists sit under their heading instead of mid-card.
- Trends shows a dash, not 0%, for a metric with no snapshots in the range. Lines stop at a gap in
  the data instead of drawing across it, and the Managed and Active Devices axis fits the size of
  the fleet rather than starting at 1,000.
- Mobile Fleet counts devices that report no supervision state as Unknown, so the donut adds up
  to the device total, and the selected slice and its legend row stand out. Its tile rows fill
  the page width, and its tables end at their last row instead of blank striped rows.
- OS Updates shows plan states as words ("Completed", "Exception") instead of Jamf's codes. The
  collect command it and DDM Blueprints print when there is no data now names the profile, so it
  runs as pasted, and "Data refreshed" appears once the screen has reloaded, not before.
- Devices says when a filter matches no devices, keeps legend words whole, lines up the detail
  panel's values, and keeps file extensions and kind names visible in the source names.
- Data Sources keeps the jamf-cli card's labels on one line and its command names whole, and
  the Client Secret field is the same height as Client ID.
- The Overview score cards show their whole title, and side-by-side cards end level.
- The setup step strip fits a small window, and a workspace name is checked once you type one.
- Sidebar rows keep to one line and pass under a divider at the top and bottom.
- In demo mode the log viewer shows demo entries instead of this session's own log.
- With JamfReports turned off in Login Items, the health strip says "Automation is off" instead
  of "1 scheduled run is failing".
- Generated Reports' profile menu lists profiles with a hyphen or underscore in the name, such as
  acme-prod, which it used to leave out or cut short.
- Security Posture no longer tells you to run a collect to add EDR, mSCP, XProtect, CVE and Secure
  Boot to its score. Its score comes from the security report, which has none of them; the line
  now says they are not scored there.
- Leaving the Automation or Schedules screen no longer rewrites the profile's config.yaml, or
  creates one, when the notification settings were not changed.
- The Config screen's Platform tab no longer calls the Jamf Platform API a preview or public
  beta. The gateway is generally available, and the tab's setup note now points to Jamf
  Account's Integrations page and Settings → Add connection.
- Compliance Benchmarks and the DDM screen date their data by when it was collected, not by
  when a sync service last touched the file, so an old snapshot in a synced workspace no longer
  reads as fresh.
- Fleet Overview's summary tiles line up and share one height, and a profile card's stability
  score is no longer hidden under the card's chevron.
- The stale-days control on Devices is its natural size instead of stretching across the header.
- Overview score cards line up in rows of one height. A card with no data says "Not reported by
  this profile" and, on hover, what it needs, instead of a bare "--". Patch Compliance is labelled
  as the average across patch titles, which is why it can differ from the device-weighted figure
  on the Patch screen.
- A Mac whose last check-in time includes milliseconds, as Jamf Pro often sends it, now has a
  contact age on Devices and Offline Outreach instead of none.
- A device scan that missed a few Macs no longer sets off a same-day retry that could not
  rescan, and a collect that fetched nothing no longer dates cached numbers today on a fleet with
  no DDM-enabled Macs.
- The Patch screen keeps its failure list when jamf-cli sends an ID as a number or leaves out a
  username, and a patch report with no failing devices is no longer recorded as a failed collect.
- DDM status counts a device listed twice in the inventory once, and a malformed status reply no
  longer drops the declarations after it.
- The OS Updates error-devices table shows the first 50 devices and how many more there are, like
  the failed-plans table beside it.
- When the DDM screen shortens its blueprint or declaration list, it now points you to the
  workbook's **Blueprint Status** and **DDM Status** sheets. It named "Platform Blueprints" and
  "Platform DDM Status", sheets the workbook no longer has.
- While the app is open, a source whose credentials were rejected is no longer re-collected every
  hour. It stays in the health strip until you re-authenticate and press **Collect now**, or a
  scheduled run tries again.
- The Overview's Inventory/Scan refresh prompt no longer disappears after a refresh that finished
  without collecting the scan data. It stays until that data lands.
- A **Run now** request queued behind a long run is no longer lost if the background item stops
  before reaching it. If the background item cannot record that a schedule started, it skips only
  that schedule, still runs the rest and sends the overdue digest, and logs the problem to Console.
- Scheduled scans no longer skip a week. A weekly scan that started a few minutes earlier than
  the week before found its sources not yet due and waited another seven days, and the two-day
  inventory sources on a daily schedule ran every third day for the same reason. A source now
  counts as due up to an hour early.
- `jamf_cli.collect_skip` works again; it had been read and then ignored. Listing
  `patch-device-failures`, `profile-status`, `update-status` or `update-device-failures` stops
  collect from running those per-device-heavy reports, which can stall an on-premises server, and
  the health strip no longer reports them as missing.
- On a shared workspace, Jamf Protect is no longer collected when this Mac stands down for another
  Mac or when today's collect already ran. The run log says Protect was skipped.
- `jamf-reports help <command>` prints that command's help, as the Command Line guide says,
  instead of opening the app.
- Building from source: `build-pkg.sh` rejects a malformed app version such as `2x8`, and
  `package-dmg.sh` rejects a build number that is not a whole number.
- The Devices table and detail panel no longer show a Mac with FileVault off as a green check.
  "UNENCRYPTED", "Not Enabled", "NOT_ESCROWED" and "Not Installed" read as failing, a Gatekeeper
  setting reads as on, and a value Jamf did not collect reads as unknown.
- Mobile Fleet no longer shows 0% passcode compliance, 0% Activation Lock, a "Clean" jailbreak
  status or 0 managed apps when the collected inventory does not contain that data. Those tiles
  show a dash and say why.
- The Mobile Devices table's Type column shows iPad or iPhone instead of "iOS" for every device,
  and the mobile workbook sheets report shared iPads instead of "No" for every device.
- The workbook's mSCP Compliance sheet and the Devices risk score read extension-attribute
  results in every shape the rest of the app reads, instead of skipping some.
- The Compliance Benchmarks and DDM Blueprints screens, config.example.yaml and the Configuration
  guide no longer tell you to set `platform.enabled` and `experimental.platform_features_enabled`,
  which nothing reads. A jamf-cli profile with the platform auth method is what collects Platform
  data, and those two screens also need Platform API under Settings → Experimental Features.
- The HTML report's Intervention Required list ages each Mac by its last check-in again, not by
  its last inventory update. Devices, Offline Outreach and the Overview also show the last
  check-in for Macs the device compliance report does not cover. Jamf Pro's v4 inventory API,
  which jamf-cli has used since 1.28.0, renamed the field.
- Acknowledgements… in the app menu no longer quits the app on a Mac other than the one that
  built it, and the license and notices it shows now ship inside the app.
- The HTML report shows an `&`, quote or `<` in a Jamf Protect insight label or an Exception
  List entry as typed, not as `&amp;` or `&#39;`.
- After Update credentials, collect and the health strip use the connection's new auth method
  and scope level straight away, not after a relaunch or a visit to Settings.
- Config → Re-scaffold from CSV shows the merged column mappings on the Columns tab at once, and
  Save no longer puts the old ones back. Unsaved edits elsewhere on the Config screen stay.
- Switching profiles just after editing a webhook URL no longer saves the next profile's
  notification settings, URL included, into the first profile's config.yaml. Customize Reports
  reloads its chart options when you switch profiles or leave demo mode, so Apply saves the
  right profile's values.

### Removed

- `protect.data_dir`. Its only reader was the HTML report path that looked in the wrong place;
  Protect snapshots live with every other snapshot under `jamf_cli.data_dir`. A workspace that
  still sets the key is unaffected — it is simply ignored.
- The `jamf-reports school-scaffold` command. It wrote a `school_columns` section that the app
  never read, so it never affected a report. `school-check` is unchanged, and a config.yaml that
  still has `school_columns` keeps working; the section is ignored.
- The `experimental:` block in config.example.yaml. Nothing read it.
- The `protect` block's `use_cached_data` and per-sheet `enabled` switches, and the
  `school_cli` block's `data_dir`, `multi` and `use_cached_data`, from config.example.yaml.
  Nothing read them: Protect and School snapshots live under `jamf_cli.data_dir`, and each
  Protect sheet is written when its data landed. A config.yaml that still has them keeps
  working; they are ignored.
- Customize Reports' sheet toggles, Executive preset and workbook preview, and its OS Adoption,
  Compliance Trend and Device State Trend switches. None of them was saved or used when a
  report was generated, yet Apply said Saved. The screen keeps the two chart options that do
  save, and says how to generate a shorter template with the command-line tool. Apply also no
  longer saves unsaved changes from the Config screen along with them.

### Changed

- Tracks jamf-cli v1.30.0 (was v1.29.0). Nothing the app runs changed: no command was renamed
  or withdrawn, every flag it passes is still there, and the same reports come back byte for
  byte. v1.30.0's breaking change is to the Classic `scope` command, which this app never calls.
  The supported floor stays v1.18.0.
- The patch figure in period reports, fleet insights and the workbook's trend chart is labelled
  as an average per patch title, since it is not weighted by devices like the Patch screen and the
  Executive Summary.
- An empty `platform.compliance_benchmarks` list collects every benchmark on the tenant. The
  2.8.0 example config said an empty list skipped the compliance sheets; list titles to collect
  fewer.

### Security

- Diagnostic bundles redact every device name, serial and user name found in the workspace. On a
  fleet with more than 5,000 of one kind, the shortest could previously be left in log excerpts.
- Connecting Jamf Protect or Jamf School checks jamf-cli's code signature before handing it the
  client secret or API key, as Jamf Pro setup already did.

## [2.8.0] - 2026-09-14

### Added

The DDM screen now works on every Jamf Pro profile, on-prem included. A new
per-device scan (weekly, with the other scan-tier collections) asks each
DDM-enabled Mac for its declaration and software-update status, and the screen
shows how many Macs have DDM on, how many have reported, which declarations
are inactive or invalid and on which Macs, and which DDM software updates are
pending or failing. The Blueprints sections still need a Platform API profile
and simply do not appear elsewhere.

The same scan reads each Mac's MDM command history. The Health Audit gains two
"Command health" findings — Macs with a failed command, and Macs with a command
pending for more than seven days — each routed to the Devices screen, whose
detail panel now shows a Mac's DDM status and command health beneath its
inventory. Two workbook sheets, "DDM Device Status" and "MDM Command Health",
carry one row per Mac. Nothing is changed in Jamf: clearing a failed command
stays a console action.

Only a fixed set of status-item keys is ever kept; the device's push token and
per-declaration server tokens are dropped before anything is written. The scan
honours the "Skip expensive collections" setting. On first launch after
upgrading, the health strip may show the two new sources as never collected
until the next scan runs; the weekly scan or Collect now clears it. The scan
backs off for the rest of the run if Jamf Pro rate-limits it. If jamf-cli
rejects a call part-way through while your credentials are fine — a token that
expires mid-request, or a token request that hits a network blip — the scan
gets a fresh token and retries that call once. After a failed run it waits for
its normal weekly cadence rather than retrying every hour, unless the failure
was your credentials: once they are fixed, the next pass scans. Collect now
still runs it immediately.

- `jamf-reports schedules list|add|remove|run` — hand-built schedules are
  scriptable for the first time.

### Changed

macOS Sequoia 15 or later is now required to run the app; macOS 14 no longer
receives security updates from Apple, so support for it has been dropped. The
app and installer are built for Apple silicon (arm64) only — on an Intel Mac,
build from source instead. CI now also builds on GitHub's Xcode 27 preview
image as an early warning for the upcoming Xcode 27 release.

The app tracks jamf-cli 1.29.0. On 1.29.0 and later it uses that release's
renamed commands for device enrollments, mobile device details and DDM status
(the old names keep working until March 2027, with a warning on every run), and
it saves a new profile before checking it, as it does on every earlier
version. jamf-cli 1.18.0 remains the minimum.

Connecting a Platform API profile now asks which scope the integration was
created at — environment (the GA default), tenant, or organization — instead
of assuming a tenant ID.

- Scheduling no longer writes files into `~/Library/LaunchAgents`. One
  app-owned background item ("JamfReports" under Login Items › Allow in the
  Background) wakes every five minutes and runs whatever schedule is due, so
  a schedule set for 06:20 starts by 06:25. Managed automation and hand-built
  schedules both run this way; hand-built schedules now live in
  `~/Library/Application Support/JamfReports/schedules.json` and survive
  moving or updating the app.
- On first launch, existing JamfReports LaunchAgents are imported. Managed
  ones are archived and removed at once; hand-built ones stay loaded until
  you retire them from the Automation screen, and run twice per fire until
  you do — the screen says so.
- A missed run (Mac asleep, logged out) catches up once on the next wake for
  collect schedules; generate-from-cache and backup schedules only run when
  the missed time is within the last 15 minutes, as before.
- A collect schedule that fails or comes back incomplete — the Mac was off the
  VPN, a source did not land — is retried the same day, whether or not the app
  is open: an hour later, then two hours after that, then four, and then not
  again until its next scheduled time. A retry only fetches what is still
  due. Report and backup schedules are not retried.
- A long run, such as a device scan across hundreds of Macs, no longer lets
  the next wake start a second run beside it.
- If macOS shows the background item as off, the Overview banner says so with
  an "Open Automation" button, and the Automation screen itself has an "Open
  Login Items" button to fix it — instead of every schedule reading as
  overdue. Neither appears when nothing is scheduled, because the background
  item is then off on purpose.
- While the app stays open it re-checks every 30 minutes for data that is
  behind and schedules that are overdue, not only at launch and when it comes
  to the front.
- On a new workspace, sources that have never been collected read as "not
  collected yet" instead of "far behind schedule".

### Removed

- The "Software from … can run in the background" notification on every app
  update, which came from each LaunchAgent being re-registered when its
  binary changed. The 2.8.0 executable-path check and the Config Doctor
  "not in an Applications folder" row are gone with the plists; the banner
  on the Automation screen stays.

### Fixed

Refresh all now clears the Overview "scan data is missing or more than 2 days
old" prompt once it has collected the per-device tiers. The prompt kept its
launch-time verdict until its own button was used, so a toolbar refresh looked
as if it had skipped the scans it had just run.

Devices, Offline Outreach and the per-device security columns now populate on
workspaces that collect only through jamf-cli. Collect asks Jamf for the user,
location, security and disk-encryption inventory sections explicitly; without
that, jamf-cli returns only the general, hardware and OS sections, and every
device read as Unassigned with no email. When Jamf keeps the address in the
Username field and leaves Email blank, outreach uses that address.

Patch Compliance shows device failures again. jamf-cli writes the attempt number
as text and the app accepted only a number, so the whole failure list decoded as
empty — "Devices with Failures: 0" beside 85 failing titles.

OS Updates now reads the weekly update-device-failures scan, so the failed-plan
and error-device tables fill in and the freshness chip stops saying "never"
after a scan has landed.

The device detail panel no longer shows a field's own name as its value when
Jamf has nothing for it; those rows now read N/A.

Patch failures no longer disappear on jamf-cli 1.29.0. That release changed the
layout of the patch failure report and the app read the new layout as "no
failures". It now reads both layouts, and a section jamf-cli could not fetch is
treated as missing data rather than as zero failures.

The `policies` source no longer fails on every collect. The app asked jamf-cli
for a `pro policies` command that does not exist on any supported version, so
the source warned with exit 2 on each run, the freshness strip flagged it, and
the Policies section of the HTML report stayed empty. It now uses
`pro classic-policies list`; the snapshot keeps its `policies` name on disk.

The freshness strip no longer reports `sofa` and `patch-release-dates` as far
behind schedule after every collect. Both were fetched on each run but never
recorded their success, so the strip read them as never collected, Collect now
could not clear it, and self-remediation re-collected the refresh tier every
hour for nothing.

The existing-jamf-cli setup screen now offers "Already have a workspace
folder?" ahead of initializing a new workspace, for a rebuilt Mac or a second
Mac joining a synced team folder. It uses the same folder picker and
shared-folder consent as Settings, and says exactly which config.yaml path it
looked for when the folder holds no workspace.

The Overview "Configuration incomplete" banner offers the same "Choose
existing folder…" action beside Initialize. Skipping the setup screen is
permanent by design, so a rebuilt Mac that skipped it once landed here with no
way to point the app at its existing workspace.

Initialize now reports its progress. It seeds the workspace and then runs a
first collect, but the only status line lived in the banner that disappears as
soon as the seed succeeds, so the collect ran invisibly for minutes on a large
tenant. The collect now goes through the same path as Collect now: status bar,
Run History, completion toast.

A collect whose calls are all rejected now fails with the re-authenticate
message when your credentials really have stopped working. Its credentials
check read jamf-cli's cached token, which could still pass after the
credentials were revoked; it now asks for a fresh token.

A day's trend point is no longer built from old data. When every source a run
tried failed — the Mac was off the VPN, say — the run still wrote today's
summary from cached snapshots, charted those numbers as today's and reported
"Trends updated". It now writes nothing and says so in Run History; the next
run that lands data writes the day's point.

A later run on the same day now improves that day's trend point. If an earlier
run had to use cached data for a source and a later run collects it, the day's
point is rebuilt; sources the earlier run collected still count as collected
today.

Run History marks a run Partial when the device scan could not write its DDM
or command-health data. The line for sources that did not land now says so
plainly instead of claiming stale cache was served — on a first collect there
is no cache.

The installer now refuses Macs the app cannot run on. 2.8.0 needs macOS 15 and
Apple silicon, but the installer still accepted macOS 14 and Intel Macs, and the
app still declared macOS 14, so an unsupported Mac could install it and then fail
to open it.

A brand-new workspace no longer opens with every schedule marked overdue. A
scheduled time that passed before the workspace existed is not a missed run.

The automatic re-collect no longer starts while another collect is running —
Initialize, Collect now, a refresh, or the background item. It waits for its
next pass instead of fetching the same data twice at once.

Onboarding's last step now collects before it generates. On a new install
without a CSV it ran generate alone and failed with "No cached jamf-cli data
found". It now collects refresh and inventory data first; the per-device scans
follow on their schedule or with Collect now.

Setup and scheduling use plainer words. "Save & continue" replaces "Verify &
continue", since that step only saves the profile, and a failed validation now
offers "Continue without validating". The install step points Macs without
Homebrew to the jamf-cli releases page, a CSV is marked optional, the
scheduling screens describe the background item instead of LaunchAgents, the
DDM screen no longer implies it needs the Platform API, and the stale-data
prompt states its real two-day threshold.

### Security

A final review before release closed four small gaps. Run History reads a run's
exit code only from the app's own footer line, and every logged line is one
line, so error text from jamf-cli or Jamf Pro can neither stand in for a run's
result nor forge a second entry. A `schedules.json` that cannot be read is moved
aside as `schedules.json.broken-<stamp>` instead of being replaced by the next
save. The OS Updates failed-plan and error-device tables give each row its own
identity, so a Mac with several failed plans no longer collapses to one row.

Collect now stores the full user and location, security and disk-encryption
inventory sections, which include real names, job titles, phone numbers, rooms
and the list of FileVault-enabled accounts. The shared-folder consent names
them, and diagnostic bundles redact them.

## [2.7.0] - 2026-09-04

### Added

Reports can now cover a period rather than a moment. Pick a rolling window (4,
12, 26 or 52 weeks) or a calendar one (last full month, last full quarter, or
your own dates), choose what goes in, and get a workbook with a start figure, an
end figure and the change for each metric — the numbers a quarterly or annual
write-up needs, without a manual Jamf export.

Every figure carries the date it actually came from. Period boundaries rarely
land on a day that collected, so a start of "1 April" that really came from the
19th says so rather than quietly reporting the wrong date. Changes on percentages
are in percentage points.

What the report can cover depends on what your workspace holds: fleet metrics
with data in the period, plus any extension attributes you collect. An attribute
you have already configured is counted against the value you called good; one you
have not is broken down by value.

Extension attributes are not included unless you choose them, and the picker
warns when an attribute's values are nearly unique per device — the shape of a
serial or hostname rather than a status. Value tables are capped, and say how
many values they left out.

The Config Doctor now recognises a workspace that is fine but not the one you
expected. Move your workspace to a shared folder and everything looks empty,
because it is — the history is still in the old folder, and nothing tells you so.
Two new checks close that: one says when more history for the profile exists in
another folder, naming it and how much is there; the other says when a workspace
is new, so column mappings and thresholds are defaults rather than something you
set. Both are suggestions, not failures, and both stay quiet on an established
workspace.

The whole workspace can now live on a shared team folder, so several Macs
covering the same Jamf Pro tenants build one pooled history instead of a
separate one each. Choose the folder in **Settings → Workspace location**;
OneDrive, SharePoint, Box, Dropbox, Google Drive and mounted shares all work.
Coordination switches itself on when the folder is a synced one: a scheduled
collect stands down when another Mac collected recently — naming which and when
— and each run publishes a short claim so a second machine can see one is
already working. Pressing Refresh always collects anyway. Tune it per workspace
with the new `shared_workspace` block, or leave it alone and it decides for
itself.

If you only want colleagues to read the reports, the narrower option is still
there and still preferred: keep the workspace local, set
`output.allow_absolute_paths: true`, and point `output.output_dir` at the shared
folder. One thing a shared workspace cannot do for you is decide who should see
raw device data — serials, usernames and email addresses sit in clear text in
the snapshots and run logs, and folder permissions are the sync provider's, not
this app's. Run check says so every time.

Choosing a shared folder now asks you to confirm it, naming what becomes
readable — device serials, usernames, email addresses and any configured webhook
URL — and pointing at the narrower publish option if the audience for the
reports is wider than the audience for raw inventory. Picking a local folder is
unchanged.

On a shared workspace, Overview says when another Mac is mid-run, so Refresh
doing nothing reads as "someone else is working" rather than a bug. Each day's
summary records which machine collected it. Backup retention works again on a
shared folder: each backup records the Mac that made it and each machine prunes
only its own, instead of retention being switched off entirely.

`jamf-reports check --json` emits the same findings as a structured document,
so a CI job or monitoring probe can gate on config health. A scheduled run now
records failing config checks in its own log, so a run that collects happily
against broken column mappings no longer looks clean in Run History.

**Run check** (Config screen, and `jamf-reports check` from Terminal) now runs
every validation the app has instead of only confirming that `config.yaml`
parses. It reports column mappings that no longer match your CSV, baselines
pointing at extension attributes that aren't collected, malformed alert rules,
data-accuracy problems, and the state of the workspace folder — with a concrete
fix under each finding. On a shared workspace it also lists which other Macs
write there, when each last collected, whether their clocks and app versions
agree, and any leftover claim or sync-conflict file.

Comparing two backups now shows a summary of what actually changed instead of the
full configuration of every changed object. Objects taking the same update collapse
into one line, and objects that changed the same field to different values collapse
into one card with a line each — on a real pair of production backups that turns
ten screens of JSON into two lines. The old output is still one click away under
**Raw**, the whole diff can be copied, and the sheet finally has a Done button
(Escape works too) and lets you select text across lines.

The app now tells you when a data source has stopped collecting, on whatever
screen you happen to be on. A strip across the top of the window reports data
sources that are failing or far behind their schedule, and it appears everywhere
— you no longer have to open Security Posture to discover that security data
stopped landing five weeks ago, or Run History to learn that a scheduled run
failed.

It also tries to fix it. When the app is open and a source is behind, it
re-collects just the affected data, at most once an hour, and only the sources
that are actually behind — the healthy ones in the same group are left alone.
Within a single run, a source that fails on a timeout or a rate limit is now
retried once after a short pause instead of waiting for its next scheduled turn,
which on the weekly deep scan could be another seven days. Authentication and
permission failures are never retried: those cannot succeed on a second attempt
and repeated attempts risk locking the account out.

The strip now has a **Collect now** button, so a red banner is somewhere to act
rather than a dead end, and it re-evaluates after any manual refresh instead of
holding its verdict until the app is restarted.

On a Jamf Pro profile without Platform API access, the four Platform-only data
sources — compliance devices, compliance rules, DDM status and blueprint status
— are now skipped rather than attempted, failed, and reported every day. They
were never able to succeed on that kind of profile, so the strip no longer
reports them as failing and the hourly self-repair no longer retries them.

### Removed

The v3.5 history migration is gone from Settings. It imported a
`fleet_health_metrics_history.json` from the retired Python tool as a one-off, three
major versions ago; anyone who was going to use it has, and it took up a permanent
place in Settings to do nothing for everyone else.

AI insights now state plainly that they run on this Mac and nothing more. Apple
Foundation Models is on-device only — Apple's own `fm` tool lists a single model,
"system — On-device Apple Foundation Model" — so the Private Cloud Compute option
has been removed along with the "Lock to on-device" switch that existed to refuse
it. On-device is the default and the only behaviour, so there is no longer a
setting to get wrong. Settings shows a "Model — On-device" row instead of a
picker.

Private Cloud Compute was never actually reachable from an official build: it
needs an Apple-granted entitlement tied to App Store distribution, which a
Developer ID-signed app cannot carry. Removing it deletes a permanently dormant
option rather than a working one.

Existing profiles need no changes. A `config.yaml` that still says `tier: "pcc"`
or carries `lock_on_device` keeps loading — the tier resolves to on-device and
the unused key is ignored — and the next time Settings saves that profile, the
file is tidied up on its own.

### Fixed

A CSV export dropped in `csv-inbox/` is no longer treated as current inventory
forever. A CSV can only report check-ins up to the day it ran, so as it ages it
reports devices as stale that are still checking in every day, and puts back
devices that have since left the fleet — one four-month-old export was showing
retired Macs at the top of Offline Outreach at 119 days. Exports older than
`thresholds.stale_device_days` (30 by default) are now skipped, and the Devices
screen names the file it ignored, how old it is and what to do about it rather
than quietly showing you a different device list. Raise the threshold if you
deliberately report over a longer window. The export date is read from the
filename in preference to the file's modification time, so a sync provider
restamping the file when it downloads it cannot make an old export look new.

Turning on snapshot integrity checking no longer empties the Devices screen.
`jamf_cli.require_manifest` writes a `manifest.json` beside each snapshot, and it
is written after the snapshot, so it was always the newest file in the folder —
which the Devices and Outreach screens then read as the device list, finding none.
The effect was that enabling an integrity feature silently emptied two screens,
and the Health Audit banner recommends enabling it. Integrity files are now
skipped when picking a snapshot to read.

The two chart switches in Customize now do something. "Save PNGs alongside xlsx"
and "Per-major-version charts" were never read from your config when the screen
opened, and never written back when you pressed Apply — they moved, and nothing
else did. Both now persist per profile.

"Save PNGs alongside xlsx" also had nothing behind it: the `charts.save_png`
setting it appears to control was read by no part of the app, so standalone PNGs
were always written whatever it or your config said. It is now honoured. **If
your config.yaml already says `save_png: false`, PNG files beside the workbook
will stop appearing** — which is what it asked for. Charts embedded in the
workbook are unaffected; those are governed separately by `embed_in_xlsx`.

Reports that jamf-cli refuses now say why. A non-zero exit was reported as a
bare number, so "exit 2" was all you got when the real answer — printed by
jamf-cli itself — was that the command wanted credentials for a different
product. Its own message is now included in the warning.

The Patch Failures sheet came back. Asked for patch failures as JSON, jamf-cli
1.24 and later print up to three headed sections — title compliance, then
policies, then devices — instead of one document, which made the snapshot
unparseable and dropped the sheet silently. The device rows are now picked out
of that stream by their shape, so section order and heading wording do not
matter. A tenant with no failures records none, rather than filing the
compliance rows in their place. Output that is genuinely broken or truncated is
still rejected rather than half-read, so a renamed command cannot masquerade as
a clean zero.

Three crashes found in testing on a shared workspace.

A tenant with two extension attributes sharing a display name crashed the app
outright. Extension-attribute names come from the server and are not unique, and
the code assumed they were. This took down scheduled runs in particular, because
those now run the config checks.

Writing a run-history log line could abort the whole process when the workspace
is on a sync provider. The write API in use reported failure in a way that could
not be caught, so a file the provider had evicted or a share that had gone
offline killed the collect instead of losing one log line. Log lines are now
dropped with a warning; the collect continues.

A CSV export with two columns whose names differ only in punctuation or case
("Serial Number" and "serial_number") crashed device inventory. The first column
now wins.

A collection run that failed on some data sources but not others used to finish
green. Each failure was written to the run log as a warning and then forgotten,
so nothing distinguished a run that refreshed everything from one that refreshed
six sources and served months-old cache for the rest. Failures are now counted
per source and persist between runs, a run that served stale cache for any source
says so in its log, and a source that recovers clears its own count — so "failing
for three runs" always describes now, not history.

Run History no longer reports a nonsense duration for a run that crashed before
finishing. It was reading the first number ending in "s" it could find near the
end of the log, which on a run with nothing to do was a schedule interval — one
production run four minutes long was listed as "172800s", or two days. A run that
never reported an exit now shows no duration rather than a fabricated one.

Overview tiles now name the day their change figure compares against ("vs Aug 20")
instead of leaving it unstated. The comparison is against the previous collection,
not a fixed week, so a missed run can make that gap days or weeks — and because a
metric that went unmeasured on some day is skipped, two tiles on the same screen can
legitimately be comparing against different days. The drill-down's Previous and
Change tiles name their dates too.

Old scheduled backups could be deleted in the wrong order — potentially removing
the newest ones — on a cloud-synced or network volume, because the sort used
modification dates that sync providers rewrite. Backups are now ordered by the
timestamp in their folder name, any folder whose name can't be read aborts the
whole cleanup rather than guessing, and automatic pruning is skipped entirely
while the backups folder is synced (that folder may hold another Mac's backups).

Dashboards could disagree about which day of data they were showing on synced
storage: some read the newest snapshot by filename and others by modification
date. They all use the filename now. Duplicate files a sync provider leaves
behind (`… 2.json`, `… (1).json`) are ignored everywhere rather than being
mistaken for the newest snapshot, and duplicate daily summaries no longer produce
double points in Trends. If a snapshot folder holds only a conflict copy — say a
lone `computers_20260902T060000 2.json` with nothing else for that day — the day
now reads as having no data for that kind, where before the copy was used
silently; rename the file to drop the trailing ` 2` or ` (1)`, or re-collect, to
recover it. The generated workbook, the HTML report's "data as of" date, and the
Devices and Offline Outreach screens now follow the same rule. A `csv-inbox` file
whose name looks like a sync-conflict copy is reported by name instead of being
silently ignored.

- Device Lookup and the Devices detail panel's jamf-cli section work again.
  jamf-cli's `pro device` command accepts `--out-file` but prints its JSON to
  the terminal instead of writing the file (an upstream bug present through
  jamf-cli 1.26.0), so the app saw a successful exit with no data and showed
  every device's live detail as unavailable. The app now captures the
  command's output directly and no longer depends on the file, which also
  keeps working once jamf-cli fixes the flag.

The Health Audit page's note about snapshot integrity manifests no longer
describes a feature that hasn't shipped. It said the checksum writer "will
activate in a future release" — it has been writing manifests since 2.6 — and
the note now names the `jamf_cli.require_manifest` setting that turns it on.

A collect where the jamf-cli process itself could not be started for any
source no longer finishes green. A launch failure — not a failed command, the
process never starting — used to leave no record of the attempt, so the run
fell through, wrote the day's summary from stale cache anyway, and sent a
success notification. It now counts the same as any other failure: no summary
from old cache, no success card.

A scheduled run that stood down for another Mac on a shared workspace is now
recorded as a partial run rather than one that updated Trends, sent a success
notification, or evaluated metric alerts — nothing new landed, so there is
nothing to report.

A day whose summary could not be written, for any reason, now says so in the
run log instead of claiming Trends advanced.

Comparing backups now redacts password hashes, recovery keys, pre-shared keys
and similar values in the Summary view and the Copy button. The Raw view is
unchanged and still shows everything, for scripting against.

The automatic re-collect of stale sources now works when every group of
sources is behind — previously it did nothing in exactly that case, the one
it exists for. It also no longer retries a source whose last failure was a
usage or credentials error, since that cannot succeed on a second attempt.

A peer Mac whose clock is set far ahead can no longer block every other Mac's
scheduled collects until it next runs. Its claim is now treated as unusable
and taken over, the same way an unreadable one already was.

The period report's identifier warning now checks both ends of the period,
not only the newest snapshot, and the extension-attribute picker names the
synced folder the workbook will land in when one is configured.

A run-log write failure on a synced folder is now reported once per schedule
instead of being dropped silently.

### Changed

- Tracks jamf-cli v1.28.0 (was v1.26.0).

The Jamf Platform API reached general availability, so the sign-in screens now
prefill the current gateway address instead of the retired pre-GA one, which
recent jamf-cli releases reject outright. When jamf-cli refuses a command
because the profile's API does not publish it — its new exit code 8 — the run
log now explains what happened and what to use instead, and automatic
re-collection leaves that source alone rather than retrying it every hour.

Two things to check on jamf-cli 1.28.0 if you run a Jamf Pro instance that does
not serve inventory v4: `pro computers list` now asks for v4 and falls back to
v1 on a 404, so confirm a collect still fills the Devices screen, and confirm
`pro comp erase` and `pro comp remove-mdm` still work if you use them — they
send v4 with no fallback.

### Known issues

**Security data is unavailable on jamf-cli 1.24.0 through 1.27.0 without a
Jamf Security Cloud subscription — fixed in jamf-cli 1.28.0.** On those
releases, `pro report security` — a Jamf Pro report — is routed to the Jamf
Security Cloud client and exits with "no Jamf Security Cloud credentials
configured" on any tenant that does not have one. The app cannot work around a
credentials gate, so the Security Posture screen, the weighted security score,
and every FileVault, SIP, firewall and Gatekeeper figure derived from that
report show their last collected values, and the health strip reports the
`security` source as failing to collect — that is correct. The run log carries
jamf-cli's own message so the cause is visible, and automatic re-collection
skips the source rather than retrying it every hour. jamf-cli 1.28.0 resolves
the report as Jamf Pro again: upgrading restores all of it. If you cannot move
past 1.27.0, pinning jamf-cli to 1.23.x restores the report; the app supports
1.18.0 and later.

## [2.6.1] - 2026-08-14

### Security

A verified security review covered the reporting services, then the report
engine, and then the app's scheduled-run entry point and command-line tool.
Everything those reviews turned up is fixed here. None of it can be triggered
remotely on its own, and the two worth reading are the webhook one (it needs an
action from you) and the risk scorer (it was under-reporting devices you'd want
to see).

The third review — covering the unattended scheduled-run path, every webhook
the app sends, and the bundled `jamf-reports` command-line tool — found **no
new security issues**. What it did find was a set of accuracy and reliability
problems, several of which caused a run that had not done its job to look like
one that had; those are under Fixed below.

- Diagnostic bundles no longer carry your Teams or Slack notification webhook
  URL. The bundle exists to be shared, and its redaction pass promised
  "secrets always removed" — but it looked for a key named `webhook_url`,
  while the app stores the webhook under `notify:` as `url`. Masking the
  hostname wasn't enough either: for both providers the secret travels in the
  URL path. An incoming-webhook URL is a posting credential, so anyone holding
  an affected bundle could post messages into that channel as your reporting
  bot. **If you have notifications enabled and have shared a diagnostic bundle,
  rotate the webhook URL in Teams or Slack.** The same gap in log exports and
  webhook error text is fixed alongside it.
- A device's own name or serial can no longer be read as a command-line flag
  when fetching device details. Those values come from the fleet rather than
  from you, so a renamed Mac could put a flag where an identifier belonged.
- The checksums file downloaded during a jamf-cli install or update is now
  written to a fixed local filename, and every download is confined to its
  temporary directory, so a name supplied by the release server can't place a
  file elsewhere before verification runs.
- An unusually large number arriving in Jamf data can no longer stop the app
  mid-run. Two places converted such a number in a way that aborted the process
  outright, and because the data is cached, a single bad value could keep
  ending every later run until the cached copy was deleted by hand. The most
  likely cause was always a misbehaving Extension Attribute script rather than
  anything deliberate.
- A patch title identifier supplied by your Jamf Pro server can no longer be
  read as a command-line flag when release dates are collected, matching the
  guard already applied to device names.

### Fixed

- Devices reporting FileVault, SIP, Gatekeeper or the firewall as "Not
  Enabled" / "Not Encrypted" are no longer scored as healthy. The risk scorer
  matched the word "enabled" inside "not enabled", so an unprotected Mac could
  score Clean and be filtered out of the Devices "Priority" list — the screen
  meant to surface exactly those devices. Underscore forms (`NOT_ENCRYPTED`)
  and "Off" are now recognised too. Expect some devices to appear in Priority
  that previously did not; that is the correction, not a regression. A control
  the tenant never reported still counts as unknown rather than failing.
- The "Require snapshot manifest" setting description (Configuration →
  jamf-cli Cache) overstated what it does. It now says what actually happens:
  only tampered snapshots (a hash mismatch or a corrupt manifest) are
  hard-failed. Missing or legacy manifests are tolerated, not blocked.
- Workbooks can no longer be produced in a state Excel refuses to open. A
  custom Extension Attribute whose name contained an invisible control
  character, or two whose names matched over their first 31 characters, would
  produce a sheet name Excel rejects — and because the workbook is what gets
  emailed or put on a shared drive, the failure landed on everyone who opened
  it, not just whoever generated it.
- With the snapshot manifest check enabled, it now verifies the same snapshot
  the report actually renders. It picked the newest file by modification time
  while the report picked by the date in the filename, and on synced storage
  those two disagree.
- Re-detecting column mappings from a CSV export no longer freezes the window
  while the file is read, and building the trend comparison no longer parses
  the same export three times.
- A scheduled run that crashed, was killed, or lost power partway through no
  longer appears in Run History as a successful run. Such a run never gets to
  write its closing line, and the missing line was being read as "exited
  cleanly" — so the row showed OK and EXIT 0 for a run that never finished. It
  now shows a warning and no exit code. The overdue banner already caught this
  case about an hour later; the run list was the surface still claiming success.
- A report that failed to write some of its sheets no longer shows as fully
  healthy. The Schedules "Last Run" column and Automation Health read only a
  success flag and ignored the failed-sheet count sitting beside it, so a
  workbook missing sheets reported the same green state as a complete one. Both
  now show the run as partial, and the command-line `generate` records the same
  partial marker the scheduled path always has.
- A fleet-health alert whose webhook post fails is now retried on the next run.
  The app was marking the alert as sent before knowing whether it had been, so
  a brief network problem silenced that alert for the rest of the day. This is
  the same "only claim it once it's delivered" rule the overdue digest already
  followed.
- `jamf-reports collect` now collects Jamf Protect data. The bundled
  command-line tool skipped the Protect step that the app and its scheduled
  runs perform, then reported success — so anyone collecting via their own cron
  job had Protect dashboards quietly going stale with nothing to indicate it.
  Jamf School profiles invoked this way are now routed correctly too.
- A column name containing an invisible line-break character can no longer
  corrupt `config.yaml` when mappings are scaffolded from a CSV export. Certain
  Unicode separators were written through unescaped and were later read as real
  line breaks, which could silently add settings nobody typed. This affects both
  the Jamf Pro and Jamf School scaffolders.
- A monthly report schedule no longer tears itself down and reinstalls on every
  single run. The app wrote the schedule's date one way and read it back
  another, so it never recognised its own agent as unchanged.
- Changing the excluded-profiles list in Automation now takes effect. The app
  compared schedules by settings that did not include exclusions, so an
  exclusions-only change was accepted in the UI and never reached disk.
  Excluded profiles are also no longer listed in the overdue notification.
- The overdue notification now names which profile each late schedule belongs
  to. It evaluates every profile on the machine, but the detailed card listed
  bare schedule names — so on a multi-profile Mac there was no way to tell whose
  schedule was late. Fleet-wide schedules are labelled as such.
- Backups that finish with a partial export are now pruned by retention instead
  of accumulating, from both the app and the command line.
- Cached collection data is now written atomically, so a crash or a full disk
  mid-write cannot leave a half-written file behind for the next report to read.
- Unattended runs now report problems they previously swallowed: a failure to
  apply an automation change, a failure to rotate a log, and the case where a
  schedule is overdue but no profile has a webhook configured to say so.
- Error messages no longer tell you to check Run History for failures that
  never reach it — the command-line tool does not record there.
- The launch-time audit refresh can no longer start a second copy of itself.
  Switching profiles quickly at launch could kick off overlapping background
  audit runs of the same data; at most one now runs at a time.
- The device detail panel now shows every section instead of silently stopping
  at five — Policy History was the usual casualty on devices with rich data.
- The Getting Started checklist's "Set up a schedule" step now ticks under
  managed automation. It only counted a schedule built by hand for that exact
  profile, so operators using the recommended managed automation never saw the
  step complete. A profile excluded from managed automation still requires its
  own schedule to tick.

### Changed

- jamf-cli's daily "newer release available" check is switched off in every
  jamf-cli process the app launches. It could stall first-time setup for a
  couple of seconds on restricted networks, and update guidance in this app
  comes from Settings, not from mid-command hints.

### Removed

- The HTML report's Warranty section, and the `columns.warranty_expires`
  config key that fed it. Jamf Pro's API does not return purchasing or
  warranty data (jamf-cli declined sourcing it from GSX), so the section
  rendered an empty state on every tenant with advice that could not fix it.
  Warranty tracking needs a data source Jamf doesn't provide; the Asset
  template keeps its asset-tag, purchase-date, and location breakdowns.

## [2.6.0] - 2026-07-25

### Added

- Managed-device count history: Trends gains a "Managed Devices" metric
  charting the fleet's total computer and mobile-device counts over time, and
  Overview gains a matching tile with the computer/mobile split — so you can
  answer "how many managed Macs did we have on a given date?" from the app's
  own archived daily summaries (something Jamf Pro itself can't report).
  Computer counts are already present in every summary the app has ever
  written, so that history appears retroactively; mobile counts start
  recording with the first collect on this version.
- Duplicate-serial detection (jamf-cli 1.23+): collection now gathers the new
  `pro report duplicate-serials` data, and the Health Audit screen gains a
  "Duplicate serials" section listing the affected records (serial, record IDs,
  names, last contact). Duplicated serial numbers silently corrupt any report
  that joins device records by serial, so surfacing them is a data-integrity
  check. On older jamf-cli versions the section explains what it needs instead
  of rendering empty. jamf-cli's own `pro audit` duplicate-serials check also
  appears among audit findings automatically once the binary is updated.
- Metric-threshold webhook alerting (opt-in): a new `alerts:` config block defines
  rules like "FileVault below 90%" or "patch compliance drops more than 5 points
  week-over-week", evaluated against each scheduled run's daily summary. When a
  rule trips, an attention card posts to the existing `notify:` webhook — no rule
  tripped, no message. Off by default; requires the notify webhook.
- Scheduled-run dead-man switch: the app now notices when a scheduled run *should*
  have fired but didn't. Overview shows an "overdue" banner naming the schedule and
  when it last succeeded, the Automation screen gains an Automation Health section,
  and (when the notify webhook is configured) one overdue digest posts per day.
- Per-kind data freshness on operational screens: Patch, Security Posture, Updates,
  and Devices show compact chips with the age of each underlying data source, so a
  screen mixing fresh and week-old inputs no longer reads as uniformly current.
  Devices previously had no freshness surface at all and now also gets the
  "Collect now" banner.
- Snapshot integrity manifests are now written by the app: with
  `jamf_cli.require_manifest: true`, every collected snapshot is recorded in a
  per-kind `manifest.json` (SHA-256), making tamper detection in the Health Audit
  fully functional end-to-end.
- Webhook notifications are now configurable in the app: the Automation screen
  gains a Notifications section (per profile) with the enable toggle, Teams/Slack
  picker, webhook URL, payload-detail level, and a "Send test notification"
  button — no more hand-editing `notify:` in config.yaml (which still works).
- Patch velocity: adoption measured against release dates. The Patch screen
  gains a "Days Behind" column and a velocity card charting the five
  slowest-adopting titles' adoption curves with "days to 50% / 90%" figures,
  and reports gain a "Patch Velocity" sheet. Computed entirely from the dated
  patch history the app already collects — curves fill in as history
  accumulates; velocity figures are only shown when the crossing was actually
  observed, never estimated.

### Fixed

- A failing scheduled backup now says why. The exit code was recorded to disk on
  every run and never read back, so the Automation Health row could only ever say
  "Last run reported failure" — the cause was reachable only by finding the right
  log in Run History. The row now names the cause and its remedy in plain language
  (expired credentials, missing privileges, throttling), shows when the run
  failed, and offers a Run History button. The scheduled and command-line backup
  paths get the same plain-language explanation the Backups screen already showed.
- Scheduled backups no longer run against profiles that can't be backed up.
  `pro backup` is a Jamf Pro command, but the all-profiles backup schedule ran it
  for every profile including Jamf School ones, which failed every week and left a
  warning no action could clear — re-running produced the identical failure. Those
  profiles are now skipped with an explanation, and a skip is not a failure.
- A partial backup is no longer discarded. When jamf-cli reports partial success
  (some configuration object types exported, others refused), the exported subset
  is now kept and flagged as partial instead of being deleted and reported purely
  as a failure. Retention counts these, so they can't accumulate unpruned.
- Two backups finishing in the same second no longer collide, which previously
  deleted the completed backup and reported a failure.
- A failing scheduled backup now posts to the configured notification webhook.
  Backups returned before the notification step, so operators watching a webhook
  for unattended failures saw every collect failure and silence for every backup
  failure — silence that reads as success.
- The Automation Health row now says that a manual backup won't clear a managed
  schedule's failure, and to use Run now instead. The behavior was already
  deliberate; it just wasn't explained, so the obvious remedy looked broken.

- A single endpoint returning 401 can no longer be misread as expired
  credentials: before declaring authentication dead (the hard-fail that
  raises the Failing banner and asks you to re-authenticate), the collect now
  runs one `pro auth token` confirmation probe. If credentials are valid, the
  run completes with a clear warning naming the affected data kinds instead —
  the 401 is endpoint-specific (commonly a token expiring inside jamf-cli's
  long per-device commands on older versions). Genuine credential death
  behaves exactly as before. Failing scheduled runs are also now recoverable
  on the spot: failing or overdue managed schedules in Automation Health gain
  a "Run now" button that re-runs the real agent under its own identity, so a
  success genuinely clears the health state — previously a failed weekly
  schedule stayed red for a week with no way to retry it.
- Scheduled collects no longer report "server unreachable" — with a failing
  banner and a webhook alert — when the only data kinds that were actually due
  are ones that chronically fail (for example Platform-API kinds a tenant's
  API role can't access, or a command the installed jamf-cli doesn't have
  yet). If healthy kinds were skipped because their data was already fresh,
  that freshness is proof the server was recently reachable, so the run now
  completes as a normal partial outcome; and a "command doesn't exist"
  failure never counts toward an unreachable verdict at all.
- Automation Health no longer lets one profile's successful run hide another
  profile's failure of the same managed schedule: on multi-profile
  installations, each profile's screens now read that profile's own run
  status, so a genuine failure stays visible until that profile's next run
  succeeds. (The fleet-wide overdue digest keeps its across-profiles view.)
- Managed automation now repairs itself without the app: every scheduled run
  finishes by reconciling the managed LaunchAgents, so a machine whose agents
  were written by an older build (or deleted) is healed by the next run
  instead of waiting for someone to open the app. A running agent never
  reloads its own job (its plist is updated on disk and takes effect at next
  login), and the one-time RunAtLoad migration is now only marked complete
  when the rewrite verifiably succeeded, so a failed attempt retries.
- A batch of layout and copy fixes from field screenshots: the Devices filter
  control and the Generated / Run History / Backups header buttons no longer
  wrap letter-by-letter at narrow window widths; the Trends compliance
  headline no longer overlaps its delta badge; the compliance band legend
  only appears under the compliance band chart; stat-tile arrows now match
  the sign of their delta; Device Lookup no longer claims "no cached
  inventory" while inventory exists (its cache probe never refreshed after
  first render); and the workbook preview footer dropped a Python-era
  "matplotlib" mention and a wildly wrong size estimate.
- Buttons inside the Fleet Overview per-profile drill-down ("Open Trends",
  "Open Patch Compliance", and the other issue and Summary Details actions) did
  nothing since v2.3.0 (#203). The Overview screen's metric drill-downs had the
  same defect. Both pages kept their own navigation stack from before the
  v2.3.0 toolbar rework, which left it nested inside the app shell's stack —
  unsupported in SwiftUI — so the target screen rendered underneath the
  drill-down page instead of replacing it. Drill-downs are now plain
  state-driven pages; the breadcrumb returns to the parent screen as before.
- Fixed a crash that could take down the whole Patch screen (and the velocity
  report sheet) when the patch-release-dates snapshot contained two entries for
  the same title id — possible with duplicated patch title configurations or a
  sync-merged file.
- The daily digest now picks and ages cached snapshots by the timestamp in the
  snapshot's filename instead of the file's modification time, matching every
  other reader. On cloud-synced storage (iCloud/SharePoint), sync re-stamps
  modification times, which could make the digest report a data kind as absent
  — or serve older content — while the posture screens showed full data from
  the same folder.
- mSCP failure counts arriving as float-formatted strings ("3.0") from an audit
  EA now band correctly instead of being dropped to No Data; genuinely
  fractional counts ("3.9") are still rejected rather than silently truncated.
- The fleet patch-compliance average no longer counts titles with zero enrolled
  devices (some jamf-cli builds report those as a parseable "0%", dragging the
  average down).
- Patch adoption can no longer chart above 100% when jamf-cli double-counts
  devices across patch policies.
- A "drops more than" alert now compares against a summary genuinely as old as
  its lookback window. Previously, with sparse history it silently fell back to
  the most recent prior summary — firing a "7-day drop" rule on a 1-day wobble,
  or on a month-old baseline. With no old-enough summary the rule simply
  doesn't fire.
- Managed automation schedules no longer read as permanently overdue: the
  dead-man switch now finds the per-profile run records the all-profiles
  scheduled runs actually write, so a healthy managed setup stops producing a
  daily false "overdue" banner and webhook.
- A mistyped alert rule (unknown metric or operator, bad threshold) is no longer
  silently ignored: it's flagged in the Config Doctor's new Alerts checks, logged,
  and recorded in Run History. The doctor also warns when alerts are enabled
  without a usable webhook — previously that combination was total silence.
- Alert cards are no longer duplicated when two scheduled runs collect on the
  same day; each tripped rule now cards at most once per day (a rule tripping
  for the first time later the same day still alerts).
- A compliance "drops more than" alert no longer false-fires when the compliance
  measurement changes basis (the built-in proxy vs. real mSCP baselines) between
  the compared days.
- Headless deployments now get dead-man coverage: scheduled runs themselves check
  sibling schedules for overdue runs and post the once-daily overdue digest, so
  the switch no longer requires the app window to be opened. The once-per-day
  gate is shared with the app, and the day is only marked sent after a successful
  delivery (a failed send retries instead of silently skipping the day).
- Automation health re-evaluates when the Mac wakes or the app returns to the
  foreground, not just at launch — an ops console left open for days now notices
  a dead schedule.
- Freshness chips now show an explicit red "never" chip for a data kind the
  screen expects but that has never been collected, instead of the kind silently
  vanishing from the row (kinds intentionally skipped via "Skip expensive
  collections" are excluded). The chip row also wraps instead of overflowing at
  narrow widths.
- The Patch screen's velocity card and the "Patch Velocity" report sheet now say
  when release dates are unavailable (the `patch-release-dates` snapshot hasn't
  been collected) instead of showing bare "—" everywhere.
- A snapshot-manifest write failure under `require_manifest` is now an error in
  Run History naming the affected kind, instead of a buried log warning.
- Retention no longer counts `manifest.json` as a snapshot: it can't occupy a
  keep-count slot or be archived/deleted out from under integrity verification.
- A webhook URL typed just before closing the Automation screen is now saved
  (the debounced save flushes on dismissal).

- Update Jamf Pro credentials without Terminal: the Data Sources screen's
  Connection health card gains an "Update credentials" sheet (OAuth2 or
  Platform Gateway) for the active profile — for rotated secrets, expired API
  clients, or profiles first created with placeholder values. Secrets follow
  the same discipline as onboarding: entered into the system via jamf-cli
  only, never persisted or logged by the app, wiped on cancel.
- Jamf School-only districts get a real front door: the Welcome screen gains
  a "Connect Jamf School" card with its own onboarding path (no Jamf Pro
  credentials involved) ending in a first School workbook. Like the School
  CLI commands, this path ships community-validated — the maintainer has no
  Jamf School tenant to test against.
- Per-kind freshness chips now cover the remaining data screens — Policies &
  Profiles, Extension Attributes, Protect, and Mobile Fleet — completing the
  rollout that started with Patch, Security Posture, Updates, and Devices.
  Protect and Mobile Fleet only expect their kinds when the product is
  actually detected, so a Pro-only or Mac-only tenant never sees a false
  "never" chip.
- The webhook Notifications editor is now available in unmanaged mode too:
  the Schedules screen gains the same card the Automation screen has, so
  hand-built-schedule operators no longer have to edit the notify: block by
  hand.
- The `jamf-reports` command-line tool now participates in automation trust:
  `collect` evaluates metric alerts and posts the webhook digest like a
  scheduled snapshot run, `generate` posts its digest, both record into Run
  History, and failures post the failure card — so a self-managed cron or
  launchd job is no longer invisible. Exit codes and output are unchanged;
  the dead-man switch still tracks only app-written schedules (a cron job has
  no schedule for it to compare against).
- `jamf-reports scaffold` no longer requires a CSV: omit `--csv` to write the
  same minimal jamf-cli-only config the app's onboarding "Skip for now" path
  creates — a pure-CLI setup can now bootstrap a workspace headlessly.
- Truncated snapshot files in the `{"results": [...]}` envelope shape are now
  salvaged like bare-array files (complete rows recovered, day marked
  salvaged) instead of vanishing from charts entirely.
- A "drops more than" alert comparing against sparse history now prefers a
  prior summary that actually carries the rule's metric, so a data-absent day
  at the lookback boundary can't silently disarm the rule.
- Text no longer renders one character per line: the packaged app now bundles
  its monospace fonts correctly, so tracked headers, status chips, segmented
  controls, and timestamps render crisply instead of falling back to a wider
  system font that overflowed fixed-width controls.
- In-app guidance tips no longer render as an oversized empty box — each tip now
  appears inline beside the control it describes.
- Stale-device counts now agree across Overview, Fleet Overview, Devices, and
  Offline Outreach, and honor `thresholds.stale_device_days` everywhere
  (previously the Devices and Offline Outreach screens used a fixed 30 days, and
  the summary counted 0 when jamf-cli reported staleness under a newer field).
- The Devices FileVault tile now reports the true encryption rate instead of
  rounding a single unencrypted device away as 100% / "0 security gaps".
- Mobile Fleet classifies iPad vs iPhone by hardware model rather than OS
  family, so the per-device-type breakdown is no longer 0/0 on an iOS fleet.
- The mSCP compliance tile no longer wraps a long baseline label mid-word.
- The Trends relative-change figure no longer shows an absurd percentage (e.g.
  8200%) when the comparison baseline is at or near zero — it omits the
  parenthetical and shows the absolute change.
- The Generated screen header now reads "N reports" instead of "N reports
  archived" (these are generated outputs, not archives).
- The AI Insights card now names the model it will actually use — a config
  locked to on-device no longer claims Private Cloud Compute.
- The Overview automation-health banner and Getting-Started checklist no longer
  present fleet-wide or another profile's state as the active profile's own: the
  banner labels fleet-wide managed automation as "Managed automation (all
  profiles)", and "Set up a schedule" reflects a schedule for the current
  profile rather than the global managed-automation switch.
- The onboarding step progress no longer wraps step labels one character per
  line — the strip scrolls horizontally when the steps don't fit.

### Security

- Webhook cards can now be minimized for high-security deployments: new
  `notify.detail: minimal` sends event facts only ("2 alert rules tripped",
  "run failed", "1 schedule overdue") with no metric values, error text, or
  schedule names — the webhook becomes a doorbell, not a data channel. The
  default (`full`) is unchanged.
- The failure webhook's error text is now redacted (secrets and PII, including
  server hostnames) before it leaves the machine — previously a network error
  could embed the Jamf server address in the card.
- Webhook titles and facts are sanitized against Slack mention/link injection
  (`<!channel>`, `<@user>`, disguised links) across all card types.
- Hardened the new `alerts:` config parsing: a malformed rule (fractional,
  quoted, negative, or garbage threshold) can no longer break loading of the
  whole `config.yaml` — bad rules are dropped individually and decimal
  thresholds like `90.5` now work.
- Snapshot integrity manifests are excluded from every "newest snapshot"
  reader, so enabling `jamf_cli.require_manifest` can't cause the manifest
  file itself to be read as data.
- The Config Doctor now reports "EA coverage drift unavailable" (naming the
  reason, e.g. truncated snapshots) instead of a green "stable" row when it
  lacks the data to actually check.

### Changed

- "Active Devices" now means truly active: the Overview tile and Trends metric
  report managed devices minus stale ones (per your configured
  `thresholds.stale_device_days`), instead of duplicating the total. The tile
  says what it counts ("Checked in within Nd"); when staleness has never been
  measured the value honestly shows as unknown rather than overstating.
  Alongside the new Managed Devices tile, the pair now distinguishes "how many
  devices we manage" from "how many are actually checking in." A summary
  written earlier in the day also picks up the mobile-device count on the next
  collect instead of waiting for tomorrow.
- Tracks jamf-cli v1.25.1 (was v1.22.0). Updating the binary also enriches
  device drill-downs for free: MDM-command and policy history rows now carry
  completion dates and accurate command states (jamf-cli 1.23+). One upstream
  behavior change to be aware of: `--serial`-based lookups on a duplicated
  serial now error instead of silently picking an arbitrary record (the app
  itself resolves devices by ID and is unaffected). Everything added in 1.24
  and 1.25 is additive — new commands and flags this app doesn't call — so
  older binaries down to the 1.18 floor keep working.
- On macOS 26 and earlier the AI Insights surfaces (Overview card, Settings
  panel) are now hidden entirely instead of explaining that they need
  macOS 27 — the feature can never run there, so the app no longer
  advertises it. Nothing changes on macOS 27.
- Private Cloud Compute is no longer offered in Settings: it requires an
  Apple-granted entitlement tied to App Store distribution that official
  builds can't carry, so the model picker is replaced by a plain
  "On-device" row. Builds that do carry the entitlement (e.g. a qualifying
  fork) get the picker back automatically. On-device AI is unaffected.
- Cached data now has a shelf life: new `jamf_cli.max_cache_age_hours` (default
  168 — 7 days). When live collection fails and the newest cached snapshot is older
  than the limit, the daily digest reports that kind as absent (with a log line
  naming the age) instead of silently presenting week-old data as current. Set to
  `0` to keep the previous keep-forever behavior.
- Days recovered from truncated snapshot files ("salvaged") are now marked on the
  compliance band trend chart with a warning marker and excluded from EA
  coverage-drift comparisons, so a partially-recovered day never reads as a real
  fleet change.
- Managed data-collection schedules now catch up at login: the collect agents run
  when you log in, so a Mac that was asleep or logged out at the scheduled time
  gathers its data as soon as you're back — repeated logins do no redundant work
  (a collect that isn't due is skipped). Report and backup schedules stay on their
  calendar. These remain user LaunchAgents, so they still don't run while no user
  is logged in.

### Removed

- The dormant smart-group creation feature (the "Create smart group" affordances
  wired into the Outreach, Security Posture, Compliance Posture, and Updates
  screens). It depended on a jamf-cli smart-group-templates command that was
  proposed upstream but never shipped, so the buttons could never appear on any
  real installation. Removed entirely rather than left as dead weight; smart-group
  *reporting* (the read-only group inventory surfaces) is unaffected.

## [2.5.0] - 2026-07-06

### Added

- On-device AI fleet insights (macOS 27+, opt-in): a new `ai:` config block turns
  the daily fleet digest into a plain-language insight card on Overview, adds an
  "Explain this run" action for failed scheduled runs (analyzed on-device only,
  after full log redaction), and can prepend an AI executive-summary paragraph to
  GUI-generated reports. Off by default and completely inert below macOS 27.
  Model choice is Apple's on-device Foundation Model or Private Cloud Compute;
  `lock_on_device: true` refuses any non-on-device model for high-security
  environments. Settings gains an "AI Insights" panel.
- Multi-baseline mSCP compliance tracking: configure one baseline per OS (or per
  framework — CIS, DISA STIG, NIST) under `compliance.baselines`, and each gets its
  own compliance-band donut and Trends band series. A baseline picker appears on the
  Trends band charts when more than one baseline is configured.
- Data-accuracy review layer: per-EA parse health (how much of the fleet's data
  actually parses under each configured EA type, with privacy-safe samples of what
  doesn't), CSV-vs-snapshot device-count reconciliation and CSV freshness checks in
  the Config Doctor, and EA coverage-drift detection that flags an extension
  attribute whose fleet coverage suddenly drops between collects.
- mSCP failure counts are now validity-bounded: set `rule_count` on a baseline and
  counts above it (a broken EA script) are treated as No Data instead of banding the
  device High. An optional per-baseline `failures_list_column` enables a
  count-vs-list cross-check that reports devices whose two compliance EAs disagree.

### Changed

- Recovered (truncated) `ea-results` snapshots now announce themselves in the log
  ("salvaged N rows"), so a partially recovered day is never silently mistaken for
  a complete one in compliance-band history.
- Tracked jamf-cli dependency updated to v1.22.0. No code changes required for
  existing functionality. Notable upstream changes in v1.22.0:
  - New `pro jamf-protect-deployment-tasks retry-failed` command for retrying
    failed Jamf Protect deployment tasks by serial, management ID, UDID, or
    failure status. Future integration candidate for the ProtectView "Plans"
    card.
  - New `-o ndjson` line-delimited JSON output format for programmatic
    consumers. Existing `-o json` output used by the app is unchanged.
  - 403 error responses now surface the specific required Jamf privileges in
    the error detail — these flow through `CLIBridge.explainExit` exit-code-5
    handling and will appear automatically in remediation messages.
  - New `agent-context` command providing operating guidance for AI agents
    (exit codes, conventions). Not used by the app.
  - Determinate pagination progress for `--all` operations in interactive
    terminals; silent/piped mode is unchanged.

- The Extension Attributes screen no longer grades EAs by "coverage %". Extension
  attributes carry custom, often legitimately sparse data — a serial-number EA
  populating 11 devices means 11 Macs run that app, not a broken EA. The list now
  shows neutral devices-reporting counts (sortable by devices or name), and the
  coverage-percentage tiles and red judgment bars are gone. Sharp *drops* in an
  EA's own reporting base (a broken EA script) are still flagged by the
  coverage-drift check.
- The Health Audit no longer shows a standing "unverified snapshots" warning card
  for the not-yet-shipped snapshot manifest feature — no manifests are written
  yet, so every snapshot registered as unverified and the warning could never
  clear. It now shows a neutral note instead, and only warns when a manifest
  actually mismatches or a snapshot is corrupt.
- Config Doctor parse-health warnings for a percentage-typed EA whose values are
  mostly raw counts now name the likely cause (the EA is probably mistyped)
  instead of a generic "check the EA type or source column" hint.

### Fixed

- The Extension Attributes screen showed "0 devices" against jamf-cli data: device
  counting only recognized the legacy `computer_id` field, not the `device` field
  current snapshots carry. It now uses the same identity fallback chain as the
  mSCP compliance join.
- Historical mSCP band trends no longer render as a garbled single-color mass. Three
  fixes: truncated `ea-results` snapshots (cut off mid-write by a since-fixed
  collector bug) are now salvaged instead of discarded — recovering weeks of band
  history; days where a baseline has only No-Data are skipped instead of charting as
  zero; and the stacked band charts use a corrected rendering that stacks bands
  properly.
- The daily summary now uses the same robust `ea-results` decoder as the dashboards,
  so a malformed snapshot can no longer silently freeze the compliance figure on the
  4-control proxy value while Compliance Posture shows real mSCP data.
- Jamf School and Jamf Protect collects now validate CLI output is JSON before
  caching it, matching the Jamf Pro collect path.
- Scheduled tier-scoped collects (for example, the weekly scan tier) were being
  skipped whenever the day's freshness collect had already run and written a
  summary. The skip-if-already-collected-today guard now only applies to a full
  collect, so a tier-scoped collect always runs on its own schedule.
- The in-app log viewer showed "Couldn't read the log store" in signed builds. It
  now reads an in-app log buffer fed by live collect activity instead of the macOS
  log store, which fails with a generic error in signed, hardened-runtime builds.
- The AI Fleet Insight card could briefly show the previous profile's insight after
  switching profiles mid-generation. Insight updates are now discarded if the
  profile changes before generation finishes.
- The Config Doctor's data-accuracy checks could compare different snapshot days
  than the coverage-drift check on cloud-synced workspaces, and could pick up
  `manifest.json` as if it were a data snapshot. All of the accuracy checks now
  pick the newest snapshot the same way (by the date in its filename, excluding
  the manifest), so they always compare the same day.
- Compliance failure-count columns encoded as decimal numbers (for example,
  "2.0") no longer trigger a false "parses poorly" warning in the Config Doctor.
- Multi-baseline compliance trend history now survives renaming a baseline's
  display name — band history is additionally matched by the baseline's stable
  EA column, not just its display name.

### Removed

- Config keys that were never read by the app have been removed from
  `config.example.yaml`: the `inventory_csv`, `report_families`, `school`, and
  `sofa` sections, `jamf_cli`'s multi-profile and timeout keys,
  `experimental.protect_features_enabled`, and `platform.audit_platform`.
  (`school_columns` stays for now — the `school-scaffold` command still writes
  it; wiring a reader or retiring it together is a tracked follow-up.)

## [2.4.0] - 2026-06-25

### Added

- Consolidated fleet reports now emit a multi-sheet `.xlsx` workbook — Fleet
  Summary, Per-Profile Breakdown, Security Posture, Compliance, and Fleet Trend,
  with embedded charts — alongside the existing machine-readable CSV.
- A new included `jamf-reports` command-line tool. The app binary now doubles as a
  CLI — generate reports, collect snapshots, back up Jamf Pro config, run checks, and
  build redacted diagnostic bundles from Terminal or a script, using the same engine
  as the app. Install it from Settings → Command-line tool (no administrator rights
  required). Produces `.xlsx` and HTML reports; PDF remains a GUI feature.
- Settings → Diagnostics gains a **Logging** panel: turn on verbose (debug/info)
  logging, read recent log entries in the app — filter by level, time window, and
  search, with a redacted export — and reveal a bundled debug-logging configuration
  profile (`.mobileconfig`) for org-wide deployment via Jamf. Logs are split across
  eight categories for easier filtering in Console; private values (serials,
  hostnames, usernames) stay redacted by default.

### Changed

- Updated jamf-cli dependency tracking to v1.21.1 and added handling for exit code 7
  (partial failure, v1.19+): when some sub-operations fail but valid JSON is
  returned for the rest, the partial data is now saved with a warning instead of
  discarded. Backward-compatible — v1.18.x never emits exit code 7.
- Errors are clearer in the live refresh paths: a failed collect, refresh, generate,
  or backup now shows the `jamf-cli` cause and a fix (re-authenticate, grant API
  privileges, or wait when throttled) instead of a raw error string. A dashboard that
  reads a snapshot which exists but cannot be parsed now shows a distinct error state
  with a Retry, separate from the normal "no data collected yet" empty state.
- The consolidated fleet report now reports SIP %, Firewall %, and Gatekeeper %
  and no longer blends a single fleet-wide Compliance % across profiles.
  Compliance is reported per security baseline in the new workbook's Compliance
  sheet, because mSCP/STIG baselines (e.g. NIST 800-53 vs CIS) are not comparable
  when summed across different frameworks.

### Removed

- The standalone Python CLI engine (`jamf-reports-community.py`) and its test
  suite have been removed. The native macOS app is now the single report engine —
  all generation, collection, scheduling, and diagnostics run through it. macOS is
  the only supported platform.

## [2.3.0] - 2026-06-17

### Added

- The app now adopts macOS 26 (Tahoe) **Liquid Glass** for its window chrome:
  the title, sidebar toggle, jamf-cli status chip, and per-view search share one
  system toolbar that renders as Liquid Glass, with content refracting under it
  as you scroll. On macOS 14 and 15 this is a standard titled window — no change,
  and no new minimum OS.
- Data Sources gains a "Connection health" check (jamf-cli `doctor`): on demand,
  it diagnoses the active profile's credential resolution and runs a live server
  reachability probe, then shows a plain verdict (healthy, credentials
  unresolved, unauthorized, unreachable, or no profile) — useful when a collect
  returns 401 or no data.
- Diagnostic bundles now include a redacted `doctor.json` (resolved profile,
  credential-resolution state, environment, and server reachability) so a shared
  bundle carries the live connection context it previously lacked. The server
  hostname is redacted like every other PII field; credentials were already
  fingerprinted by jamf-cli.
- The Jamf Protect screen now lists configured Protect plans (threat-prevention
  strategy, log level, profile version, auto-update and telemetry state) — this
  data was already collected and in the workbook but wasn't shown in the app.
- The CSV → EA guide can now adopt a detected column as a **Security Agent**
  (not just a Custom EA): each candidate has an "Adopt as" choice, and Security
  Agent reveals a "Connected value" field (pre-filled, with guidance on what the
  value should be).
- Config errors are clearer everywhere: jamf-cli failures (reports, audit,
  backups, smart-group apply) translate the exit code into plain language with a
  fix (re-authenticate / grant API privileges / wait — throttled / check Run
  History) instead of showing a bare exit number; cadence, import, diagnostic-
  bundle, config-check and inbox errors now name the operation and a remediation.
- "Reveal in Finder" / "Open" now shows a toast when a path is outside the app's
  allowed folders instead of doing nothing; a chart export that fails now reports
  it.
- "Restore default config" and "Re-scaffold from CSV" now state exactly what will
  change (named counts, per profile) and how to rebuild.
- **Refresh data on demand, anywhere.** A new "Refresh all data" button in the
  window toolbar fetches every report immediately, and the "stale data" banner on
  each screen now offers a "Collect now" button that refreshes just that screen's
  data — previously the banner only offered to collect when nothing had ever been
  fetched, leaving stale pages with no way to update them.

### Changed

- **Collection cadence is now a single fixed schedule; the on-prem/cloud preset
  is gone.** Reports collect on the faster (former "cloud") cadence by default —
  twice-daily headline KPIs, inventory every two days, deep scans weekly — and the
  Settings/Onboarding preset picker has been removed. The goal is the freshest data
  the server can provide; a self-hosted Jamf Pro that struggles with the load
  should be given more memory. An on-demand refresh always fetches immediately,
  regardless of the scheduled cadence.
- The Overview "data is getting old" prompt now appears after 2 days (was 7), in
  line with the faster inventory cadence.

- **Re-scaffold from CSV now merges** into the active profile's config instead of
  overwriting it: empty column mappings are filled, mappings whose CSV column was
  renamed are repaired, and existing mappings, security agents, custom EAs and
  thresholds are kept. Safe to re-run as the CSV changes over time.

### Fixed

- Fixed a crash when adding then removing a Security Agent, Custom EA, or
  Compliance Benchmark row in Config.
- Fixed a recurring "Configuration file problem" error after adopting a
  percentage EA: an empty threshold was written in a form the report engine
  rejected. Re-saving the config from the app repairs an already-affected file.
- Fixed the jamf-cli status chip rendering a doubled background (a rounded
  rectangle nested inside the toolbar pill) on the macOS 26 Liquid Glass toolbar.

## [2.2.2] - 2026-06-12

### Added

- The Fleet Overview "N Issues" badge now opens a popover listing each flagged
  profile and exactly what tripped it; clicking a profile opens its drill-down,
  which gains an "Issues on this profile" card explaining every condition and
  linking to the screen where it can be acted on.
- Health Audit findings gain "Take action" buttons that open the screen holding
  the records behind the finding (Security Posture, Offline Outreach, Policies &
  Profiles, …) plus a shortcut to Generated reports for per-device detail.
- "Collect now" is available on every snapshot-driven screen's data banner
  (OS Updates, Patch, Extension Attributes, Policies & Profiles, Mobile Fleet,
  posture and trends screens) — empty states no longer point at a refresh
  button that didn't exist.
- Data Sources explains snapshot archive families (summaries plus dated CSV
  archives) and no longer renders empty filler rows under the table.
- Overview, Trends, and Fleet Overview now carry a provenance chip stating that
  their numbers come from the once-a-day summary digest (with its date), and —
  when the digest was built from cached or missing sources — say so instead of
  letting stale data wear a fresh date. Each daily summary now records where
  every input came from (live, cached, or absent), in both engines.
- New wiki page, Data Provenance, documents the three data tiers (per-device
  records, server-side aggregates, daily digest) and every screen's data source.

### Changed

- Unknown is no longer reported as zero. When device check-in data was never
  collected, the stale-device count is omitted (shown as "—") instead of a
  false "0 stale devices", in both engines. The Stability Index drops
  unmeasured components and renormalizes over what was actually measured, and
  security controls the report marks NOT_COLLECTED no longer count as failing
  in the compliance proxy — a partially-collected tenant no longer reads as 0%
  compliant. Trend values can shift on fleets where data was previously
  missing; the new numbers reflect measured data only.

### Fixed

- Clicking Profiles in Policies & Profiles crashed the app (issue #185). The screen
  decoded the `profile-status` report against a data shape jamf-cli never produces,
  creating a phantom row whose identity changed on every read — fatal to the table
  on recent macOS. The tab now reads the real report and shows per-profile
  installation failures (errors, devices affected, most common error), matching the
  Excel report's Profile Status sheet. A tenant with no failures shows a healthy
  state instead of an empty one.
- The Fleet Overview "N Issues" badge now explains itself (issue #184). Clicking it
  opens a popover naming each flagged profile and what tripped it (stale devices,
  FileVault below 90%, patch below 80%, low stability), and each flagged card
  carries the same reasons with a link to the screen where they can be acted on.
- Finishing the existing-jamf-cli setup no longer reports success when a scheduled
  automation agent failed to install — a warning toast points at the Automation tab.
- "Collect now" and setup-screen collections now write a Run History entry, so the
  "see Run History" guidance in their failure messages leads to the actual
  per-command output instead of an empty list.
- Restoring the default config now always names the `config.yaml.broken-<timestamp>`
  backup in its error message, even when reseeding fails partway.
- A missing config.yaml is reported as "file not found" instead of "may be corrupt".
- Collecting macOS configuration profiles called a jamf-cli command that no longer
  exists (`classic-macos-profiles` was renamed `classic-macos-config-profiles`
  upstream), which silently saved jamf-cli's help text as the snapshot. The app now
  calls the current command and refuses to save any snapshot that is not JSON, so a
  future rename degrades to a warning instead of poisoning the cache.

### Security

- Inventory CSV export now refuses to write into system or sensitive home
  directories, matching the guard PDF export gained in 2.2.1.

## [2.2.1] - 2026-06-10

Patch release focused on the first-launch experience for admins who already use
jamf-cli (issue #181), plus security hardening from the post-2.2.0 review.

### Added

- Setup screen for existing jamf-cli users. If jamf-cli profiles exist but the app
  has no workspaces, first launch now walks through workspace setup, automated scan
  scheduling, and a first collection — with live per-command progress. It re-offers
  if all workspaces are later deleted; skipping it is permanent.
- "Collect now" button on the "No live data fetched yet" banner. Collect failures
  surface as a toast instead of failing silently in the background.
- Config recovery. An unparseable config.yaml now shows the exact problem location
  (e.g. `charts.compliance_trend.bands[0]: missing 'label'`) with "Open config.yaml"
  and "Restore default config" actions. The old file is always kept as
  `config.yaml.broken-<timestamp>`.

### Fixed

- Every workspace the app created failed "config.yaml could not be parsed" when
  generating a report: the built-in YAML reader could not read the flow-style
  compliance bands in its own seed file. Flow-style YAML now parses.
- A brand-new workspace had no way to run the per-device collections — the
  "Refresh now" prompt only appeared once week-old data already existed. It now
  appears for never-collected data too, and says "couldn't be collected in the
  last run" instead of "missing" when the tenant returned nothing.
- Collect-failure messages no longer blame credentials for non-auth errors.
- The scheduled-report GitHub workflow was invalid since 2.2.0 and logged a failed
  run on every push.

### Security

Post-release security review of 2.2.0 (Anthropic Claude, Fable 5, multi-agent);
all findings addressed:

- A collect where every live jamf-cli call fails now aborts loudly instead of
  reporting success from stale cache — both engines, including Jamf School.
- Failed scheduled runs now post to the optional Teams/Slack webhook, and partial
  report generations are recorded in Run History instead of passing silently.
- Python engine parity with the app: locked-down jamf-cli subprocess environment,
  0600 LaunchAgent plists, webhook URL redaction, and same-day trend-summary
  upgrades when a re-run produces better data.
- Path confinement: archive directories stay inside the workspace, snapshot
  symlinks cannot escape their directory, PDF export refuses sensitive paths, and
  diagnostic bundles are written 0700/0600.
- Supply chain: Swift dependencies pinned via committed Package.resolved,
  hash-pinned Python installs in CI, shellcheck on all build scripts, and
  jamf-cli code-signature verification before credentials reach it.
- All committed test fixtures replaced with fully synthetic data.

## [2.2.0] - 2026-06-08

### Added (v2.2.0 cycle)

- Multi-product onboarding: the Jamf Pro connection step offers Standard
  OAuth2 or Platform Gateway authentication (account.jamf.com API client +
  tenant ID — unlocks Blueprints, Compliance Benchmarks, and DDM Reports). A
  new optional "Add Products" step connects Jamf Protect (OAuth2) and Jamf
  School (Network ID + API key); both can also be added later from the
  Sources screen. All credential prompts run through jamf-cli's guided setup
  with the same keychain-backed security model as Jamf Pro.
- OS Currency reporting via the [SOFA](https://sofa.macadmins.io) feed: both
  engines now know the latest available macOS, iOS/iPadOS, tvOS, and watchOS
  versions (version, build, release date, days since release, actively
  exploited CVE count). A new "OS Currency" sheet/section joins this against
  the fleet — devices on the latest release, devices behind, and a red
  "Out of support (EOL)" row for devices older than every supported release.
  The app's Updates screen shows the same latest-version data. SOFA fetches
  are cached and degrade gracefully offline; a `sofa:` config block controls
  the feed (disable for air-gapped servers).
- Patch release dates: collection now captures each patch title's latest
  version release date (`jamf-cli pro patch-software-title-configurations
  definitions`). The Patch Compliance sheet and the app's Patch screen gain
  "Latest Released" / "Days Behind" columns — groundwork for adoption-lag
  trend charts.
- mSCP/STIG compliance real banding: when a `compliance.baselines` entry
  maps an EA column containing per-device failure counts, both engines derive
  real pass/low/medium/high distribution bands instead of the four-control
  proxy (FileVault/SIP/Firewall/Gatekeeper). New "mSCP Compliance" and
  "Compliance Trend" workbook sheets display band donuts and trend stackplots;
  the Compliance Posture screen shows real band distribution and per-device
  pass/fail status.
- Mobile-device CSV scaffolding: `scaffold` (Python CLI) and "Re-scaffold from
  CSV" / onboarding (app) now detect whether a CSV is a Jamf Pro computer or
  mobile-device export and populate the matching column mappings (`columns:`
  or `mobile_columns:`) — never both. Mobile exports get their own column
  hints (Display Name, OS Version, Jailbreak Detected as a suggested EA, …).
- Scheduled configuration backups: a new "Configuration Backup" schedule mode
  runs `jamf-cli pro backup` on a cadence, keeps the newest 10 scheduled
  backups, and sweeps abandoned backup staging folders. Backup runs appear in
  Run History like any other schedule.
- Overview score cards are no longer capped at 4 — choose any combination of
  the 9 metrics, and the selection now persists across launches.
- Launch freshness sweep: per-device data (Patch / Updates / EA results) older
  than a week surfaces a "Refresh now" prompt on the Overview screen, and
  Health Audit data older than a week refreshes automatically in the
  background. Heavy collections never run without the prompt's button —
  on-prem servers are not hammered at launch.
- "Include Health Audit" toggle in the Generate flow (both the Generate sheet
  and the Overview quick-generate): runs `jamf-cli pro audit` before
  generating so audit-derived report content is current.
- Exports and reports now carry a tenant + timestamp in every filename:
  `patch-compliance-<profile>-<date_time>.csv`,
  `report_<profile>_<date_time>.xlsx`, etc. Exports a second apart no longer
  overwrite each other, and reports remain attributable outside their
  workspace folder.
- Report sidecar archives: Excel, HTML, PDF, and CSV reports now write
  accompanying `.sha256` and `.manifest` metadata files for integrity checks and
  run attribution.
- Smart Groups and Computer/Mobile Groups collection: a new `groups` collection
  kind fetches jamf-cli 1.18+ smart-group templates and group lists (smart and
  static), fixing a stale-data issue where Group Hygiene and Computer Group
  Inventory sheets vanished on fresh profile installs awaiting first collect.
  Groups is included in the Standard collection tier.
- Per-sheet "Data as of" dates: every workbook sheet now displays the
  collection timestamp of the snapshot it reads (or empty state if the kind is
  missing), so stale data is visually identifiable without checking the
  report filename.
- First-run-of-day summary.json: when `summary_<today>.json` already exists,
  the collect step upgrades a stale proxy summary (4-control mSCP proxy) to
  real mSCP banding if a baseline EA is now configured.
- Managed automation ("set policy, not cron jobs"): a new **Automation** screen
  replaces hand-built per-profile schedules with a small set of global policies.
  Turn on "Manage automation" and the app keeps every profile's jamf-cli data
  fresh daily (everything except the two heavy per-device scans), runs a weekly
  deep scan, generates reports on your chosen cadence (Off / Daily / Weekly /
  Monthly), and optionally takes a weekly configuration backup — all across
  every profile, adjusting automatically as profiles are added or removed (the
  agents resolve the profile set at run time). A shared run time staggers the
  jobs so on-prem Jamf Pro isn't hit all at once, and a per-profile exclusion
  list skips a dummy/test tenant. **Off by default** — existing schedules are
  untouched until you opt in.
- Catch-up-on-wake: if a Mac sleeps through the scheduled run, the app collects
  the day's freshness snapshot on the next launch or wake (once per calendar
  day), so Trends and reports don't silently fall behind on laptops.
- Opt-in webhook digest: a scheduled run can post a short "report generated"
  summary to a Microsoft Teams **or** Slack incoming webhook. Configure it under
  `notify:` (provider + https URL) in config.yaml — **off by default**; the
  Python CLI also accepts `--notify <url>` as an override.
- Report groups + consolidated fleet report: group profiles together (combine
  prod/dev/sandbox into one "fleet", or make one group per customer) and each
  group emits a consolidated report — aggregated KPIs with **period-over-period
  delta columns**. Percentages are device-weighted across the group; counts are
  summed. Profiles in no group keep their per-profile report.
- Version-floor preflight: a scheduled run now aborts loudly (with a clear Run
  History entry) when the installed jamf-cli is below the supported floor,
  instead of silently writing data from an unsupported binary.
- `--exclude-profiles` (app `--all-profiles` runner) and `--multi-exclude`
  (Python `multi-launchagent-run`) skip named profiles from a multi-profile run
  at run time; the Python multi-runner also forwards `--tiers`.
- Admin-controlled snapshot retention (`retention:` config, both engines):
  **off by default — raw snapshots are kept indefinitely** (they're a reporting
  input for per-device history, and `~/Jamf-Reports` often lives on cloud
  storage). When enabled, `mode: archive` (default) **moves** old snapshots to
  an archive folder — still on disk, you decide whether to trash them — and
  `mode: delete` removes them. Tunable by age (`snapshot_keep_days`) and/or
  newest-N (`snapshot_keep_count`); trend summaries are never touched unless
  `include_summaries: true`. The sweep now runs once/day on every collect path,
  including headless scheduled runs.

### Changed (v2.2.0 cycle)

- Snapshot cleanup is now opt-in. Previously the app deleted raw snapshots older
  than 90 days, but only while it was open. It now keeps everything by default
  and only archives/deletes when you enable `retention:` — so per-device raw
  history (e.g. mSCP day-over-day) survives, and headless servers no longer grow
  unbounded once retention is configured.

- The **Schedules** tab is now **Automation** — the global policy screen above.
  (Migration that consolidates any existing hand-built schedules into the new
  model lands in a follow-up; until then existing schedules continue to run.)

- Stability Index and Compliance Benchmark now compute on jamf-cli-only
  tenants: missing components drop out and the remaining weights renormalize
  (the same approach the Security Score uses). The Compliance Benchmark trend
  is fed by a control-gap proxy (FileVault/SIP/Firewall/Gatekeeper), labeled
  as a proxy in the UI until a real compliance EA is configured.
- "CrowdStrike Installed/Connected" labels are gone: the EDR metric is named
  after your configured `security_agents` entry (e.g. "CrowdStrike Falcon
  Installed"), or the generic "EDR Agent" when none is configured.
- The per-device risk model's "Nessus Disconnected" factor is now a
  config-driven "Security Agent Disconnected" check: it reads the EA column
  and connected value from your first `security_agents` entry, labels the
  finding with that agent's name, and — for the first time — actually
  triggers when the agent reports disconnected. With no agent configured the
  factor stays dormant.
- OS Updates KPIs no longer report "0 failing plans" when the failure scan
  simply hasn't run — the count derives from plan states (matching the donut)
  and Error Devices shows "—" until a `--scan-failures` snapshot exists.

### Fixed (v2.2.0 cycle)

- Onboarding's Continue button now enables while typing the client secret —
  previously the secure field only registered its value after pressing
  Return or clicking away, leaving the button greyed out (RC1 feedback).
- Jamf Pro 11.28 computer CSV exports were detected as mobile-device exports
  in both engines (Jamf added `Managed`/`Supervised` to computer exports),
  generating Mobile Device Inventory/Stale sheets and silently skipping
  Security Controls and Compliance. CSV family detection now counts
  family-unique header discriminators (Computer Name, JSS Computer ID,
  FileVault 2 Status, … vs Display Name, JSS Mobile Device ID, IMEI, …) and
  no longer depends on which config sections are filled in.
- Jamf "export-only field" CSVs (multi-value Applications / Certificates /
  Groups / Printers data) inflated device counts: each multi-value item adds
  a continuation row with a blank identity cell, so a 97-device export counted
  as 607 devices in Security Controls percentages. Continuation rows are now
  dropped at load with a warning, in report generation, column checks, trend
  charts, and Fleet Drift comparisons.
- `scaffold` mapped `last_checkin` to "Last Inventory Update" even when the
  export contains "Last Check-in" — exact-match ties now follow hint priority
  order, so the MDM check-in timestamp wins over the inventory recon date.
- Corrupt `config.yaml` files written by pre-May-2026 GUI builds
  (`security_agents: []` followed by orphaned entries) are repaired on load
  and healed on the next save. Previously every config section after the
  corruption point was silently ignored.
- "Export Findings" on the Health Audit screen silently did nothing when the
  chosen folder was outside Documents/Downloads/Desktop. Save-panel choices
  are now honored everywhere, and write failures show an error.
- Run History now records native scheduled and manual runs (it previously
  only saw legacy Python-era logs), and the Schedules screen's "Last Run"
  column populates after each run.

### Added

- In-app diagnostic bundle: Settings → Diagnostics gains a "Generate diagnostic
  bundle now" button that builds the redacted diagnostic zip natively (no
  Terminal, no bundled-script execution) under
  `~/Jamf-Reports/<profile>/diagnostics/` and reveals it in Finder. Redaction
  matches the Python `diagnostic-bundle` command: credentials are always
  redacted, and hostnames/serials/emails/device names/usernames are replaced
  with stable `<kind>-<hash>` placeholders (random per bundle). The existing
  "Copy Diagnostic Command" clipboard flow is unchanged.
- Executive Summary: the Excel workbook now leads with an "Executive Summary"
  sheet, and the HTML instance report opens with a matching top card row. Both
  show headline fleet KPIs — total devices, a weighted security score
  (FileVault/SIP/Firewall), FileVault/SIP/Firewall/Gatekeeper percentages,
  fleet patch compliance, and active/stale device counts. These are pure
  aggregations of data the report already fetches (no new jamf-cli calls); rows
  whose source is absent are omitted so partial-data runs still produce a useful
  summary.
- jamf-cli capability matrix: the Data Sources screen shows which jamf-cli
  commands the app relies on are present in your installed version, parsed from
  `jamf-cli pro --help`. The `capabilities` CLI command gains a matching
  `jamf_cli_runtime` section.
- Stale-device outreach CSV: Offline Outreach can export a formula-injection-safe
  mail-merge CSV (device, serial, user, email, last check-in, tier).
- Generated reports: a toolbar search field, a profile/tenant filter, and
  Space-bar Quick Look on the Generated screen.
- Schedules: each row shows a plain-language summary of its run mode and cadence,
  plus a "Re-save to migrate" nudge for pre-PR-20 LaunchAgents whose meaning
  changed at PR-21.
- Keyboard navigation: Cmd-1..9 switch jamf-cli profiles; Cmd-[ / Cmd-] move
  between visible sidebar tabs.
- The stale-data freshness banner now also appears on the Extension Attributes,
  Audit, and Health Check dashboards.
- jamf-cli 1.18 support: adopts the `computer-groups-smart-groups` command rename
  (on-disk snapshot keys unchanged), version-gates `--no-hints` /
  `--no-version-check` on automated runs so older binaries keep working, surfaces
  the spec API version in Settings, and raises the minimum supported jamf-cli to
  1.18.0.
- Group & search reporting (jamf-cli 1.18): three new workbook sheets — "Advanced
  Mobile Searches", "Computer Group Inventory" (smart and static groups, adding the
  static-group visibility the modern smart-groups API omits), and "Mobile Device
  Groups" — plus a toggleable "Groups & Searches" tab in the app. Each is gated on
  the command being present in your installed jamf-cli, so older binaries degrade
  gracefully.
- "Full Instance Report" template: a new template containing every workbook sheet
  and every HTML section, now the default for app report generation. Executive and
  the other focused templates remain available in the picker.
- Custom report template: the Generate sheet now offers a "Custom" template picker
  where you select which sheets to include in a single-sheet or subset report. The
  selected sheet list persists across launches, so repeat jobs use your preferred
  subset automatically.
- Five workbook sheets ported from the Python engine: Patch Summary Dashboard,
  Mobile Supervision Status, Device Security State, Protect Plans, and Protect
  Threat Overview.
- Two HTML report sections ported from the Python engine: Cleanup Analysis
  (disabled policies, unscoped policies/profiles, unreferenced packages/scripts)
  and Timeline (FileVault/SIP/compliance history from archived snapshots).
- The app's collect now also fetches categories, classic iOS profiles, device
  enrollment instances, mobile device inventory details, and Protect plans, so
  the corresponding report sections have data.
- PDF and inventory CSV are selectable output formats in the Generate sheet,
  alongside XLSX and HTML, and the sheet lists exactly which files the current
  selection will write.
- Trends and posture comparison charts show a dot at every data point instead of
  only on hover, and chart PNG exports prefill the filename with the profile name
  and date (e.g. `dummy-Security-Score-2026-06-01.png`).

### Changed

- Accessibility: empty-state actions are announced to VoiceOver, Extension
  Attribute rows are keyboard- and VoiceOver-reachable, and serif KPI numerals
  scale with Dynamic Type.
- Trends chart visuals: removed the colored glow behind the hero metric and
  softened the gradient fill under trend lines so sparse data no longer renders
  as a solid block.
- The Generate sheet defaults to XLSX only (previously XLSX + HTML), and the
  Overview "Generate Report" button skips the collect step when snapshots are
  less than an hour old.
- Compliance labels: the app no longer hardcodes "NIST 800-53r5 Moderate" as the
  compliance metric name. The default label is "Compliance Benchmark"; workspaces
  that set `compliance.baseline_label` or `platform.compliance_benchmarks` in
  config.yaml see their configured benchmark name throughout the app.
- Collect failures during generation now report how old the cached data being
  used is, and fail outright when no cached data exists instead of writing an
  empty report.

### Fixed

- The app's HTML report rendered most sections empty because it loaded cached
  snapshots under names the collector never writes (computers-inventory vs
  computers, classic-policies vs policies, computer-smart-groups vs
  smart-computer-groups). Sections now load the canonical names, fleet-inventory
  sections read the real nested computers-list shape, and sections with no data
  show an explicit "No data — run Collect" placeholder instead of vanishing.
- The Generated reports list showed 0 devices for every report; it now reads the
  device count from the run's summary snapshot.
- Concurrent GUI report runs for the same profile are blocked with a clear
  message, and the toolbar refresh button is debounced.

- `diagnostic-bundle` now collects trend summaries from the configured
  `charts.historical_csv_dir`/summaries directory (where they are actually
  written) instead of a hardcoded `snapshots/computers/summaries` path that
  did not exist — the Python bundle previously included zero summaries in most
  deployments. Brings it to parity with the native in-app bundle.
- Hardened several silent-failure and security paths: diagnostic-bundle token
  redaction, export-CSV path-traversal and formula-injection neutralization,
  LaunchAgent task cancellation, and corrupt-snapshot logging.
- The Schedules profile filter no longer overflows and overlaps the warning
  banner at narrow window widths.

## [2.1.0] - 2026-05-28

### Accessibility

WCAG 2.2 Level AA fixes across the macOS app and the HTML instance report.

macOS app:

- Increase Contrast is now honored for secondary text on every screen. Previously
  only a few components responded, leaving below-AA contrast on the Config,
  Settings, and several other screens.
- Dynamic Type: the app's text now scales with the system Larger Text setting.
  Pinned font sizes were replaced with scalable text styles across every screen,
  the shared `Theme.Fonts` token layer, the IBM Plex Mono text used for
  timestamps, table cells, and identifiers, and the shared button and
  section-header components. Chart axis labels and KPI numerals scale too;
  fixed-size graphical gauges stay pinned by design.
- Reduce Motion now suppresses the settings toggle animation.
- VoiceOver: decorative icons are hidden from the reader, charts expose
  descriptive labels, and live run status is announced as it updates.

HTML instance report (Python CLI and macOS app):

- Added a "Skip to main content" link, a print stylesheet that hides the toolbar
  and interactive controls, and reduced-motion support for animated elements.
- Wide tables now scroll horizontally instead of clipping on narrow viewports.
- The dark-mode toggle reports its state, sortable headers report sort direction,
  and per-row open links carry distinct labels for screen-reader link lists.
- Fixed category disclosure buttons that did nothing when clicked — they were
  missing the aria-controls wiring the expand/collapse script depends on.

### Added

- **First-launch chooser** (macOS app): on a truly fresh install the app
  now opens a "Welcome to Jamf Reports" screen with two side-by-side
  cards — "Connect Jamf Pro" (runs the onboarding wizard) and "Try the
  demo first" (loads synthetic data). Replaces the previous behaviour of
  silently flipping into demo mode whenever no jamf-cli profiles
  existed. The decision is persisted, so subsequent launches skip the
  chooser. Existing users who never explicitly toggled demo mode will
  see the chooser once on next launch.
- **Skip the first report from onboarding** (macOS app): the final step
  of the wizard now offers a "Skip & finish setup" affordance next to
  the Run-now button. The workspace is already fully configured by the
  time this step renders, so skipping is safe — reports can still be
  generated later from the Reports tab.
- **Compliance Benchmarks dashboard** (macOS app, experimental — Platform API
  required): new Posture-group screen browses cached
  `pro report compliance-rules` and `compliance-devices` snapshots with a
  pass/fail/unknown donut, per-rule failure bars, and a device table. The
  screen renders a locked empty state with setup guidance when either
  `experimental.platform_features_enabled` is off or the active jamf-cli
  profile is not configured with `auth-method: platform`. Toggleable via
  Settings → Sidebar Visibility.
- **DDM Blueprints dashboard** (macOS app, experimental — Platform API
  required): new Operations-group screen browses cached
  `pro report blueprint-status` and `ddm-status` snapshots. Surfaces a
  blueprint adoption-rate donut with deployed / not-deployed / failing /
  pending breakdown, a top-failures blueprint table, and a per-source
  declaration table sorted by unsuccessful declarations. Locked empty
  state with setup guidance is shown when either
  `experimental.platform_features_enabled` is off or the active jamf-cli
  profile is not configured with `auth-method: platform`. Toggleable via
  Settings → Sidebar Visibility.
- **`capabilities` command exposes experimental gate metadata** (Python CLI):
  the JSON manifest now includes an `experimental_features` section that
  lists the config keys, capability probes, and surfaces gated by each
  experimental flag. The text output adds a matching summary line.
- **Jamf Protect Deep Dive [Experimental]** (Python CLI and macOS app):
  opt-in deep-dive surfaces for tenants running Jamf Protect. Toggle
  via Settings → Experimental Features (`experimental.protect_features_enabled`
  in `config.yaml`). The Python CLI gains a "Protect Threat Overview"
  workbook sheet (severity-sorted triage list) and a "Jamf Protect"
  HTML report section (threat-event categories, severity distribution,
  endpoint agent versions). The macOS app's Protect screen adds a
  kill-chain stage breakdown, a per-device alert timeline, and an
  endpoint agent version distribution chart, plus a locked empty state
  and "Experimental" badge when the flag is off. All gated paths
  silently skip when the flag is off or no Protect tenant is reachable.

### Changed

- **Platform API features now require both `platform.enabled` and the
  experimental gate** (Python CLI, macOS app): in v2.0 only
  `platform.enabled: true` was required to write the Platform Blueprints,
  Platform DDM Status, and benchmark compliance sheets. v2.1.0 also
  requires `experimental.platform_features_enabled: true` AND a jamf-cli
  profile with `auth-method: platform`. All three checks must pass; any
  one failure logs `[skip] Platform API gate closed` and produces no
  Platform sheets. Upgraders who relied on `platform.enabled: true` alone
  must flip the experimental flag.

- **"Add connection" in Settings opens the onboarding wizard** (macOS
  app): the button under jamf-cli → Connections no longer opens Terminal
  and copies a `jamf-cli config add-profile` command to the clipboard.
  It now navigates straight to the onboarding flow inside the app so
  every profile-add path uses the same GUI wizard.
- **Overview is the new default landing tab** (macOS app): after
  onboarding or on subsequent launches the app opens on Overview rather
  than Trends. Trends only renders meaningful data after two scheduled
  runs, so a freshly-onboarded workspace previously landed on a "No
  trend data yet" screen.
- **Minimum Python is now 3.11** (was 3.9). The Python CLI requires
  `pandas>=3.0`, and pandas 3.0 dropped support for Python 3.9 and 3.10.
  CI now tests Python 3.11, 3.12, and 3.13.
- Bumped `pandas` to 3.0. Regenerated `requirements.lock.txt` and
  `requirements-dev.lock.txt` against the Python 3.11 floor; the pinned
  set no longer includes the `exceptiongroup`, `importlib-resources`,
  `pytz`, `typing-extensions`, and `zipp` backports that older Python
  versions required.
- **Stale-data banner now appears on five more screens** (macOS app): the
  Policies & Profiles, Compliance Posture, Security Posture, Mobile Fleet,
  and Protect screens now show the cached-data banner — the same one the
  Trends screen already displayed — when their snapshot is older than the
  freshness window.
- **Policy/Profile and Update tables rebuilt as native tables** (macOS
  app): the config-findings and profile-status tables on the Policies &
  Profiles screen and the failed-plans and error-devices tables on the
  Updates screen now use SwiftUI's `Table`, giving consistent row chrome
  and correct VoiceOver table navigation.
- **Clearer Sources scope wording** (macOS app): the profile scope control
  no longer describes "Full Admin" in terms that read like a server-side
  Jamf privilege grant; the wording now states it unlocks destructive app
  operations for the profile, stored locally.
- **Mobile Fleet device count** (macOS app): the Mobile Devices section
  header drops the count line when all devices are shown, matching the
  other paginated tables.

### Fixed

- **`runAndCapture` could drop the tail of a `jamf-cli` response** (macOS
  app): the capture continuation resumed as soon as the process terminated,
  without waiting for the stdout pipe to reach EOF. Under load a final
  unread chunk could be lost — collapsing a structured JSON response to a
  truncated or empty payload. It now resumes only once stdout EOF and
  process termination are both observed.
- **Spurious matplotlib legend warning** (Python CLI): the device-state
  trend chart called `legend()` on its single-snapshot bar path, where no
  series carries a label, printing `UserWarning: No artists with labels
  found to put in legend`. The legend is now drawn only on the multi-
  snapshot path that has labelled series.

## [2.0.0] - 2026-05-20

### Added

- **Patch Summary Dashboard** sheet (Python CLI): management-facing overview
  combining fleet activity (active/inactive device counts and ratio) with patch
  compliance metrics — title count, average adjusted completion, compliance
  distribution tiers, and a Top 10 Critical Patches table sorted by lowest
  adjusted completion %.
- **Release Date column** in the Patch Compliance sheet (Python CLI): pulled from
  `jamf-cli pro patch-software-title-configurations patch-summary` for each title.
  Summaries are fetched in parallel (up to 10 concurrent subprocesses) and cached
  to `jamf-cli-data/patch-summaries/`. The column is omitted gracefully if the
  endpoint is unavailable; `collect` now includes patch-summaries in its run.

- **Standalone Patch Compliance CSV export** (PR-25, macOS app): the Patch
  screen's Patch Titles card gains an "Export CSV" action beside the
  existing PNG export. It writes every tracked patch title in collected
  order with the same column shape as the workbook's "Patch Compliance"
  sheet (Title, Latest, On Latest, On Other, Total, Compliance %). Field
  values are formula-injection-neutralized, matching the xlsx export path.

- **Per-report collection cadence — GUI layer** (PR-23, macOS app):
  Surfaces the PR-22 cadence engine in the app so operators never hand-edit
  `config.yaml`.
  - **Settings → Performance** — a new card with an On-prem / Cloud / Custom
    preset picker. Each option shows its resolved per-tier cadences
    ("Refresh: Daily · Inventory: Weekly · Scan: Weekly"); switching presets
    prompts a confirmation noting scheduled runs adopt the new cadence on
    their next fire.
  - **Custom per-report editor** — when the preset is Custom, the card
    expands to a per-report table: each jamf-cli report gets a tier (or
    Never) selector and a cadence picker, seeded from the previous preset's
    defaults so switching to Custom is a starting point, not a blank slate.
  - **Schedules form tier picker** — the New Schedule sheet gains a Tiers
    multi-select (Refresh / Inventory / Scan). The selection persists in the
    LaunchAgent plist via a `--tiers` flag and round-trips back; legacy
    plists without the flag keep their all-tiers behavior.
  - **Onboarding preset prompt** — the Workspace step asks whether the Jamf
    Pro instance is on-prem or cloud and stamps the choice into the new
    profile's `config.yaml`.
  - **Migration notice** — Settings shows a one-time banner when a profile
    still carries the legacy `jamf_cli.collect_skip` key; saving a preset
    finalizes the migration and clears it.

### Removed

- **`ScheduleTier` + `TieredLaunchAgentWriter`** (PR-23, macOS app): the
  legacy hot/warm/cold per-cadence-tier model and its unused LaunchAgent
  writer are deleted. `RefreshCoordinator` is retargeted onto the PR-22
  `CollectionTier` (Refresh / Inventory / Scan) model, with preset-aware
  staleness thresholds. No user-visible behavior change — the old writer
  had no callers.

- **Per-report collection cadence — engine layer** (PR-22, macOS app):
  `ReportEngine.collect` now consults a per-report cadence policy before
  launching each jamf-cli subprocess, so frequent KPI commands run on a
  daily schedule while expensive per-device scans run weekly without
  having to choose between "fetch everything" and "fetch nothing." YAML
  schema added at top-level `collect_cadence:` with:
  - `preset: on-prem | cloud | custom` — defaults pinned by
    `CadencePresetTests`. On-prem defaults are conservative (daily
    Refresh / weekly Inventory + Scan, 15 s between calls, hard-excludes
    `update-status` and `update-device-failures` which crash memory-fragile
    self-hosted Jamf Pro instances). Cloud defaults are twice-daily
    Refresh / every-2-day Inventory / weekly Scan, no pacing, no hard
    exclusions. Custom requires explicit per-report entries.
  - `per_report:` overrides accept the bare-cadence shorthand
    (`overview: 86400`), the kill-switch (`update-status: never`), or the
    explicit object form `{tier: refresh, cadence: 43200}`.
  - `pace_seconds:` overrides the preset's between-call sleep.
  Scheduled `--mode snapshot-only` runs now narrow to the Refresh tier
  only — Trends and the Overview KPIs stay fresh without re-fetching
  every list endpoint each cycle. State files at
  `<jamf_cli.data_dir>/state/<report>.last` track the last successful
  fetch per report; tampering surfaces in the audit view via the
  PR-7 snapshot-manifest scheme (T-14 extends the manifest to cover
  `.last` files; schema bumped to v2). GUI controls for editing the
  schema ship in PR-23. Operators with `jamf_cli.collect_skip` from
  PR-16 see automatic in-memory migration to `per_report: <kind>: never`
  on load — both keys are read during the transition window so no
  re-scaffolding is required. The legacy key is still honored; PR-23
  GUI saves stop emitting it. Full design in
  `docs/architecture/archive/tiered-collection-adr.md`. 1 589 tests pass with
  58 new across `CollectionTierTests`, `CadencePresetTests`,
  `IsDueTests`, `CadenceResolverTests`, `CollectCadenceConfigTests`,
  `StateFileStoreTests`, `WorkspacePathsStateDirTests`,
  `CollectFilterCompositionTests`, `CollectSkipMigrationTests`, and
  `StateFileManifestTests`.

### Changed

- **Diagnostic-bundle redaction hardened** (Python CLI): `diagnostic-bundle`
  now redacts identifiers the regex passes could not reach. The local macOS
  username is stripped from absolute `/Users/<name>/` paths in log free-text;
  the redactor seeds itself from cached `jamf-cli-data/` JSON so device names,
  UDIDs, and asset tags echoed into run logs are redacted by exact match;
  `workspace_tree.txt` now runs through the redactor; and `_PII_JSON_KEYS`
  gained `udid`, `ipAddress`, `realName`, `assetTag`, `managementId`, and the
  `building` / `department` / `room` / `position` org-structure keys. Verified
  against a real workspace: a username that previously appeared 164 times in a
  bundle's logs now appears zero times.

- **Sidebar workspace monogram widened to four characters** (PR-25, macOS
  app): the workspace-chip avatar shows the first four characters of the
  profile slug instead of two, so profiles that share a short prefix stay
  distinguishable at a glance. The avatar widens from 22 to 36 points.

- **Schedule mode semantics tightened — each mode now does exactly one thing** (PR-21, macOS app):
  Before PR-21, three of the four `Schedule.RunMode` cases had descriptions
  that disagreed with the code: `jamf-cli-only` said "from cached data" but
  called collect first; `jamf-cli-full` and `csv-assisted` were operationally
  identical (both passed the newest CSV when present, both no-op'd CSV when
  absent). Modes are now strict and distinct:
  - `snapshot-only` — collect only; updates Trends; no workbook (unchanged from PR-20).
  - `jamf-cli-only` — generate only from the latest cached snapshots; **no collect step**.
    Fast re-render path for editing config or templates without hitting the API.
  - `jamf-cli-full` — collect + generate; no CSV. Renamed display label clarifies
    "No CSV input."
  - `csv-assisted` — collect + generate with a CSV from `csv-inbox/`. Now
    **hard-fails when no CSV is present** instead of silently falling back to a
    jamf-cli-only workbook. Earlier behavior masked broken CSV pipelines for
    days at a time; use `jamf-cli-full` explicitly if you want the no-CSV path.
  Existing pre-PR-20 LaunchAgent plists (which omit `--mode`) default to
  `jamf-cli-only` — that means the silent collect they did before PR-21 stops
  happening; resave the schedule from the GUI to migrate to the explicit mode
  you want. `Schedule.RunMode.displayTitle` and `displayDescription` strings
  updated to match the new semantics; `docs/wiki/07-LaunchAgent-Automation.md`
  Workflow Modes section rewritten to describe both the strict Swift contract
  and the legacy Python `launchagent-setup` divergence (notably csv-assisted's
  silent fallback).

### Fixed

- **OS version deduplication broadened beyond charts** (Python CLI): the
  `_normalize_os_version` normalization that PR-17 applied to OS adoption chart
  timeseries is now also applied to the Security Posture OS Version Distribution,
  the Inventory Summary, and the HTML report, so a release that Jamf reports
  under multiple strings (`macOS 14.6.0`, `14.6.0`, `14.6`) collapses to a single
  row in those sheets too. Rows artificially split by this Jamf reporting quirk
  are re-aggregated before writing.

- **Generated workbooks were unreadable in Excel** (PR-25, macOS app):
  `OOXMLWriter`'s ZIP-entry provider returned the entire part on every
  chunk call. ZIPFoundation sums each returned chunk into the STORED
  entry's `compressedSize`, inflating it to a 4–16x multiple of the real
  length; Excel read past the real data and rejected the worksheet ("We
  found a problem with some content"). QuickLook tolerated the mismatch,
  so the corruption surfaced only in Excel. The provider now returns only
  the requested byte range. Also adds the ECMA-376-required `count`
  attribute on `<cellXfs>` and a defensive last-write-wins cell de-dup.
  New `XLSXIntegrityTests` covers STORED-entry size consistency, XML
  well-formedness, and absence of duplicate cell references.

- **Schedule mode now round-trips through the LaunchAgent plist** (PR-20, macOS app):
  The Swift `LaunchAgentWriter.nativeSingleWrite` / `nativeMultiWrite` now embed
  `--mode <rawValue>` in `ProgramArguments` so the user's selected mode
  (snapshot-only / jamf-cli-only / jamf-cli-full / csv-assisted) survives the
  round-trip through `LaunchAgentService.parse`. Previously the writer omitted
  mode entirely; the parser then defaulted to jamf-cli-only on every read,
  silently overriding the user's choice. The Schedules form let you pick
  snapshot-only, but the next refresh of the list showed it as jamf-cli-only —
  and the scheduled run did the jamf-cli-only behavior because `main.swift`
  unconditionally ran collect + generate. `main.swift`'s `--scheduled-run`
  handler now parses `--mode` (falling back to jamf-cli-only for pre-PR-20
  plists) and dispatches: snapshot-only runs collect only; jamf-cli-only runs
  collect + generate without CSV; jamf-cli-full and csv-assisted run collect
  + generate with the newest CSV from `csv-inbox/`. New
  `testNativeSingleWriteRoundTripsAllRunModes` covers every case in
  `Schedule.RunMode.allCases`.

- **OS adoption charts no longer split same-version device counts across trailing-zero variants** (PR-17): Jamf MDM rows sometimes record OS version as `26.4` and sometimes as `26.4.0` for the same release; the adoption-chart timeseries builders treated them as distinct columns, splitting one population across two lines. `ChartGenerator` now normalizes versions at read time — trailing `.0` patch components are stripped while preserving at least `major.minor`, so `26.4.0 → 26.4` but `26.0.0 → 26.0` (and `26.4.1` is left alone). Applied to both the CSV-sourced (`_build_os_timeseries`) and jamf-cli JSON-sourced (`_build_inventory_summary_timeseries`) paths so the chart is consistent regardless of source. Historical archived snapshots benefit retroactively without re-export.

### Added

- **`snapshot-only` schedule mode now updates the Trends summary** (PR-20, macOS app):
  `ReportEngine.collect` emits `summary_<today>.json` after the collection
  loop completes — previously this only happened inside `generate()`, so a
  snapshot-only schedule collected fresh data but never advanced the Trends
  page. The first-run-of-day skip from PR-18 still applies (a same-day
  summary file is not overwritten); operators investigating "I ran twice and
  Trends only moved once" see the `[info] summary_<today>.json already exists`
  log line and know why. The Schedules form description
  (`Schedule.RunMode.snapshotOnly.displayDescription`) updated accordingly:
  "Runs jamf-cli pro collect, archives JSON snapshots, and updates the
  Trends summary. Does NOT generate a workbook."

- **`jamf_cli.collect_skip` config option for excluding expensive report types from `collect`** (PR-16): Set `jamf_cli.collect_skip: [update-status, update-device-failures]` (or any of `patch-device-failures`, `profile-status`, `update-status`, `update-device-failures`) in `config.yaml` to skip those per-device-heavy queries during live collection. Targets on-prem Jamf Pro instances where these reports stall the server. Skipped commands log `[skip] <label>: excluded by jamf_cli.collect_skip` so operators see exactly what was excluded. Underscores and hyphens are interchangeable in values. Core inventory commands (computers, security, EAs, etc.) always run because the primary report sheets depend on them.
- **Per-LaunchAgent-run partial-status summaries + manifest coverage for `snapshots/computers/summaries/`** (PR-11, threat-model T-12): `cmd_generate` invoked from `cmd_launchagent_run` now emits a per-log `summary_<log_filename>.json` carrying the run's `status` field. The Swift `RunHistoryService.isPartialRun` and `LaunchAgentService.checkSummaryFileForPartialStatus` previously read a file that no producer wrote (BACKLOG MEDIUM-3); they now have a real producer AND verify the file's SHA-256 against a sibling `manifest.json` before trusting `status`. Tampered or corrupt summaries fall back to the existing `[partial]` log-marker scan rather than silently misreporting the PARTIAL pill. Daily `summary_YYYY-MM-DD.json` writes ALSO produce a manifest now — closes the integrity gap PR-7 left open for trend summaries.
- **T-13 integrity envelope for Generated Reports** (PR-12, threat-model T-13):
  Every generated `.xlsx` now ships with a `<basename>.xlsx.sha256` sidecar
  in `shasum -a 256` output format, so recipients can verify the file with
  `shasum -a 256 -c <basename>.xlsx.sha256` from the report directory.
  Generated HTML reports embed a `<meta name="report-sha256" content="...">`
  tag in `<head>` and a visible source-fingerprint footer with the
  verification procedure. The macOS app's "Report ready" toast surfaces the
  first 12 hex chars of the hash; the Generate sheet's completion banner
  shows the per-artifact fingerprint with a click-to-copy button for the
  full 64-character digest. Python and Swift emitters produce identical
  envelope structure.
- **`jamf_cli.require_manifest` config option + AuditView "Unverified snapshot" warning card** (PR-10, threat-model T-11): Set `jamf_cli.require_manifest: true` in `config.yaml` (or toggle "Require snapshot manifest" in Configuration → jamf-cli Cache) to hard-fail on tampered snapshots — SHA-256 mismatches or corrupt manifests. Missing or legacy manifests are tolerated, not hard-failed. Equivalent to passing `--strict-manifest` on every invocation. The macOS app's AuditView now surfaces a warning card listing the count and breakdown of unverified snapshot directories regardless of the config setting, closing the "manifest absence = silent pass" gap from PR-7.
- **`LICENSE`** (MIT), **`NOTICE.md`** (Jamf/Apple trademark and non-affiliation notice), **`THIRD_PARTY_NOTICES.md`** (ZIPFoundation, jamf-cli, Chart.js, Python deps): canonical files at the repo root; mirrored copies in `app/Sources/JamfReports/Resources/` for in-app loading.
- **`BACKLOG.md`**: project-visible backlog of deferred review findings. Items are added when valid but out of scope for the current change, removed in the same commit that fixes them. Pointer notes added to `CLAUDE.md` and `AGENTS.md`.
- **`Acknowledgements…` menu item** (macOS app, application menu): opens a window with three tabs — License, Trademark Notice, Third-Party Notices — driven by `Bundle.module`-loaded resource files. Selectable, accessibility-labeled text.
- **`EmptyStateView`** (macOS app, shared component at `Theme/EmptyStateView.swift`): generalizes the Compliance Posture screen's empty-state pattern (optional icon + title + message + optional primary action). Retrofitted Compliance Posture (canonical usage) and Devices view. Includes accessibility hooks and `#Preview` variants for design verification. Now also accepts an optional `commands: [String]` parameter that renders a list of mono command-line examples above the action button.
- **`Theme.Severity` ramp** (macOS app, `Theme/ThemeSemanticTokens.swift`): paired `inApp` / `export` / `pillTone` / `systemImage` accessors for critical / high / medium / low. Drives Protect alerts-by-severity bars, severity Pills, the export canvas variants, and the new color-blind-safe icon redundancy in Phase 5.3.
- **`Theme.ChartPalette.osVersionInApp` and `osVersionExport`** (macOS app, `Theme/ThemeSemanticTokens.swift`): matched 8-entry palettes consumed by Security Posture `osChart` (in-app) and `SecurityPostureOSDonutExport` (light canvas) so the OS donut now looks the same when exported as on-screen.
- **`DataTableHeader` / `DataTableRow` / `DataTableColumn`** (macOS app, `Theme/Components.swift`): shared table primitives for hand-rolled tables that can't use SwiftUI `Table` (e.g. multi-line truncated rows). `DataTableColumn.width` is `CGFloat?` — `nil` means flex. PolicyProfileView (findings + profiles) and UpdatesView (failed plans + error devices) consume these instead of three independent table dialects.
- **`Theme.Text` / `Theme.Hairline` / `Theme.Surface` contrast-aware accessors** (macOS app, `Theme/ThemeSemanticTokens.swift`): helpers that bump foreground / hairline / surface opacity when `colorSchemeContrast == .increased`. Used in Pill, Sparkline, EmptyStateView, Sidebar, and StatusBar so the app responds to macOS *System Settings → Accessibility → Display → Increase Contrast* by gaining weight rather than recoloring.
- **`accessibility-audit.md`** at the repo root: WCAG 2.1 contrast matrix for every (foreground, background) text pair in the dark theme. Documents methodology, identifies 8 failing pairs across 5 token roles, and proposes minimal token tweaks. The proposed tweaks were applied in a follow-up commit (Pill `.muted` / `.warn` / `.danger` fg, `tealBright`, `fgDisabled`) — all rendered failures now clear AA Normal at 10.5 pt.
- **`build-pkg.sh`** (macOS app): distribution-style `.pkg` installer. Reuses the signed `.app` from `build-app.sh`, installs to `/Applications/JamfReports.app`, beta-aware filename naming (`JamfReports-2.0.0-beta10.pkg` vs `JamfReports-2.0.0.pkg`), team-ID-based Developer ID Installer cert resolution, `pkgutil --check-signature` verify-after-sign, `notarytool submit --wait` + `stapler staple` on release builds.
- **`build-dmg.sh`** (macOS app): consolidated `.dmg` builder paralleling `build-pkg.sh`. Auto-detects marketing + build version from `Info.plist`, beta-aware filename naming, team-ID-based Developer ID Application cert resolution, hard-fail on missing release identity, `notarytool` + `stapler` on release builds.
- **`docs/GLOSSARY.md`**: canonical reference for Apple-platform, Jamf, and jamf-reports-community vocabulary. Disambiguates overlapping terms (smart vs static group, scope vs target, blueprint vs config profile, MDM command vs declaration, ADE vs DEP) and defines project-specific terms (workspace, profile slug, refresh tier, ReportEngine, TrendStore, Compliance Band, Risk Score, Security Score, Stability Index). Pattern inspired by jamf-cli PR #199; lightweight version without the `docs/solutions/` postmortem archive.
- **Chart PNG export across the new dashboards** (macOS app): Security Posture, Compliance Posture, Updates, Mobile Fleet, Protect, and Extension Attributes each gained an Export PNG button next to their primary chart. The export pipeline (`DashboardChartExport`) renders a fixed 848×448 light-mode canvas with consistent serif title + monospaced kicker + footnote framing so every saved PNG looks like it came from the same template.
- **X-axis label scaling in Trends** (macOS app): trend chart x-axis tick density now scales with the selected range (7d / 14d / 28d / 56d strides for w4 / w12 / w26 / w52, and `.automatic(desiredCount: 8)` for All). Labels switch between "Apr 1" → "Apr '26" → "2026" formats so wider ranges no longer collide.
- **Per-EA memory bounds in the Extension Attributes service** (macOS app): the EA dashboard's underlying service now pre-aggregates raw `ea-results` rows in a single streaming pass. Peak memory is bounded by `O(devices + distinctValues)` instead of `O(rows)`, so a 54,000-row fleet (600 devices × 90 EAs) no longer holds the full row array on the snapshot. Top 20 values per EA are kept; the tail rolls into an `Other` bucket with a "Top values shown per EA" footnote when the row count exceeds 25,000.
- **Nine new dashboards** (macOS app): Security Posture, Compliance Posture, Patch, Updates, Policy/Profile, Extension Attributes, Outreach, Protect, and Mobile Fleet. Each reads existing cached `jamf-cli` JSON snapshots — no new API commands are issued. The Sidebar gains POSTURE, OPERATIONS, and FLEET groups; core tabs stay pinned at the top.
- **Configurable Security Score** (macOS app, Config → Scoring tab): The v3.5 weighted security score (FileVault 15, SIP 15, Firewall 15, CrowdStrike 10, mSCP 20, XProtect 5, CVE 15, Secure Boot 5) is now exposed as editable weights and persisted in `config.yaml`. Risk Scoring factors are configurable in the same tab. Defaults reproduce the legacy script's output within ±0.5 points for the same data.
- **Sidebar visibility controls** (macOS app, Settings → Sidebar Visibility): Hide dashboards you don't use; core tabs (Overview, Devices, Sources, Settings) cannot be hidden. Preferences persist via `@AppStorage` per machine.
- **Default trend range** (macOS app, Settings → Data & Charts): A new picker lets you set 4/12/26/52 weeks (or All) as the default for Overview and Trends. Default is now 4 weeks. The picker in Trends still lets you override per-session.
- **Skip expensive collections** (macOS app, Settings → Data & Charts): Optional toggle that omits four per-device commands (`ea-results --all`, `patch-status --scan-failures`, `update-status --scan-failures`, `device-compliance`) from manual GUI refreshes to spare on-prem Jamf servers. LaunchAgent-scheduled collects always run the full set.
- **Legacy fleet-health history import** (macOS app, Settings → Import legacy history): Reads `fleet_health_metrics_history.json` written by `jamf_reports_cli_v3.5.py` and seeds the workspace's `summaries/` directory with translated `summary.json` snapshots so Trends has historical depth from day one.
- **Complete rewrite as a native macOS application**: The project has been rewritten from the ground up as a native Swift/SwiftUI application for macOS 14+. The original single-file Python CLI (`jamf-reports-community.py`) served as the reference implementation; all report generation, data collection, scheduling, and config management logic has been ported to Swift and is now compiled into a self-contained `.app` bundle. Users no longer need Python, pip, or any third-party runtime installed — the app ships with everything required. The Python CLI remains in the repository as a standalone tool for headless or non-Mac environments.
- **Python-free operation** (macOS app): All interactive GUI paths — collect, generate, generate HTML, export inventory CSV, school collect, school generate, config check, workspace init, and LaunchAgent scheduling — now run exclusively through the native Swift engine (`ReportEngine`). Users no longer need Python installed or a bundled Python runtime for any supported workflow. The only remaining jrc dependency is `backup()` and the multi-profile LaunchAgent fan-out — both are limited to edge-case automation flows and will fail fast with a clear error if jrc is absent.
- **Auth fail-fast guard** (macOS app): `CLIBridge.collect()` and `collectThenGenerate()` now probe `jamf-cli pro auth token` before launching any API commands. A profile with invalid or unconfigured credentials returns exit code 3 (HTTP 401) and emits an actionable error line, preventing redundant subcommand launches against an unauthorized tenant. Jamf School profiles (`auth-method = apikey`) bypass the probe automatically.
- **Dynamic Platform Gateway status** (macOS app, Config → Platform API tab): When the active workspace profile uses Platform Gateway auth (`auth-method = platform`), the tab now shows a green "Platform Gateway profile active" callout instead of a static setup instruction, with the profile name and a prompt to enable the Platform API toggle.
- **VoiceOver / Accessibility** (macOS app): All Swift Charts views — Trends metric charts, hero trend chart, compliance distribution, security posture comparison, OS version distribution, and fleet stability — now expose full VoiceOver chart navigation via `AXChartDescriptorRepresentable`, allowing VoiceOver users to swipe through individual data points. Interactive controls (`PNPButton`, `PNPToggle`, `SegmentedControl`, `StatTile`, sidebar nav items, workspace chip, agent cards, metric pills) have composed accessibility labels that include badges, counts, and trend direction. Decorative elements (sparklines, legend dots, progress bar fills, hover chevrons) are hidden from the accessibility tree.
- **Design polish** (macOS app): Visual refinements across eight views:
  - *Sidebar*: Per-profile gradient avatar (hue derived from profile name); compact-mode icon sizing improved; workspace chip shows available workspace count; nav items include badge counts in their accessibility labels.
  - *Titlebar*: Status dot animates when jamf-cli is missing; demo mode chip is tinted gold; hover popover reveals the resolved jamfCLI binary path.
  - *Overview*: Stat tiles with downward trends receive a danger tint and border; security agent cards below 80% coverage show a warn-tinted progress bar and gap count; drill-down cards animate border and shadow on hover.
  - *Fleet Overview*: Profile cards with issues show a warning-colored left-edge accent stripe; first-time profiles (no summary yet) use a dashed border instead of a solid hairline.
  - *Devices*: Search field shows a gold focus ring on focus; stale devices badge the Last Contact column with a clock icon; responsive column hiding collapses low-priority columns at <1200 pt; security status displayed as colored pills.
  - *Trends*: Metric pills show a leading accent bar on selection, a micro-sparkline of the last 8 values, and a pulsing danger wash on declining metrics; the hero chart value gets a metric-colored shadow and a date-range label; archive bars show date and value in a hover tooltip.
  - *Audit*: CRITICAL findings get a red left-edge accent bar; affected-count shown as an inline proportional bar; newly detected findings animate in with a "NEW" badge; resolved findings show a strikethrough with an ok-colored checkmark.
  - *Schedules*: Next-run tile shows a 60 s-tick countdown with a semicircular progress arc; run log is terminal-styled with per-line color coding for errors, warnings, and success keywords, and auto-scrolls only when already at the bottom.
- **Protect Computers Sheet**: New 14-column sheet listing Jamf Protect-managed Macs (hostname, serial, UUID, model, OS version, plan, tags, web protection / full disk access status, insights pass/fail/unknown counts, connection status, last connection). Driven by `jamf-cli protect computers list`. Gated by `protect.computers.enabled` (default off). Marked Experimental until pagination shape is verified against a live tenant.
- **Protect Alerts Sheet**: New 11-column sheet listing Jamf Protect alerts (created, severity, status, event type, computer, serial, plan, analytics, actions, tags, UUID). Driven by `jamf-cli protect alerts list`. Gated by `protect.alerts.enabled` (default off).
- **Protect Insights Sheet**: New 10-column sheet listing Protect compliance insights (label, section, description, pass/fail/none counts, enabled, tags, CIS IDs, UUID). Driven by `jamf-cli protect insights list`. Gated by `protect.insights.enabled` (default off).
- **Device Lookup screen** (macOS app): Search by serial, hostname, asset tag, or device ID; resolves via `jamf-cli pro device <id>` and renders the full DeviceDetail. Includes "Open in Jamf Pro" deep-link to the corresponding console page.
- **APIScope Toggle UX** (macOS app): The per-profile API scope chip in Data Sources is now an interactive Menu — Limited↔Full Admin selectable inline, with a confirmation dialog required for elevation to Full Admin.
- **Console Deep-Link Helpers**: Typed `consoleURL(...)` helpers cover computers, mobile devices, smart/static computer groups, policies, and computer/mobile config profiles, plus String-id overloads. Replaces ad-hoc URL construction across views.
- **jamf-cli First-Time Installer**: `JamfCLIInstaller.firstTimeInstall()` direct-downloads the latest GitHub release into `~/.local/bin/`. SHA256 verification against the release's `*.checksums.txt` is mandatory — install is refused if the checksums file is missing or the digest does not match. Existing upgrade path now flows through the same verification.
- **Platform Health Audit Sheet**: New `Platform Health` sheet driven by `jamf-cli pro audit --checks platform`. Surfaces seven platform-specific health checks (undeployed blueprints, blueprint deployment failures, stale blueprints, compliance benchmarks needing updates, MONITOR-mode benchmarks, empty platform scope, devices with failed DDM declarations). Gated by `platform.enabled` and `platform.audit_platform.enabled`.
- **School DEP Devices Sheet**: New sheet listing DEP-enrolled devices (Serial Number, Model, Color, Status, Profile Name, Device Name). Driven by `jamf-cli school dep-devices list`.
- **School iBeacons Sheet**: New sheet listing configured iBeacons (Name, UUID, Major, Minor, Description). Driven by `jamf-cli school ibeacons list`.
- **Jamf Protect Plans Sheet**: New 14-column `Protect Plans` sheet showing plan name, threat-prevention strategy, custom engine config, exception/analytic sets, and telemetry version per plan. First step of Protect feature graduation from experimental.
- **Protect Bridge**: New `ProtectCLIBridge` class graduates the experimental Protect plumbing into a first-class subclass of `JamfCLIBridge`. Includes auth-detection (`is_protect_available()`) and structured error classification (`_classify_protect_error()`).
- **CI Automation**: Added Dependabot configuration plus weekly workflows that watch for new jamf-cli releases and Python versions.
- **Jamf School Reporting**: Full support for Jamf School inventory and device group sheets in Python reports.
  - New **Compact Inventory**: CSV-driven inventory focusing on stale-status classification.
  - New **Sorted Device Groups**: Bridge-driven group reporting sorted by device count with multi-location support.
- **Native macOS App**: Introduced a complete SwiftUI-based desktop application for fleet overview, detailed inventory, health audits, and automated schedule management.
- **Health Audit Improvements**: New audit views in the macOS app for identifying stale devices, empty groups, and hygiene findings from jamf-cli data.
- **Group Hygiene Reporting**: Automated detection and reporting of unused or misconfigured device groups.
- **Config Management**: Expanded `ConfigView` in the macOS app to manage stale device thresholds, run retention policies, and jamf-cli cache settings.
- **Inbox Management**: Wired `SourcesView` to the workspace inbox for real-time monitoring and one-click clearing of generated reports.
- **Automated Scheduling**: Atomic LaunchAgent management for scheduled report runs across multiple profiles.
- macOS app **Fleet Overview** tab now aggregates initialized profile workspaces
  from historical summary JSON, showing per-profile device count, Stability
  Index, and last successful run without exposing local configuration paths.
- macOS app **Overview** and **Fleet Overview** surfaces now support drill-down:
  KPI cards, macOS distribution, failing rules, security-agent cards, recent
  activity, and fleet profile cards open detail pages with relevant metrics and
  actions to jump to related tabs.
- Added **Stability Index** trend metric as a management-level health score,
  weighted from compliance, patch posture, and inverse stale-device pressure.
- Added **Interactive Breadcrumbs** to all page headers; users can now click the
  parent view name (e.g., "OVERVIEW") to navigate back or switch tabs.
- Added **Keyboard Shortcuts** for core app actions: `Cmd + R` (Refresh),
  `Cmd + F` (Find/Search), and `Cmd + D` (Toggle Demo Mode).
- Added **Live Status Bar** to the app footer, providing real-time feedback and
  CLI output (e.g., "Collecting jamf-cli snapshots...") during long-running tasks.
- Added **Toast Notifications** for background task completion; a brief popup
  now confirms successful report generation or audit completion across all tabs.
- Added **Context Menus** (right-click) to device rows in Detailed Inventory and
  Overview tables with actions for "Open in Jamf Pro", "Copy Serial", and "Copy User".
- Added **Interactive Column Sorting** to inventory and audit tables.
- **Security Hardening**: Hardened `ProfileService` path safety with direct-child workspace root validation to prevent symlink-based traversal.
- **App Responsiveness**: Improved `DirectoryWatcher` responsiveness by reducing debounce interval and ensuring MainActor thread safety for Swift 6 concurrency.

### Changed

- Tracked jamf-cli dependency updated to v1.17.0. No code changes required.
  Notable upstream changes since v1.14.0:
  - v1.15.0: Spec-generated platform commands and bulk delete functionality added.
  - v1.16.0: New `jcds download <fileName>` and `jcds sync --dir <path>` commands for
    Jamf Cloud Distribution Service — not used by the app.
  - v1.16.1: Nil-safety fix for device platform section fields — picked up by the app's
    v1.16.1 minimum version floor (see entry below).
  - v1.17.0: New `--compact` flag (token-efficient output), `--select` flag (multi-field
    projection), and `doctor` diagnostic command. Inventory preload CSV export and app
    store app backup capabilities added. Classic API extended with ebooks, user-groups,
    and VPP scope support. Destructive commands annotated with `jamf:destructive`.
    None of these changes affect commands or flags used by the app.
- **Partial-success status for sheet-write failures** (Python CLI + macOS engine): When one or more sheets fail to write during `generate` / `school-generate`, the run now emits `status: "partial"` in `summary.json`, lists the failed sheets in `sheets.failures` (with `{"sheet": name, "error": "<Type>: <message>"}` entries), populates `counts.sheet_failures`, and logs `[partial] Report written with N sheet failure(s)` instead of the plain success line. Previously, sheet exceptions were swallowed and the run reported `status: "ok"` regardless. **Operator note**: tenants whose CSV column mapping has a pre-existing tolerated miss (`KeyError`/`ValueError` on a non-required sheet) will now surface as `status: "partial"` rather than silently skipping. Required sheets (e.g. Compliance with `compliance.enabled: true`) still raise `SystemExit` and fail the run as before. Required sheets are evaluated by `CSVDashboard.required_failures` on the Python side and by the `SheetSkippable`-conforming error protocol on the Swift side; non-conforming throws land in `failures` rather than being swallowed.

- **Design review pass across the dashboards** (macOS app):
  - *Pills never wrap mid-word*: `Pill` now applies `.lineLimit(1)` + `.fixedSize(horizontal: true, vertical: false)` internally. `CRITICA / L`, `INVESTIGAT / ING`, and `INAC / TIVE` no longer render across two lines in Protect and Updates tables. Column widths bumped where the underlying label is genuinely longer (Protect status 88 → 104 pt, Updates state 120 → 138 pt).
  - *EmptyStateView icon is visible*: foreground swapped from `hairlineStrong` (white @ 0.12) to `fgMuted` so the icon reads as a visual anchor rather than a ghosted artifact. The `NSAccessibility.announcementRequested` on-appear announcement was dropped — tab labels already speak themselves and `NSApp.keyWindow` can be nil for non-focused windows.
  - *Severity bars and severity Pills now agree per row*: Protect's `Alerts by Severity` card was using a different ramp from its own severity Pills below it (Medium read bright yellow on the bar, gold-brown on the Pill). Both routes now go through `Theme.Severity.{critical,high,medium,low}.inApp`, so the row colors line up.
  - *Status colors come from Theme tokens, not inline hex*: `PatchView.complianceColor` / `actionColor`, `OutreachView.daysSinceColor`, and `CompliancePostureView.barColor` now reference `Theme.Colors.danger / warn / goldBright / ok` instead of duplicating the same hex literals.
  - *OS-version palette is shared between in-app and export*: Security Posture's macOS donut and its PNG export now consume `Theme.ChartPalette.osVersionInApp` / `osVersionExport`. Exporting the chart no longer produces unexpectedly different slice colors. MobileFleet's iOS version chart aligns its export against the same palette's lead color.
  - *Empty states use one component, one icon weight, one padding*: nine hand-rolled empty states across Security Posture, Compliance Posture (already canonical), Outreach, Patch, Updates, Policy/Profile (both findings and profiles), Extension Attributes, Mobile Fleet, and Protect were converted to call `EmptyStateView(...)`. Each screen now picks a domain-appropriate SF Symbol. Protect's "no Protect data" state includes the four `jamf-cli protect *` commands that would populate it.
  - *KPI grid columns are aligned across screens*: every `LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, …)])` was raised to `220` to match the Overview screen, and `ProtectView.kpiGrid` switched from a fixed-3-columns layout to the same adaptive form. At 960 pt window width, Overview and Security Posture now show the same tile widths.
  - *"Showing N of M" copy unified*: every SectionHeader trailing that signals a row cap now reads `"\(shown) of \(total)"`; bare counts and "Showing first N" variants were removed. `PolicyProfileView.findingsCard` previously capped at 100 silently — the cap is now annotated.
  - *SectionHeader gained a `trailingValue:` slot*: passes a sentence-case string through `fg2` color without uppercase tracking. Used in Extension Attributes' Value Distribution card header where the EA name (e.g. "FileVault Status") was being rendered as "FILEVAULT STATUS" in tracked mono. The existing `trailingTag:` slot retains the uppercased Kicker behavior for actual tags.
  - *Hand-rolled tables unified*: Policy/Profile (findings + profiles) and Updates (failed plans + error devices) now consume new `DataTableHeader` / `DataTableRow` / `DataTableColumn` primitives from `Theme/Components.swift`. Column widths are preserved; row-level styling (per-row backgrounds, multi-line truncated error cells) carries through unchanged. Reduces three table dialects to one.
  - *Extension Attributes export header*: removed the redundant `Spacer()` between SectionHeader and Export PNG button — SectionHeader already has an internal Spacer, so the trailing tag and the export button were misaligned. Same view also drops the duplicate `.onTapGesture` on EA coverage rows.
  - *Patch titles table gains an Export PNG button*: routed through `DashboardChartExport` with a new `PatchTitlesTableExport` light-canvas view (848 × 448 pt). Matches the export pattern already established on Compliance Posture, Security Posture, Updates, Mobile Fleet, Protect, and Extension Attributes.
  - *Export canvas templates unified*: `DashboardExportCanvas` and `ExtensionAttributesView.BarChartExportView` no longer build two different headers — both consume a shared `DashboardExportHeader` so a strip of saved PNGs from different dashboards looks like one set. Export timestamps now include the timezone (`yyyy-MM-dd HH:mm 'UTC'`).
  - *Sidebar polish*: nav rows tint background `Color.white.opacity(0.04)` on hover (matches the workspace chip pattern); `avatarHue(for:)` spreads adjacent letters and offsets clear of the brand gold band so two profiles starting with `A` and `B` no longer pick near-identical hues; the avatar `accessibilityLabel` uses the same two-letter monogram the avatar visually shows.
  - *Protect date formatting*: rows like `731d ago` now render as the absolute date once the span exceeds 60 days. Under 60 days uses `RelativeDateTimeFormatter` with abbreviated units.
  - *Protect KPI subs*: Web Protection / Full Disk Access / Connected tiles read `"10 of 12 (83%)"` instead of a bare `"83%"`, matching the Security Posture KPI tile convention.
  - *Protect subtitle*: falls back to `criticalAlerts + highAlerts + mediumAlerts + lowAlerts` count fields when the `alerts` array is empty but the counts are present — fixes the case where demo data and partial real data produced a subtitle ("12 computers") that didn't match the cards rendered below.
  - *SecurityPostureView Action Items*: the always-zero P2 "Reserved" tile was dropped from the action items card. The card now shows only P0 and P1.
  - *StatTile sparkline color follows the delta*: when the delta direction is `.down` the sparkline defaults to `Theme.Colors.danger`; on `.up`, `Theme.Colors.ok`; on `.flat`, gold. Eliminates the case where an upward gold sparkline was drawn next to a red downward delta on the same tile.
- **Accessibility — respect macOS system settings** (macOS app):
  - *Increase Contrast*: Pill background opacity, Sparkline gradient fill, EmptyStateView message text, Sidebar caption text, and workspace chip background now react to `@Environment(\.colorSchemeContrast)` and gain weight when the system setting is enabled. No light-mode inversion — dark mode is preserved; tokens just step up.
  - *Reduce Motion*: TrendsView pulse animations on bad-trend pills and archive bars now respect `@Environment(\.accessibilityReduceMotion)`. Under reduce-motion, the danger wash and gold pulse are static while the underlying signal (icon, color, text) remains visible.
  - *Reduce Transparency*: Sidebar, StatusBar, and GlassPane swap `.regularMaterial` / `.ultraThinMaterial` for opaque `Theme.Colors.winBG2` when `@Environment(\.accessibilityReduceTransparency)` is on. GlassPane additionally swaps to a stronger border when reduced so the elevation cue survives.
  - *Color-blind redundant encoding*: RunsView and SchedulesView status pills now pair color with an icon (`checkmark` / `exclamationmark` / `xmark`) so last-run status remains identifiable under deuteranopia. Protect severity Pills, Protect alerts-by-severity bars, Policy/Profile findings Pills, Compliance Posture controlBar labels, Patch compliance numerics, and Updates statusBar labels use the same pattern (critical / high / medium / low mapped to SF Symbols). Severity remains identifiable for users with deuteranopia or under macOS *Display → Color Filters → Deuteranopia*.
  - *WCAG 2.1 contrast pass*: dark-theme tokens that failed AA Normal at 10.5 pt were lifted to pass. Pill `.muted` fg moved from `fgMuted` (2.40:1) to `fg2` (5.50:1); Pill `.warn` fg `#FFB340` → `#FFCE7A` (3.82 → 4.59:1); Pill `.danger` fg `#FF8077` → `#FFA39A` (3.77 → 4.83:1); `tealBright` `#3A8A8A` → `#4FAAAA` (3.83 → 5.89:1); `fgDisabled` `#5A5A60` → `#8A8A90` (2.41 → 4.68:1). Log-line error/warn colors in `GenerateSheet` and `SchedulesView` and `PNPButton.danger` fg mirror the new Pill fg targets for consistency. The full matrix and methodology live in `accessibility-audit.md`.
  - *Dynamic Type for body text*: pinned `.system(size: ...)` calls for non-display body text were switched to SwiftUI semantic fonts (`.callout` / `.footnote` / `.caption` / `.caption.monospaced()`) across all 16 primary screens (OverviewView, ProtectView, SchedulesView, HealthCheckView, TrendsView, RunsView, and 10 others). Users on *System Settings → Displays → Larger Text* see body text, captions, and help text grow while the typographic identity (serif H1s, mono kickers, 32 pt numeric metrics, SF Symbols) stays anchored.
- **Theme tokens for log-line coloring** (macOS app, `Theme/Theme.swift`): Named tokens `dangerSoft` (`#FFA39A`) and `warnSoft` (`#FFCE7A`) replace inline hex literals for terminal-style log output in RunsView and SchedulesView. Ensures consistent coloring across live-output views and centralizes audit color maintenance.
- **Sidebar Surface tier on interact** (macOS app): Navigation row hover tint now uses `Theme.Surface.hover(contrast)` which bumps opacity when Increase Contrast is on. Workspace chip swaps to `Theme.Surface.interactive(contrast)` tier when engaged instead of clamped opacity > 1. Sidebar brand block truncates with `.lineLimit(1).truncationMode(.tail)` for long org names.
- **Schedules popover adaptive height** (macOS app, `SchedulesView`): Run-log popover changed from fixed `height: 260` to `minHeight: 200, maxHeight: 320` so it adapts on narrow windows without clipping.
- **Schedules exit-code pill always shows code** (macOS app, `SchedulesView`): Changed from showing "DONE" / "EXIT 0" to always displaying "EXIT N" with tone and icon based on exit code (0 → teal+checkmark, non-zero → danger+xmark).
- **RunsView empty state and context menu** (macOS app, `RunsView`): Hand-rolled empty state migrated to `EmptyStateView` for consistency. Reveal button enabled unconditionally, falling back to run-history root when no run selected. Per-row right-click context menu now mirrors header (Copy log, Export log, Reveal in Finder).
- **TrendsView export unified** (macOS app, `TrendsView`): Chart export migrated to shared `DashboardExportCanvas` pipeline, eliminating 15+ inline hex-color literals. Metric display now renders flat-delta metrics as `"—"` in muted color instead of misleading `+0%`. Archive bar heights normalize to visible data range instead of metric maximum, making sparse trends visible.
- **ExtensionAttributesView empty-state icon** (macOS app, `ExtensionAttributesView`): Swapped icon from `tag` to `slider.horizontal.below.rectangle` to better convey user-defined data slots rather than mail labels.
- **Sidebar is scrollable** (macOS app): the left navigation column now wraps the section stack in a `ScrollView` so the SYSTEM section is reachable on 13" MacBook Pro screens. Compact-rail tray backdrop and workspace chip preserved.
- **Window min-width unified to 960pt** (macOS app, `JamfReportsApp.swift`): the static `minSupportedWidth = 960` constant (with a WCAG 1.4.10 docstring) and the actual `.frame(minWidth:)` were out of sync (the frame was 1200). Both now use the constant — the app is honest about supporting the documented breakpoint.
- **Overview KPI grid reflows on narrow windows** (macOS app): grid columns switched from `.flexible()` to `.adaptive(minimum: 220)` so tiles collapse to fewer columns at narrow widths instead of squishing into unreadable strips.
- **Trends chart Y-axis dynamically fits data** (macOS app): the hero chart's Y-domain now uses `min(metric.minY, dataMin)...max(metric.maxY, dataMax)`. The metric's `minY`/`maxY` constants are treated as a *minimum visible frame* (preferred when data is in-range), not a hard clamp. A Stability Index of 0% is now visible instead of disappearing below `minY: 40`; a Stale count of 101 is visible instead of clipping above `maxY: 60`.
- **Trend chart interpolation switched from `.catmullRom` to `.monotone`** (macOS app): Catmull-Rom splines can overshoot the data envelope between near-zero control points, producing visible "dips below zero" even though no actual data point was negative. `.monotone` (Fritsch-Carlson) provably stays within the envelope.
- **Trends title-bar subtitle reflects the active range** (macOS app): previously hardcoded to `"26W"` regardless of selection. The `Trends` tab subtitle and the picker selection are now both bound to the `@AppStorage("defaultTrendRange")` key, so the title bar shows `Trends / W4` when W4 is selected, etc. Side effect: picker selection persists across navigation.
- **Trends multi-line comparison chart Y-scale**: changed from hardcoded `30...100` to `0...100`. The previous range silently clipped any value below 30% (e.g. FileVault at 0%, early-deployment compliance).
- **Trends archive bar heights normalize to `metric.maxY`** (macOS app): the formula previously assumed a 0-100 percentage metric, producing nonsensical bar heights for raw-count metrics (Stale, Active Devices). Now normalizes against the metric's actual maximum.
- **Trends bad-trend pulse fires only on actual declines** (macOS app): the danger pulse animation previously fired on any non-positive delta, including `0` (flat trend or first-snapshot delta). Restricted to `delta < 0`.
- **Overview first-snapshot delta hides** (macOS app): when only one snapshot exists, the delta row showed `+0.0pp` / `+0` as if a real comparison was made. The tile now hides the delta row when fewer than two snapshots are available.
- **Sparkline lower bound clamped at 0** (macOS app, `Theme/Components.swift`): the Sparkline component normalized to `values.min()...values.max()`, allowing the visible baseline to sit below zero for percentage metrics with near-zero readings. The lower bound is now clamped to `max(0, values.min())`. Internal change; no caller updates needed.
- **`DailySummary` fields `fileVaultPct`, `osCurrentPct`, `patchPct` are now `Double?`** (macOS app, `SummaryJSONParser.swift`): previously non-optional `Double` with `0.0` initialization when source data was absent or failed to decode, making "no data" indistinguishable from a real 0%. Decoder uses `decodeIfPresent`; `ReportEngine` leaves them `nil` when absent; downstream consumers (`SecurityScoreCalculator`, `FleetOverviewView`, `TrendStore`, `Models.TrendSeries.stabilityIndex`) `guard let` / `if let` unwrap. Pulls one item out of `BACKLOG.md`.
- **`build-app.sh` codesign + version validation** (macOS app): `build-dmg.sh` and `build-pkg.sh` both now read `CFBundleShortVersionString` and `CFBundleVersion` from the built `Info.plist` and fail hard if either is missing or invalid. Release builds also `codesign --verify --deep --strict` the `.app` before staging — preventing an unsigned bundle from being wrapped in a signed DMG/pkg and submitted to notarization with a confusing failure.
- **Protect Bridge graduation**: `JamfCLIBridge.protect_*` shim methods (deprecated in v2.0) have been removed. Internal callers now construct a `ProtectCLIBridge` via `_build_protect_bridge(config)`, which honors the dedicated `protect.*` config block (`data_dir`, `profile`, `use_cached_data`) so Pro and Protect can target different tenants. `_protect_commands` / `_require_protect_command` likewise moved from `JamfCLIBridge` to `ProtectCLIBridge` where they always belonged.
- **Protect collect planner** now gates Protect snapshots on `is_protect_available()` — when Protect is unconfigured for the active profile, the collector emits a single `[skip]` line instead of a misleading auth error. The `cmd_check` Protect probe likewise replaces its placeholder-value heuristic with the same availability call.
- **Overview screen tile layout**: Stat tiles on the Overview screen now use a fixed-count flexible grid; previously, an asymmetric `minWidth` on the primary tile caused right-side tiles to collapse into single-character columns on live workspaces.
- **Titlebar breadcrumb is clickable**: The "Tab Name / SUBTITLE" path at the top of every screen now acts as a navigation control — clicking either segment pops the active tab's `NavigationStack` back to root.
- **Minimum supported jamf-cli is now v1.16.1** (raised from v1.14.0). Picks up the platform-section nil-guard in `pro device <id>` (jamf-cli PR #185). The pre-v1.4 patch-status `installed`/`total` shape is no longer parsed — only `on_latest`/`on_other` is supported. The older `update-status` shape (`summary`/`ErrorDevices`) is preserved pending live verification; `status_summary` remains the canonical path. Users on older versions must upgrade via Homebrew (`brew upgrade jamf-cli`). The app surfaces a notice in Settings when the installed version is below the floor rather than hard-failing — most code paths still work.
- **v1.6.0 Compatibility**: Updated patch and update-status parsers to support the new JSON schema introduced in jamf-cli v1.6.0.
- **Python Runtime**: Switched to pinned SHA256 verification for bundled Python runtime assets on both arm64 and x86_64 architectures.
- **Test Suite**: Expanded Swift test coverage for core services including `ConfigService`, `ProfileService`, `CSVInboxService`, and `LaunchAgent` management. Added negative path testing for security boundaries.
- **Date Robustness**: Reconciled Python date-handling logic to be more resilient to clock skew and diverse timestamp formats using UTC-aware pandas parsing across all school-related sheets.
- **Architecture Cleanup**: Removed deprecated `_write_device_groups` and `_write_device_inventory` in favor of more specialized methods.
- Compliance failure-count parsing is now fail-closed: `strict_parse_failures()`
  raises `ValueError` on non-numeric values (empty, "N/A", "null", etc.) instead
  of silently treating them as 0. In the summary JSON path, unparseable values
  cause `compliancePct` to be omitted (GUI shows "no data") rather than exiting.
  CSV sheets log unparseable details and exclude those rows from compliance bands.

### Fixed

- **`api_key` / `apikey` leaked in free-text log lines** (Python CLI + macOS app, `LogRedactor`): both `LogRedactor` implementations already redacted `api_key` / `apikey` JSON keys in `redact_json` walks, but the `_SECRET_PATTERNS` / `patterns` table omitted the matching free-text regex. A jamf-cli echo of an API key in a log line (e.g. `apikey="..."`) survived redaction. Both redactors gained a generic `api_?key` pattern (case-insensitive, 8-char value floor mirroring `client_secret`); diagnostic bundles and run logs now scrub both spellings.
- **`patchPct` written as `0.0` floor when `patch_status` failed** (Python CLI, `_emit_summary_json` CSV path): the CSV branch initialized `patch_pct = 0.0` and unconditionally wrote `patchPct: 0.0` to `summary.json`, even when `bridge.patch_status()` raised. The Swift `DailySummary.patchPct` is `Double?`, so the `0.0` was treated as a real data point and plotted as a 0% trend floor. The key is now omitted (matching the existing `compliancePct` treatment and the Swift `Double?` shape); the warn message now reads "patchPct omitted (no data)".
- **`isTrustedJamfCLIExecutable` skipped the M-01 codesign gate** (macOS app, `LaunchAgentWriter`): the helper used by `runMultiNow`'s legacy multi-profile path verified the jamf-cli candidate by path identity (`ExecutableLocator.locate` + `sameResolvedPath`) but not by signature. A tampered jamf-cli planted at the located path would have satisfied the path check and launched. The helper now runs `CLIBridge.codesignGate` after the path check, closing the 4th spawn site identified in the M-01 review. A `_testLocatedOverride` parameter (test seam only) lets unit tests reach the gate without owning the real binary path.
- **Multi-profile "Run now" failed with "paths are not trusted"** (macOS app, `LaunchAgentWriter`): `nativeMultiWrite` omitted the `WorkingDirectory` key, but `runMultiNow`'s `isExpectedMultiWorkingDirectory` guard required it to match `ProfileService.workspacesRoot()`. Every multi-profile Run now click failed. Three coordinated changes: writer now emits `WorkingDirectory`; validator accepts a missing key (self-heal for pre-existing plists); the compound guard was split so the error message names which path failed (stdout / stderr / WorkingDirectory) and tells the user to re-save the schedule. The self-heal now emits a `[warn]` line so the substitution isn't silent.
- **Config decode failed on every collect/generate** (macOS app, `YAMLCodec`): the parser required block-sequence list items at `indent + 2`, but config.yaml files written by `workspace-init` and edited in the GUI use YAML's compact form where list items share the parent key's indent (valid YAML; PyYAML/ruamel accept it). The result was that `security_agents`, `custom_eas`, and similar lists silently decoded as empty mappings, producing "Config decode failed (config.yaml): The data couldn't be read because it isn't in the correct format" on every run while the engine quietly fell back to default config — so generated reports were missing custom EAs and security agents. New `peekBlockSequenceIndent` lookahead finds sequences at either indent. As a corollary, an empty `key:` followed by a sibling key now decodes as `null` rather than `{}` (which previously failed Array decode for any Optional list field).
- **`pro scripts list` JSON blob leaked into the live run log** (macOS app, `CLIBridge.runAndCapture`): stdout was being both captured for the report engine and streamed to `onLine`. For commands like `pro scripts list --output json` whose stdout is a 360 KB JSON payload, the full body (including embedded script source) flooded the live console — including a complete FileVault decrypt script body bleeding into stderr lines from other profiles. stdout is now captured silently; jamf-cli progress messages continue to stream via stderr.
- **Schedules live output was not selectable / copyable** (macOS app, `SchedulesView.RunLogConsole`): the `Text` lines in the live-output popover gained `.textSelection(.enabled)` and the popover header gained a Copy-all button that joins every line into the clipboard. Users can now copy error text for triage without screenshotting.
- **Recent runs had no Reveal-in-Finder action** (macOS app, `RunsView`): the header gained a Reveal button (next to Refresh / Copy log / Export) and each run row gained a right-click "Reveal log in Finder" context menu. Both route through `SystemActions.reveal`, which is now `@discardableResult` returning `Bool` and logs via `AppLogger.ui.warning` when the path falls outside the allow-list, giving operators an observable signal for the previously silent no-op.
- **"Run now" on Schedules always failed with "stdout log" path error** (macOS app, `LaunchAgentWriter.nativeManualRunPlan`): the validator built the expected `StandardOutPath` via `expectedMultiLogURL(filename: "").deletingLastPathComponent()`, which stripped the per-label folder — comparing `~/Library/Logs/JamfReports/stdout.log` against the writer's actual `~/Library/Logs/JamfReports/<label>/stdout.log`. The validator now uses the helper correctly, passing the actual filenames. Test gap (round-trip writer↔validator) tracked in `BACKLOG.md` since the relevant functions are `private`.
- **Trends chart and Overview sparklines no longer dip below zero** (macOS app): see the *Changed* section for the combined fix — `.catmullRom` → `.monotone` interpolation plus dynamic Y-domain in the hero chart plus Sparkline lower-bound clamp plus optional metric types in `DailySummary`. The "below zero" visual symptom had four compounding root causes; all four are addressed.
- **Trends title bar shows the active range** (macOS app, `ContentView.swift`): previously hardcoded `"26W"` regardless of picker selection.
- **Privacy-modifier convention** (macOS app, logging): `AppLogger` calls added in the recent review pass — `DashboardChartExport.run`, `DashboardChartExport.render`, and `ExtensionAttributeService.load` decode-error branches — used `privacy: .public` for both file paths and `error.localizedDescription`. The project's existing convention (per `ReportEngine.swift`) is `lastPathComponent` (public) + `error.localizedDescription` (private). Updated to match: full paths now log as `lastPathComponent`, and error descriptions are redacted by the OS unified-log system when viewed by other users.
- **Silent PNG export failures** (macOS app): `DashboardChartExport.run` (and the EA-dashboard equivalent) previously dropped render and write errors with `try?` after the user had already confirmed a save destination. Both helpers now return `Result<URL, ExportError>?`; each dashboard caller posts a danger-style toast on `.failure` and `AppLogger.ui.error` records the underlying error. The user-visible action no longer fails silently when the disk is full, the destination is unwritable, or `ImageRenderer` returns nil.
- **EA snapshot decode failures hidden as "no data"** (macOS app): `ExtensionAttributeService.load(resultsURL:definitionsURL:)` used `try?` on the JSON decode, making a truncated or corrupt `ea-results.json` indistinguishable from a pre-first-collect empty state. Decode errors now log to `AppLogger.engine.warning` with the failing file path so a stale or malformed snapshot is diagnosable from `Console.app`.
- **Unstable mobile-device row IDs** (macOS app, Mobile Fleet): `Either<L, R>.id` returned `UUID().uuidString` when both `MobileDeviceListRow.id` and `MobileDeviceInventoryItem.mobileDeviceId` were nil, generating a fresh random identity on every render pass. SwiftUI Table selection and scroll position now use a deterministic fallback (`light-<serial>-<name>` / `rich-<serial>-<name>`) so rows without server IDs stay stable across redraws.
- **PNG-export duplication and missing a11y in EA dashboard** (macOS app): `ExtensionAttributesView.exportDistributionPNG` reimplemented the full `NSSavePanel` + `ImageRenderer` + `try?-write` pipeline and the corresponding button had no `accessibilityLabel` or `help`. The function now delegates to `DashboardChartExport.render(...)` (a sibling of `.run` that accepts an already-framed view), and the button has the same a11y modifiers as every sibling Export PNG control. The unused `isExporting` state and `AppKit` import were removed.
- **Skip-expensive subtitle omitted Extension Attributes** (macOS app, Settings): When the "Skip expensive collections" toggle is on, the subtitle listed Posture/Patch/Updates as affected. Since `ea-results` is one of the four suppressed commands, the Extension Attributes dashboard is also affected; the subtitle now lists all four.
- **Trends Export PNG missing accessibility metadata** (macOS app): The reference Export PNG button in Trends had no `accessibilityLabel` or `help`. Added both so VoiceOver announces the active metric and the button's purpose, matching the bar set by the new dashboards.
- **`alertsBySevirityCard` typo** (macOS app, Protect): renamed to `alertsBySeverityCard`. Internal only — no user-visible impact.
- **CollectFilterTests tautology** (macOS app, tests): `testSkipExpensiveFalsePreservesAllPlannedKinds` used `.filter { _ in true }` (identity), which asserted nothing about production behavior. Replaced with `testSkipExpensiveDeltaIsExactlyTheExpensiveKindsSet`, which exercises both branches and asserts the symmetric difference equals `expensivePerDeviceKinds`. Added `testPlannedKindsCountMatchesProductionCommandList` as a drift guard against silent kind additions in `ReportEngine.collect`.
- **Trend metric silent corruption** (Python CLI): `_build_summary_from_bridge` and `_emit_summary_json` silently wrote `0.0` to `summary.json` when any bridge call (security_report, inventory_summary, device_compliance, patch_status) raised an exception. The 0.0 was indistinguishable from a real zero reading in Trends charts. All five metric collection blocks now log a `[warn]` line on failure; `0.0` is still written as a sentinel (required by the Swift decoder) but the failure is now visible.
- **Cache-write failure hidden from fallback chain** (macOS app): `CachedDataFallback.runWithFallback` used `try?` on `saveSnapshot(data)`, silently discarding disk errors (ENOSPC, EACCES). If the cache was never written, the next live failure would hard-error instead of falling back gracefully. Now logs the write failure at `AppLogger.engine.warning` and returns the live data normally.
- **`SystemActions.open` accepted plain `http` URLs** (macOS app): The browser-open branch allowed `http` in addition to `https`, and accepted any URL regardless of whether it had a valid host. Now requires scheme `== "https"` and a non-empty host; bare scheme URLs (e.g. `javascript:`, `data:`) are silently dropped.
- **Silent `return -1` after `ensureWorkspace`** (macOS app): Four call sites in `CLIBridge` returned `-1` with no output when `ProfileService.workspaceURL` returned nil after `ensureWorkspace` succeeded — an unreachable-in-practice but hard-to-diagnose state. All four now emit a `.fail`-level `LogLine` to the Runs screen and an `AppLogger.cli.error` entry before returning.
- **Background refresh failures were invisible** (macOS app): `RefreshCoordinator.performRefresh` incremented `failureCounts` on non-zero collect exits but emitted no log and published no state. Auth expiry or server outage silently staled all workspace data. Now logs each background refresh failure at `AppLogger.cli.warning` with the exit code and consecutive-failure count.
- **Workflow script injection vector** (CI): The jamf-cli version-watcher workflow interpolated the upstream release tag directly into a `run:` shell context. A malicious tag value from `Jamf-Concepts/jamf-cli` could be injected into the shell. The tag is now validated against `^v?[0-9][0-9A-Za-z.+\-]*$` before being written to `$GITHUB_OUTPUT`, and subsequent steps reference it via `env:` rather than direct `${{ }}` interpolation.
- **Cache directory permission errors were indistinguishable from missing directory** (macOS app): `cachedJSONSnapshots` used `try?` on `contentsOfDirectory`, treating ENOENT (expected on first run) identically to EACCES or other errors. Now uses `do/catch` with a specific `NSFileReadNoSuchFileError` guard — ENOENT returns an empty list silently; other errors are logged at `AppLogger.cli.warning`.
- **Security Hardening**: Resolved path-traversal risks by sanitizing trailing-slashes in workspace paths and validating profile names in `TrendStore`.
- **HTML Security**: Hardened HTML reports against branding-driven markup/style injection via escaped titles and topbar branding.
- **UI Stability**: Fixed Swift compiler ambiguities and missing return statements in various app views (`SchedulesView`, `AuditView`).
- **Data Integrity**: Improved error normalization for cached Jamf software-update responses to prevent blank report sheets.
- `_emit_summary_json` now validates existing summary files before skipping:
  parses JSON and checks for required keys (`date`, `totalDevices`, `source`);
  regenerates instead of using corrupt data.
- Compliance parsing no longer crashes in summary path: removed `sys.exit(1)`
  when unparseable values are found; sets `comp_pct = None` and logs a warning.
- Font loading on remote Macs: bypassed SwiftPM's `Bundle.module` lookup for font resources so custom fonts load correctly when the app bundle is copied to a different Mac.
- Canonical macOS bundle layout: normalized the SwiftPM resource bundle directory structure so resource paths resolve correctly in production builds outside the build tree.
- Per-profile drill-down: fixed pluralization of time-ago labels and corrected a missing Stability trend chart on the per-profile detail view in Fleet Overview.
- Tests for `max_cache_age_hours` enforcement in `test_bridge.py`:
  `test_max_cache_age_raises_when_cache_too_old`,
  `test_max_cache_age_skips_check_when_zero`,
  `test_max_cache_age_uses_cache_when_fresh`.
- Tests for `JamfCLIBridge.audit()` and `group_analyze()` methods:
  `test_audit_calls_correct_command`,
  `test_audit_with_category_adds_checks_flag`,
  `test_group_analyze_unused_mode_adds_flag`.
- Fixed chart layout overflow in the macOS app where charts could go "off the page"
  due to categorical string X-axis; now uses continuous `Date` scaling.
- Fixed timeline range filtering (W4–W52) to be duration-based rather than
  snapshot-count based, ensuring correct behavior when daily snapshots exist.
- Fixed chart scaling for sparse data: charts now anchor to the selected time
  domain (e.g., a full year for W52) rather than stretching few points to fill.
- Improved responsiveness of **Trends** view; comparison cards now stack
  vertically on narrow windows using `ViewThatFits`.
- Added **Data Staleness Indicators** to headers; timestamps now turn amber (>24h)
  or red (>7d) with a relative age label to warn when viewing old cached data.
- Improved search discoverability; `Cmd + F` now automatically focuses the search
  field in **Detailed Inventory** and **Health Audit** views.
- Health Audit now tracks drift between cached audit snapshots, badges findings
  that are new since the previous run, and shows recently resolved findings.
- Multi-profile automation now has a dedicated `multi-launchagent-run` command
  that fans out the existing LaunchAgent workflow across initialized profile
  workspaces, with aggregate status JSON and per-profile results.
- Fixed optional metrics (Stability, NIST Compliance) in the macOS app **Overview**
  rendering as 0.0% when no historical data exists; now shows "--" and "No Data".
- Manual multi-profile "Run now" actions in the macOS app now append their output
  to the standard schedule logs and record exit status correctly.
- Hardened device row identity to prevent collisions for records that capture
  a numeric Jamf ID but lack a serial number or name.
- Fixed sidebar trend badge to honor custom `charts.historical_csv_dir` paths
  instead of hardcoding the default snapshots directory.
- Manual multi-profile "Run now" now rejects legacy `jamf-cli multi`
  LaunchAgent plists that point at a fake executable with the same basename
  instead of the trusted `jamf-cli` discovered by the app.
- Multi-profile LaunchAgent schedules now read their aggregate status JSON and
  treat `[fail]`, `Error:`, and non-zero exit markers in logs as failed runs,
  so a failed profile fan-out no longer appears as OK in the schedule list.
- Trends now keep optional metric values paired with their original snapshot
  dates, preventing Compliance, CrowdStrike, and Stability data from drifting
  onto the wrong date when summaries mix CSV-only and jamf-cli-backed metrics.
- Active Devices demo trends now use the demo total-device series and clamp
  mismatched demo date/value arrays, preventing crashes when viewing that metric.
- "Open in Jamf Pro" context-menu actions now appear only when a device has a
  numeric Jamf computer ID populated from inventory or patch-failure data,
  avoiding invalid URLs built from serial/name-based local row IDs.
- Breadcrumb navigation actions now use main-actor closures, resolving Swift
  concurrency warnings from page-header navigation callbacks.
- macOS app Trends **Export PNG** now renders readable, self-contained chart
  images with a light background, title, date range, gridlines, axis labels,
  point markers, highlighted latest point, and summary stats instead of sparse
  dark images with little context.
- Active Devices PNG exports now use dynamic y-axis scaling so count metrics no
  longer flatten into a near-empty line against a hardcoded range.
- Multi-profile schedules now run the saved JRC LaunchAgent command instead of
  bypassing automation through `jamf-cli multi -- pro collect`, preserving the
  selected mode, base profile, target profile list/filter, sequential setting,
  logs, and status-file behavior.
- Health Audit, Group Hygiene, and Backups app views received focused usability
  refinements: compact KPI summaries, last-run timestamps, clearer affected
  counts, recommendation details, group-type/status pills, bulk ID/CSV helpers,
  improved backup labels, diff selection hints, and syntax-colored diff output.
- When `--csv` is explicitly provided but the file is unreadable, `generate`
  now exits with an error instead of silently producing a workbook with no
  CSV sheets.
- When the Compliance sheet is enabled in config but fails during generation,
  `generate` now exits with an error rather than silently skipping the sheet.
- The output workbook is now written to a `.partial` temp file and atomically
  renamed to the final path only after a successful `wb.close()`, preventing
  partially-written `.xlsx` files from being left on disk if the process is
  interrupted mid-write.
- Compliance failure counts of `""` or `"N/A"` no longer silently count as
  passing. Unparseable values are excluded from the compliant count in both
  the summary JSON and the Compliance sheet. The sheet now shows an
  "Unparseable (excluded)" row when any values could not be parsed, making
  the data quality issue visible.
- Merging multiple CSVs via `--csv` now deduplicates rows by serial number.
  If the same serial appeared in more than one input file, the first
  occurrence is kept and a warning is printed.
- Fleet Drift comparison now warns when a historical CSV snapshot contains
  duplicate serial numbers, rather than silently discarding them.
- Unexpected exceptions that escape a command (e.g. network errors, malformed
  JSON) now print a clean `Error: <type>: <message>` line to stderr and exit 1,
  instead of surfacing a raw Python traceback with local paths.
- **Build Fix**: Fixed a missing `return` statement in `SchedulesView.swift` that prevented the macOS app from building.
- **Swift Compiler**: Simplified `latestJson` closure in `AuditView.swift` to resolve a compiler ambiguity error.
- macOS app builds now fail fast when component or bundle signing fails instead
  of continuing with a partially signed app.
- Bundled Python runtime builds now require a pinned SHA256 before downloading,
  extracting, or copying a runtime asset.
- Swift jamf-cli install/update subprocesses now drain stdout and stderr while
  the process is running, avoiding hangs when a command emits enough output to
  fill a pipe buffer.
- Manual scheduled "Run now" execution now rejects tampered LaunchAgent plists
  whose Python executable, script path, config/status paths, log paths, or
  profile do not match the generated command contract.
- LaunchAgent environments are now rebuilt from a small trusted set instead of
  inheriting plist-controlled `PATH`, `JAMFCLI_PATH`, `PYTHONHOME`, or
  `PYTHONPATH` values.
- `launchagent-setup` now writes LaunchAgent plists atomically and restores the
  previous plist if `launchctl bootstrap` fails.
- `backup` now removes partial backup directories on subprocess, stats,
  manifest, or final rename failures and reports cleanup failures explicitly.
- `inventory-csv` now writes through a destination-local temp file before
  replacing the final CSV, preserving an existing export if the write fails.
- `generate` now emits trend summary JSON only after the workbook closes
  successfully, and `--force-summary` can explicitly replace an existing
  same-day summary.
- Cached Jamf managed-software-update endpoint errors are now normalized to the
  same no-data workbook rows as live `jamf-cli` failures, so cached reports no
  longer produce blank Update Status/Failures sheets when the tenant toggle is off.
- Reduced macOS app file-opening and onboarding exposure by removing the unused
  `/Applications` allow-list entry and redacting profile credentials from
  registration failure output before it is shown in the UI.
- Hardened generated HTML reports against branding-driven markup/style injection:
  page titles and topbar branding are escaped, accent colors are limited to hex
  values, inline logos must be small bitmap images, and SVG logos are rejected.
- Hardened macOS app multi-profile "Run now" execution so tampered LaunchAgent
  plists cannot redirect the aggregate status file or stdout/stderr logs outside
  the generated `~/Library/Logs/JamfReports/<label>/` directory, and the saved
  `multi-launchagent-run` arguments must match the generated command contract.
- macOS app report actions now choose a Python interpreter that can import the
  bundled report dependencies, and the workspace banner now distinguishes a
  missing `config.yaml` from a missing workspace directory.
- macOS app scheduled runs now show computed next-run times and last-run status
  from the generated LaunchAgent status/log files; manual "Run now" uses the
  schedule's `launchagent-run` command so it records run history consistently.
- Turning demo mode off now removes the synthetic `meridian-prod` local
  workspace and any generated demo LaunchAgents so the demo profile does not
  leak into live profile discovery.
- Hardened macOS app profile handling around connection validation, workspace
  initialization, LaunchAgent labels, and live-mode trends so invalid profile or
  schedule names are rejected consistently and live users are not shown synthetic
  compliance-band chart data.
- The macOS app now delegates scheduled-run LaunchAgent creation to Python's
  `launchagent-setup`, using the shared status-file, log, CSV inbox, and
  `com.github.tonyyo11.jamf-reports-community.*` plist format; old
   `com.tonyyo.jrc.*` app-generated plists are removed on launch.
 - Fixed `DeviceRecordMerger` not updating `jamfIDIndex` after merging records
   with a new `jamfID`, causing subsequent lookups by Jamf ID to miss updated records.
 - Fixed `TrendStore` timezone mismatch: `parsedDate` used UTC while
   `filterSummaries` used `Calendar.current`, causing date-range boundaries to
   shift during DST transitions. Both now use `Calendar(identifier: .iso8601)`.
 - Fixed `DailySummary` decoding to use explicit `init(from:)` with
   `decodeIfPresent` for optional keys (`compliancePct`, `crowdstrikePct`),
   preventing decode failures when Python omits CSV-only metrics.
 - Fixed `cmd_multi_launchagent_run` missing timeout: `ThreadPoolExecutor` now
   uses `wait(futures, timeout=3600)` so a hanging profile run cannot block
   the pool indefinitely; timed-out profiles are recorded as failed.

### Removed

- Removed unwired Swift prototype status/history/benchmark screens, their
  orphaned single-consumer services, unused demo fixtures, unused theme tokens,
  and unused private Python helpers.

## [1.3.0] - 2026-04-24

### Fixed

- `cmd_inventory_csv` now reads `jamf-cli pro computers list` responses correctly.
  Earlier versions read top-level keys (`name`, `serialNumber`, `operatingSystemVersion`,
  `location.username`) but `jamf-cli` returns nested objects (`general.name`,
  `hardware.serialNumber`, `operatingSystem.version`, `userAndLocation.username`) and,
  by default, only includes the General section. The result was inventory CSVs where
  every non-id/udid field was empty. The bridge now requests
  `--section GENERAL --section HARDWARE --section OPERATING_SYSTEM
  --section USER_AND_LOCATION --section DISK_ENCRYPTION --section SECURITY`, and
  `_inventory_export_row()` resolves values through `_flatten_record` plus a new
  `INVENTORY_FIELD_CANDIDATES` lookup table that handles both nested (current) and
  flat (legacy) shapes.
- Per-device `pro device <id>` enrichment is no longer the only source for FileVault,
  SIP, Firewall, Bootstrap Token, and Gatekeeper columns — those values now come from
  the inventory list's SECURITY section. Setting
  `inventory_csv.skip_security_enrichment: true` is now safe with no data loss for
  the standard security columns; it simply skips redundant per-device API calls.

### Added

- New `jamf_cli.command_timeout_seconds` config key (default `300`) sets the per-call
  timeout for jamf-cli subprocess invocations. The previous hardcoded 120s timeout
  was insufficient for slow Jamf Pro instances or large fleets.
- New `jamf_cli.ea_results_timeout_seconds` config key (default `600`) sets a
  longer timeout specifically for `pro report ea-results --all`, which is consistently
  the slowest jamf-cli call because it queries every EA value across the fleet.
- New `inventory_csv` config block with `max_workers` (default `20`) and
  `skip_security_enrichment` (default `false`). Replaces the previous hardcoded
  `max_workers=8` and provides an opt-out for the per-device security enrichment
  loop now that the inventory list returns security fields directly.
- `JamfCLIBridge.computers_list()` accepts a `sections` argument and converts it to
  repeated `--section` flags. `_run()` and `_run_and_save()` accept an optional
  `timeout` override.

### Changed

- Tracked jamf-cli dependency updated to v1.14.0. No code changes required.
  Notable upstream changes in v1.14.0: added `-vv` (request headers) and `-vvv`
  (request and response bodies) verbose levels — additive and orthogonal to this
  tool's stdout JSON parsing. Generator command ingests Jamf Pro 11.27.0
  monolith OpenAPI spec — improves command coverage upstream without affecting
  any commands this tool already calls.

## [1.2.0] - 2026-04-20

### Added

- **`export-reports` command** — generates dated, filtered CSV snapshots from the
  wide `automation_inventory_*.csv` produced by `launchagent-run --mode jamf-cli-full`.
  Configured via the new `export_reports` list in `config.yaml`.  Each entry defines
  a name, output directory, filename template (`{ts}` is replaced with a timestamp),
  schedule (`daily`, `mon,wed,fri`, `1st-of-month`, etc.), optional row filter
  (`within_days` or `exclude_values`), and optional column selection/rename map.
  State files in `jamf-cli-data/state/export-<name>.last` prevent double-writes
  within the same day.
- `export-reports` runs automatically as the final step of
  `launchagent-run --mode jamf-cli-full` when `export_reports` entries are
  configured; exported paths are recorded in the automation status JSON.
- `Config.export_reports` property (returns `list[dict]`, empty list default).
- **`sheets.only`** config list — when non-empty, only the named workbook tabs
  are written. This takes precedence over `sheets.skip` and supports focused
  workbooks such as patch-only, security-only, or mobile-only exports.
- **`sheets.skip`** config list — named workbook tabs can now be skipped during
  `generate` and `school-generate`, including CSV-backed sheets, custom EA tabs,
  and auxiliary tabs such as `Report Sources` and `Charts`. Sheet names are
  matched case-insensitively and unknown names emit a warning.
- **`automation.generate_html` / `generate_xlsx` / `generate_inventory_csv`**
  config flags — LaunchAgent automation can now produce timestamped HTML,
  xlsx, and inventory CSV artifacts per scheduled run, including `snapshot-only`.
- `launchagent-run` status JSON now records separate xlsx, HTML, and inventory
  CSV output paths when those artifacts are produced.
- `cmd_html()` now archives older timestamped HTML outputs using the same
  `output.archive_enabled` / `keep_latest_runs` retention rules as xlsx reports.

### Changed

- Tracked jamf-cli dependency updated to v1.11.0. No code changes required:
  the field-candidate and fallback logic already handles the v1.10.0 change
  where `pro mobile-devices list` switched to the detail endpoint with nested
  `general.*` JSON fields; the `MOBILE_INVENTORY_FIELD_CANDIDATES` dictionary
  already covers both flat and nested key shapes.
- `pro computers-inventory` remains the primary command namespace in v1.10.0;
  `computers` / `comp` are now registered as aliases pointing to it, so all
  existing calls to `pro computers-inventory patch` continue to work unchanged.
- New v1.11.0 subcommands `pro classic-account-users list` and
  `pro classic-account-groups list` are not yet used by this tool; flagged here
  for future consideration as a backup-coverage sheet.
- Tracked jamf-cli dependency updated to v1.12.0. No code changes required.
  Notable upstream changes in v1.12.0: `apply` now works for PATCH-only resources
  (vpp-locations, computers-inventory, adcs-settings, digi-cert-settings,
  mobile-device-groups-static-groups, patch-software-title-configurations,
  team-viewer-remote-administrations, venafis) — this tool does not use `apply`.
  The `--rename` flag was renamed to `--name` for `device-enrollment-instances`
  create/update/apply operations — this tool only uses `device-enrollment-instances list`
  and is unaffected. `config show`, `config list`, and `config validate` now accept
  `-o` for structured output (json, yaml, csv, table, plain) — additive, no impact.
- Tracked jamf-cli dependency updated to v1.13.0. No code changes required.
  Notable upstream changes in v1.13.0: `--installation-priority` added to package
  upload commands — this tool does not upload packages. `--custom-payload-file` and
  `--custom-payload-domain` added for classic macOS config profile create/update —
  this tool only uses `classic-macos-config-profiles list` and is unaffected.
  Help command examples now consistently include the `pro` prefix — cosmetic/docs
  change, no impact on CLI syntax or on the help-output parser used for command
  discovery. HTTP client internals (streaming multipart, shared transport) improved
  with no CLI surface change.

## [1.1.0] - 2026-04-16

### Added

- Added **Active Devices** sheet to the jamf-cli workbook showing total, active, and
  inactive device counts against the `thresholds.stale_device_days` window.
- Added adjusted compliance columns to **Patch Compliance**: Adjusted Up To Date,
  Adjusted Out Of Date, Adjusted Total, and Adjusted Completion %. These columns scale
  raw patch counts by the active-device ratio so stale/offline devices don't deflate
  reported compliance. If device-compliance data is unavailable the adjusted columns are
  silently omitted and raw columns remain unchanged.
- Added Jamf School reporting support for `jamf-cli school` data (jamf-cli 1.7+) and
  Jamf School device CSV exports.
- Added `school-generate`, `school-collect`, `school-scaffold`, and `school-check`
  commands.
- Added Jamf School workbook sheets for inventory, OS versions, device status, stale
  devices, overview, device groups, users, classes, apps, profiles, and locations.
- Added **Cleanup Analysis** section to the HTML report. Surfaces disabled policies,
  unscoped policies, unscoped macOS profiles, unused packages, and unused scripts — each
  in its own tab with a count badge. The section appears only when per-policy and
  per-profile detail JSON is cached on disk (populated by the `collect` step). If no
  detail cache exists, the section is omitted silently.
- Added **macOS Adoption Timeline** chart to the HTML report. Requires
  `html.track_history: true`; the chart appears once two or more point-in-time snapshots
  exist for the same instance.
- Added `scripts/demo.sh` as a supported offline demo runner that generates fixture-backed
  HTML, Jamf Pro workbook, mobile CSV workbook, and Jamf School workbook outputs without
  requiring a live tenant or local maintainer workspaces.

### Changed

- Extended the config and documentation surface to cover Jamf School mappings and
  workflows.
- Documented the committed fixture corpus as the supported no-credentials demo path for
  the community repo and replaced README workspace examples that implied local demo
  workspaces.

### Fixed

- Fixed a cache lookup bug in `_latest_cached_json` where `rglob` was matching JSON files
  inside per-ID detail subdirectories (e.g. `classic-policies/14/`) when querying the
  parent directory. Changed to non-recursive `glob` so list-level and detail-level caches
  are not confused.
- Fixed HTML report JavaScript being completely non-functional (dark mode, table sorting,
  search, CSV export all broken). The `_js()` method used a plain triple-quoted Python
  string, causing `\r` and `\n` to be emitted as literal CR/LF bytes inside JavaScript
  regex patterns and string literals, producing a parse error that silently broke the
  entire `<script>` block. Fixed by switching to a raw string (`r"""..."""`).

### Changed

- Removed the DevliegereM attribution link from the HTML report footer. Credit is
  retained in source-code comments. Public-facing documentation and the wiki continue
  to credit the original project.

## [1.0.0] - 2026-04-14

### Added

- Initial tagged community release of the single-file Jamf reporting tool.
- Config-driven Jamf Pro CSV reporting with scaffold, validation, collection, and report
  generation workflows.
- Optional `jamf-cli` integration for live snapshots and expanded workbook coverage.
- Release packaging automation for tagged GitHub releases.
