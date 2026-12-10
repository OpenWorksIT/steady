# Steady's versions

One number for the whole of Steady: the practice servers, the web app, the Android app on the
servers, and the store apps. It is set in `VERSION` at the top of the repository.

- **A large update adds .1**: 1.0.5 becomes **1.1.0**.
- **A small update adds .0.1**: 1.0.5 becomes **1.0.6**.
- **1.0.0** is the version VR Clinical Psychology's own server (vps2) started on, 30 October 2026.
  Everything before it was the beta, and counts as **0.9 and earlier**.

What people see:

| Where | Shows |
|---|---|
| A signed release, on a practice's server | `1.0.5` |
| Work on its way to a release (the test server, vps1) | `1.1.0 test 23`: heading for 1.1.0, 23 changes after the last release |
| The app (Settings, Server and updates) | its own version, the server's, the newest release, what's in testing, and the store apps |
| The fleet view | each server's version; a server from before versions shows its release's number when it runs the latest one |

`deploy/version.sh` works out the version of any commit the same way everywhere (CI, the
servers, the security check).

## Making a release

1. In a pull request into working: set `VERSION`, and the same number in `app/pubspec.yaml`
   (`version: 1.1.0+110`; the part after `+` doesn't matter, CI sets it). CI refuses the pull
   request if the two differ.
2. It goes through test (vps1) to main as usual.
3. On your own computer, once the "Test builds" run for main has finished: `deploy/release.sh`.
   It signs `v1.1.0` only if `VERSION` on main says 1.1.0, the number is higher than every
   release so far, and CI's web build of that commit is marked 1.1.0.
4. **Tell Steady Community, every release.** The release's row goes in the table in
   `community/topics/announcements/02-release-notes.md` (with its date, in the release's pull
   request, like the row here), in words for clinicians. Once it's signed and vps1 runs it,
   `sudo community/run-setup.sh --update-topics` there puts the table up, and Tiaan posts a reply
   in "Steady release notes" (Announcements) with the outline that topic gives. A large update
   (.1) also gets a "What's new" post in Announcements, as 1.1 did, and 1.2 and 1.3 together.
   `deploy/release.sh` says so when it has published.

## The store apps

`app/stores.json` says which version each store has, and since when. Change it by hand when a
store approves a new version (`status`: `in review`, `live`, or `testing` for TestFlight). The
servers read it from main and show it under Settings > Server and updates, so it is there for
OpenWorks to keep track; it changes nothing else. Store builds take their version from
`VERSION` (Actions > Store builds, and iOS builds).

## So far

| Version | Date | What |
|---|---|---|
| 0.9 and earlier | 14 to 29 Oct 2026 | The beta: the first build, then the beta on a laptop test server, then on vps1 |
| 1.0.0 | 30 Oct 2026 | VR's own server (vps2). The 1.0 security audit and penetration tests, signed releases, the access log, exports for AI note-taking |
| 1.0.2 | 30 Oct 2026 | Patients can ask to delete their account in the app; the source code link and credits (1.0.1 was never released on its own) |
| 1.0.4 | 3 Nov 2026 | Fixes from the November security review; patients agree again when the consent statement changes; the fleet view (1.0.3 was never released on its own) |
| 1.0.5 | 3 Nov 2026 | Server updates from the app fixed; branches main, test and working; Caddy pinned; the dependency check |
| 1.1.0 | 5 Nov 2026 | The operator agreement, Android notifications through Google, live security and privacy checks in the fleet view, the Community tab, version numbers, Settings as a page |
| 1.1.1 | 6 Nov 2026 | Changing your own email address; the fleet view flags a server whose security check isn't running, and which code OpenWorks' own services run (the sign-in bridge against the fleet view's release); OpenWorks opens the community only from its own server, and reads The science |
| 1.2.0 | 7 Nov 2026 | The fleet view's admin and dev sign-ins, with server changes over SSH only; password resets from the fleet (the practice emails a code); the community run from the fleet view (the master clinician adds people, OpenWorks approves); patients check in and answer without signal |
| 1.2.2 | 7 Nov 2026 | Servers the fleet view switched the community on for read that setting again, so the Community tab is back; a practice with nobody approved stays off the sign-in bridge's list instead of the bridge refusing every practice the fleet view runs; the fleet view says when a server still reports the community off (1.2.1 was never released on its own) |
| 1.2.3 | 12 Nov 2026 | Says on the sign-in screen and in Settings that Steady is not a medical device and doesn't diagnose, treat, cure or prevent any condition, as Google Play asks of health apps; the watch screen says Steady measures nothing itself |
| 1.2.4 | 16 Nov 2026 | Patients see the watch data they shared, the same daily charts their clinician sees (tap the watch card on the home screen, or Settings > See your watch data); Health Connect's "why does Steady need this" opens a page saying what each data type is for, where it shows and how it helps, with the privacy notice (Google Play's Health Connect review) |
| 1.2.5 | 18 Nov 2026 | Steady is on Google Play and the App Store (1.2.4, live since 18 Nov 2026): invite QR codes send Android phones to Google Play and iPhones to the App Store; practice servers no longer offer the Android download, and its old address says Steady is on Google Play, so copies installed from a server are sent there. Only the test server keeps its own build and a TestFlight link |
| 1.2.6 | 18 Nov 2026 | One address, one practice in the community: the fleet view won't approve an address another practice already approved, and an address on two lists comes off them while everyone else carries on (before, the sign-in bridge set aside every practice the fleet view runs); Caddy on practice servers runs as a user of its own instead of root; the security check shows how the provider protects the disk at rest, from `STEADY_DISK_AT_REST` in `.env`, instead of warning about LUKS |
| 1.2.7 | 19 Nov 2026 | The front door: every service counts what it turned away (probes, the closed dashboard, failed sign-ins, rate limits, refusals), and the fleet view shows it all on a Front door page, flagging jumps; tripwires, decoys of each server's own that nobody at the practice touches, shown in red and emailed to OpenWorks when touched (docs/FRONTDOOR.md); Caddy really closes the dashboard and superuser sign-in (before, only PocketBase did); `robots.txt` keeps search engines off practice servers; Caddy 2.11.8 (security fixes) and Alpine 3.24.4 under the server |
| 1.2.8 | 20 Nov 2026 | Tripwire touches can be looked into and marked on the fleet view: each has a page with what happened (where the decoy was found, the request in full, the answer, the account kind), what it suggests, where it came from, and what else that address did on the server (from its request log, accounts only counted); mark it as a test, a scanner or real and dealt with, with a note, and it stops counting as red. The fleet view keeps its own copy of every touch. A touch is written to the database at once (before, a restart within the minute could lose it). The front door counts failed sign-ins, rate limits and refusals again (in 1.2.7 they always read 0 on a real server). The security check no longer warns about the tripwires file on a server where it is right (it read the server's group by name, which the host doesn't have) |
| 1.3.0 | 26 Nov 2026 | From Kempie van Rooyen's review. **RADR**: a clinician can start a patient's baseline again from a chosen day (Patient settings), for someone who joined at a bad time in their life: from then on each day is compared only with data from that day on, days before keep their rating, and it shows with who and why wherever RADR does, exports included. **Contact consent**: a tick box right above the agree button, ticked to start with, asks whether the practice may contact the patient about what they share in Steady; patients who joined earlier are asked once, change it in Settings, and their clinician and the practice admin see the answer (a "no" shows under the patient's name in the patient list). **Daily words**: reworded so none predicts how someone will feel, breathing and body prompts offered as a choice with an alternative, and patients can hide a line or switch the words off. **Mental healthcare, not only psychologists**: the app, server, forum and docs say clinician (the consent statement too, so patients agree to it again once, on the same screen as the contact question; the privacy notice is privacy-5). **Operator agreement 1.1**: OpenWorks' street address taken out (email and phone stay), and the same wording; master clinicians sign it again when they next open Steady. **Fleet view**: a sign-in lasts up to 7 days, through a computer asleep, a browser restart or an update of the fleet view (24 hours without the browser asking ends it); a changed password or authenticator signs that person out at once. App updates: pocketbase 0.26.0, flutter_zxing 3.1.1 |
| 1.3.1 | 26 Nov 2026 | From Kempie van Rooyen's substance use measurement paper. **Questionnaires**: the AUDIT (WHO, public domain, with its skips and zones), the AWARE (25 items, relapse warning signs, public domain) and two single questions on drug use and heavy drinking in the past 7 days (Steady's wording), built in and cleared. The DAST-10, PACS, BSCQ and 3-item Craving Scale wait for their copyright holders. **Repeats**: fortnightly, monthly and quarterly as well as daily and weekly. **Patient list**: the line for patients who asked not to be contacted reaches phones. **Forum**: tables in posts line up |
| 1.3.2 | 27 Nov 2026 | **Community**: Tiaan van der Merwe, who builds Steady, is a member of the whole forum by name: the bridge's new `developer` list puts his OpenWorks support sign-in in a `developer` group that sees every area clinicians see (never a practice's private category). On the test server (the one marked `support`) his address may be its master clinician, so one account tests Steady and talks in the forum, still as himself. Other OpenWorks accounts still see four areas. With `--update-topics`, `setup.py` now also brings the welcome post and the categories' descriptions up to date. **accounts.sh**: `rename`, `set-email` and `remove-support` (an OpenWorks support account stopped for good, its record kept for the access log). The apps are as in 1.3.1 |
| 1.3.3 | 27 Nov 2026 | **Community**: with Tiaan's address on the bridge's `developer` list, the test server (the one marked `support`, where he is the master clinician) refused to open the forum: the bridge set his address aside as on two lists, which left the server with nobody and took it off the bridge's list. His address on that server's list now counts as one list, since from there he comes in only as himself (on any other practice's list it is still a clash), and that server stays on the bridge's list with nobody approved there, in the fleet view's file too. `signin check` names the developer. |
| 1.3.4 | 1 Dec 2026 | **Community**: papers are written as wikis. "Publishing a paper" (Research and studies) now says how: the whole paper in the topic's first post, made a wiki, so its authors edit one text and the forum keeps every version (each with who changed what, which a wiki's readers can see, unlike other posts' earlier versions); one reviewer, one reply, quoting the sentences they mean; tables in Markdown and references as footnotes, so the same text becomes its page on steadyapp.co.za. Clinicians may make their own post a wiki (`self_wiki_allowed_groups`; Discourse's default is trust level 3). It no longer says to attach the PDF or Word file, which the forum doesn't accept. |
| 1.4.0 | 10 Dec 2026 | **Daily check-in reminders**: off until a patient's clinician sets a time (Patient settings), in the patient's own time zone; once a day, only if they haven't checked in yet, a push that says "New notification" and nothing else; none for archived or stopped patients; Patient settings shows how many of the last 14 days they checked in on. **ID numbers**: a patient's clinician adds their South African ID number (checked: date of birth and check digit) or a passport or other number; one number, one patient on a server; the access log says it was added or changed, never what it is. **Locked exports**: none without the ID number; a patient's PDF report and workbook open only with it (AES-256), everyone's workbook with a password the clinician chooses (patients without a number are left out, by name), and the AI note-taking PDF needs it on file but isn't locked; file names carry initials. A copy of the app older than 1.4 can't lock a file, so it gets no export (the web app, which comes with the server, can). **Sharing a patient between practices** ([SHARING.md](SHARING.md)): server to server, by exact ID number, only once the patient says yes in the app; read only, one primary clinician at a time who alone sends things, handover on request; both servers log every look. Off on every server until OpenWorks connects it (`fleet network`), which waits on the points for a lawyer; the patient list's button and the patient's Settings page for it show only on a server in the network. **Audit report**: one row for a look at several patients, and the report folded by day with the patients in each row. **Community**: papers stay inside the community. The store apps need a 1.4 build for the patient's side, ID numbers and exports on phones |
