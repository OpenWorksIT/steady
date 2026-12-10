# Sharing a patient between practices

Steady 1.4. A patient seen at more than one practice can let a clinician at another practice see
their Steady. Each practice keeps its own patients on its own server, and each clinician signs in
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
  patient's name and their id at home. No notes, no exports.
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

### What is logged

| Where | What |
|---|---|
| The patient's practice | Each search (found or not, by whom, never the number), each request, the patient's answer, each look (summary, activity, RADR, watch data, the list), each thing the primary clinician sends or cancels, each handover |
| The other practice | Each search and its outcome, each look, each action, each time the list is opened |

### What a server keeps about patients elsewhere

`remotepatients`: the clinician, the practice, the request id, the ID number's kind and last
four, the status, and once granted the patient's own name and id at their practice, and what the
last sync showed (to turn changes into notifications). Every five minutes the server asks each
practice for its clinicians' requests and tells them what changed: a yes or no, a stop, primary
care moving, and for a primary clinician a new check-in or answer.

## Where it lives

- `server/pb_hooks/lib/network.js`: the network as the fleet view set it; signed calls and their checks
- `server/pb_hooks/lib/links.js`: both sides of a link, primary care, the patient's answer
- `server/pb_hooks/steady_network.pb.js`: the routes, the sync and the nonce clean-up
- `server/pb_migrations/1763400000_steady_network.js`: `peerlinks`, `remotepatients`, `peernonces`,
  `users.primaryPeer` and `primaryLink`, `assignments.byName`
- `fleet/network.go`: `fleet network`
- `app/lib/services/sharing.dart`, `app/lib/ui/clinician/linked_patients.dart`,
  `app/lib/ui/patient/sharing.dart`

## Limits, and what isn't built

- **The fleet view holds every pair's key.** Whoever controls it could sign requests as any server.
  It is protected as the fleet key is (vps1, SSH, two-step sign-in), and it never makes patient
  calls itself; a key is thrown away when a server leaves.
- **A server that's down** shows its patients as "can't reach just now"; nothing is cached.
- **Moving a patient to another practice's server** (for example when a practice leaves Steady) is
  not built. The patient's file says where they are registered, so it can be done by export and
  re-registration, with the patient's consent.
- **Two test servers are needed to try it for real** (test and test2 on vps1).

## For a lawyer to confirm

These go into the "Steady: for a lawyer to confirm" document. Engineering notes, not legal advice.

1. **Prior authorisation (POPIA s57(1)(a)).** Processing unique identifiers (an ID number) to link
   information with information held by another responsible party needs the Information
   Regulator's prior authorisation, unless a code of conduct covers it (s57(3)). Steady uses the ID
   number only to find the patient at one named practice, at the request of a clinician, and links
   nothing until the patient agrees. Does it still need authorisation before a practice switches it
   on, and if so, whose application (each practice's)?
2. **Consent.** Is the patient's yes in the app, with the wording it shows, enough for sharing
   health information with another practice (POPIA s11(1)(a) and s27(1)(a); National Health Act
   s14 and s16, access for treatment "with the authorisation of the user")? The consent statement
   and the privacy notice need a paragraph on sharing between practices: what wording?
3. **Children.** Can a patient aged 12 or more say yes themselves (Children's Act s129), or does
   POPIA s35 need a parent's or guardian's consent for this?
4. **Found or not found.** Telling a clinician that a patient with this exact ID number is at a
   practice discloses that they are a patient there. Is the answer acceptable as designed (exact
   number only, limited, logged at both practices, the patient told), or should "not found" and
   "found" look the same until the patient says yes?
5. **Who is responsible.** The patient's practice stays the responsible party for their Steady.
   Is the other practice a responsible party for what its clinician reads, and do the two practices
   need an agreement between them? Does the operator agreement need a clause for OpenWorks
   introducing servers to each other?
6. **Records.** A clinician elsewhere sees the data live and can't export it. Is that compatible
   with their duty to keep their own clinical records (HPCSA Booklet 9), and what may they keep
   after the patient stops sharing?
7. **Clinical responsibility.** While a clinician elsewhere is primary, results of what they send
   are kept at the patient's practice and flagged there too. Who is responsible for acting on a
   result (item 9 in particular), and how should that be said to both clinicians and the patient?
8. **Moving a patient.** If a practice leaves Steady, what is needed to move a patient's Steady to
   another practice's server (the patient's consent, the first practice's records obligations)?
