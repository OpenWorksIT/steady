# Sharing a patient between practices

Steady 1.4, with exports and moving in 1.5. A patient seen at more than one practice can let a
clinician at another practice see their Steady. Each practice keeps its own patients on its own server, and each clinician signs in
only at their own practice; the servers talk to each other directly when a patient says yes.
There is no central database, and OpenWorks' servers never see patient data
(the presentation "Why Steady stays decentralised" sets out why).

## In short

- **Found only by exact ID number.** A clinician picks a practice in Steady's network and types the
  patient's ID number. Steady answers found or not found. There is no list or search by name.
- **Nothing until the patient says yes,** on their own phone. They can stop it at any time
  (Settings > Who can see your Steady).
- **Read live, read only.** The other practice's clinician reads the patient's summary, check-ins,
  scores, RADR and watch data from the patient's own practice's server each time they look. Their
  server keeps only the request: the ID number's last four, and once the patient says yes, the
  patient's name and their id at home.
- **Exported into their own record (1.5).** Anyone who can see a patient can export them: a PDF
  report, a workbook or the AI note-taking PDF, locked with the patient's ID number as every
  export is, for the clinical record at their own practice. Without it the data is of no use to
  their record. The home practice's own notes stay at home.
- **Moving (1.5).** Another practice can ask to move the patient's Steady to its server; it moves
  when the patient's practice and the patient both say yes, and is removed at home only once a
  clinician there signs that the practice kept what it must.
- **One primary clinician.** Only the primary clinician sends questionnaires and exercises and sets
  the daily reminder; the patient never hears from two practices at once. It is the clinician who
  invited them until they agree to hand over to someone else, who has to ask. The patient's
  practice keeps their Steady either way.
- **Logged on both sides.** Every search, every look, every handover and every answer is in both
  practices' access logs.

## How it works

### Servers that know each other

OpenWorks' fleet view introduces the servers (`fleet network`, [FLEET.md](FLEET.md)). For each
pair of servers it makes a key, and tells each server its own id and, for every other server of the
same kind, its address and the key the two share: live practices with live practices, test
servers with test servers. The fleet view only introduces; it never calls another server's
patient routes, and no patient data passes through it.

A server calls another over HTTPS with a signed request (`server/pb_hooks/lib/network.js`):
HMAC-SHA256, with the key the two share, over who sends it, to whom, which route, when, a one-time
nonce and the payload. The receiving server checks the signature, that the request is addressed
to it, that it is no more than five minutes old and that the nonce hasn't been used. Anything
else gets a plain 404, as if the route wasn't there.

### Asking

On the patient list, the search button (A patient from another practice, shown only on a server in the network): choose the practice,
South African ID or passport, and type the number. The patient's own practice
(`lib/links.js`, `receiveRequest`) looks for an active patient with exactly that number.

- **Not found:** the clinician is told so; both servers log the search.
- **Found:** a request is kept for the patient (`peerlinks`, status `asked`). The patient gets a
  notification ("Dr X at Practice A asks to see your Steady"), with the usual push that says
  nothing; their clinician is told. Nothing about the patient goes back.
- **Limits:** 20 searches a day for each clinician (checked on both servers) and 200 a day from
  one practice. After a patient says no, the same clinician can ask again after a week.

### The patient's answer

The question is on the patient's home screen and in Settings > Who can see your Steady. Yes asks
them to confirm what the other clinician will see. No ends the request. Stop, at any time, ends
the clinician's access at once; if that clinician was primary, primary care goes back to the
patient's own practice. Settings shows that page only on a server in the network, or while someone
elsewhere still asks or sees (`network` in `/me/sharing`).

### What the other practice sees

Their clinician's list has a section, From other practices: each patient they asked for, with
where things stand, and once granted the same row as their own patients (check-ins, flags, the
14-day mood line). The patient's page has the overview, watch data and RADR tabs, read only,
each read live from the patient's practice (`/api/steady/peer/patient`), which logs it first and
shows nothing if it can't. Their practice's own notes about the patient, the name the clinician
there uses, the contact answer and phone details stay at home. Flags and RADR are marked as
reviewed only at home.

### Exports (1.5)

Everyone who can see a patient exports them, from the patient's page: their own clinician, a
colleague the patient is shared with at the same practice, and a clinician at another practice
the patient said yes to. Only the patient's own clinician adds the ID number; a colleague is told
to ask them. A clinician elsewhere exports through their own server, which asks the patient's
practice (`what: export`), and the file says it's their practice's export of a Steady kept at the
patient's practice. Every export is logged at both practices. Each clinician has their own "since
the last export" series for AI note-taking (`lib/heidi.js`): one clinician's file doesn't move
another's on. Once exported, the file is part of that practice's own clinical record (operator
agreement, clause 13).

### Primary care

- The patient's own clinician is primary to begin with.
- A clinician elsewhere asks to take over, with a message. While care is at home, the patient's
  clinician there answers, on the patient's page (Other practices). While another clinician
  elsewhere is primary, that clinician answers.
- The patient's clinician at home can ask for primary care back; the primary clinician answers.
- When the patient stops sharing with the primary clinician, or that clinician takes themselves
  off, primary care goes back home.
- When a practice leaves Steady's network, a master clinician at the patient's practice can take
  primary care back (nobody there can hand it back any more).

While someone elsewhere is primary, the clinician at home still sees everything, and can't send
things, set the reminder or remind the patient to reconnect their watch (the server refuses, and
says who to ask). The primary clinician elsewhere sends from the patient's practice's library;
the assignment is kept at home under the patient's clinician there, with who sent it.

### Moving a patient (1.5)

For when a patient's care moves to another practice, or their practice leaves Steady
(`lib/moves.js`). Every step is a notification in the app of whoever is next, and a row in both
practices' access logs.

1. **Asked.** A clinician at another practice who already sees the patient asks, on the patient's
   page, with a message for the practice.
2. **The practice agrees.** The patient's own clinician, or a master clinician, answers on the
   patient's page (Other practices). No ends it.
3. **The patient agrees,** on their home screen, after being told what moves and what the old
   practice keeps. No ends it.
4. **Copied.** At its next sync (within five minutes) the asking practice's server copies the
   patient's Steady: their profile and consents, ID number, reminder, RADR settings, check-ins,
   questionnaires and exercises with their answers (each by key: this practice's own instrument,
   or a switched-off copy, its licence to check, for reading the answers), and watch data, with
   their original dates. Not the old practice's notes, flag and RADR reviews, or access log. The
   patient becomes a patient of the clinician who asked. If the email or ID number is already used
   there, it waits, and that clinician is told why, once.
5. **The app follows.** The old server tells the patient's app where it went, with a one-time code
   (30 days). The app moves to the new server, the patient chooses a password there, and carries
   on. A patient who misses it gets a password from their new clinician, as for any reset.
   Everything else at the old server answers 410 for them.
6. **Signed and removed.** The old practice's clinician (or a master clinician) exports what
   belongs in its clinical record, then signs in the app that the practice has kept what the law
   requires; only then is the patient's Steady deleted from the old server. The signed statement
   (`patientmoves`) and the access log stay; master clinicians and the practice admin see the
   statements from the audit report.

Steady's data isn't a clinical record until a clinician exports it into one, so Steady keeps no
retention period of its own; the signature is the practice saying it has kept what it must. The
operator agreement (clause 14) says the same.

### What is logged

| Where | What |
|---|---|
| The patient's practice | Each search (found or not, by whom, never the number), each request, the patient's answer, each look (summary, activity, RADR, watch data, the list), each export, each thing the primary clinician sends or cancels, each handover; for a move, the request, both answers, the copy, and the signed release |
| The other practice | Each search and its outcome, each look, each export, each action, each time the list is opened; for a move, the request, the copy, and the patient's first sign-in |

### What a server keeps about patients elsewhere

`remotepatients`: the clinician, the practice, the request id, the ID number's kind and last
four, the status, and once granted the patient's own name and id at their practice, and what the
last sync showed (to turn changes into notifications). Every five minutes the server asks each
practice for its clinicians' requests and tells them what changed: a yes or no, a stop, primary
care moving, and for a primary clinician a new check-in or answer.

## Where it lives

- `server/pb_hooks/lib/network.js`: the network as the fleet view set it; signed calls and their checks
- `server/pb_hooks/lib/links.js`: both sides of a link, primary care, the patient's answer, exports
- `server/pb_hooks/lib/moves.js`: moving a patient's Steady; `lib/heidi.js`: each clinician's AI note-taking series
- `server/pb_hooks/steady_network.pb.js`: the routes, the sync and the nonce clean-up
- `server/pb_migrations/1763400000_steady_network.js`: `peerlinks`, `remotepatients`, `peernonces`,
  `users.primaryPeer` and `primaryLink`, `assignments.byName`
- `server/pb_migrations/1763500000_steady_moves.js`: `patientmoves`, `users.movedTo`, `movedFrom`,
  `moveCode`, `moveCodeUntil`
- `fleet/network.go`: `fleet network`
- `app/lib/services/sharing.dart`, `app/lib/ui/clinician/linked_patients.dart`,
  `app/lib/ui/patient/sharing.dart`, `app/lib/ui/patient/move_screens.dart`

## Limits, and what isn't built

- **The fleet view holds every pair's key.** Whoever controls it could sign requests as any server.
  It is protected as the fleet key is (vps1, SSH, two-step sign-in), and it never makes patient
  calls itself; a key is thrown away when a server leaves.
- **A server that's down** shows its patients as "can't reach just now"; nothing is cached.
- **Moving needs the patient's app from 1.5.** An older app (the store apps until they're rebuilt)
  doesn't follow the move: the patient signs in at the new practice with a password from their
  clinician there.
- **Two test servers are needed to try it for real** (test and test2 on vps1).

## Decided, and what's left for a lawyer

Decided by OpenWorks on 10 December 2026, and written into the operator agreement (version 1.2,
clause 14) and the privacy notice (privacy-6). Engineering notes, not legal advice.

1. **Prior authorisation (POPIA s57(1)(a)).** It applies to processing unique identifiers for a
   purpose other than the one they were collected for *and* to link with another responsible
   party's information: both together (the Regulator's guidance note joins them with "and"). The
   privacy notice now says, where the ID number is collected, that it locks exports and lets a
   clinician at another practice find the patient to ask them, so finding a patient by it is the
   purpose it was collected for. **For a lawyer:** confirm this reading.
2. **Consent.** The patient says yes in the app for each clinician, after being told what that
   clinician will see and that they can save a copy in their record; nothing is shown before. The
   practices that share do the sharing, for the patient's care and the monitoring of their health,
   as they already share health information with other practitioners (operator agreement 14.2).
3. **Children.** For the practice to decide, as for any patient it treats: practitioners know whom
   they treat and how (14.4). Steady doesn't prescribe it.
4. **Found or not found.** Acceptable as designed: an exact number only, limited, logged at both
   practices with where the search came from, and the patient told.
5. **Who is responsible.** The practice holding a patient's Steady stays responsible for it; a
   practice that sees, exports or acts on it is responsible for what it does (14.3). OpenWorks only
   connects servers and isn't a party to what practices agree (14.1, 14.9). **For a lawyer:**
   whether that's enough between practices, or they need terms of their own.
6. **Records.** Anyone who can see a patient can export them into their own record (1.5).
7. **Clinical responsibility.** The clinician with sending access, the primary clinician, is the
   patient's primary caregiver as far as Steady is concerned (14.5).
8. **Moving a patient.** Built in 1.5: another practice asks, the practice and the patient agree,
   and the old practice signs that it kept what it must before it's removed there (14.6, 14.7).

Sharing is switched on for a practice (`fleet network`) on OpenWorks' say-so, and not before its
master clinician has signed operator agreement 1.2.
