# Times of day, custom schedules and medication reminders

Steady 1.5. When something reaches a patient: a questionnaire or exercise at a time of day or on a
schedule of its own, and medication reminders with the clinician's own dose and instructions.

The patient-facing wording (the medication card, the note under it, the privacy notice) is
clinical information: VR Clinical Psychology signs it off before it goes to a practice.

## Schedules

One shape for both (`server/pb_hooks/lib/schedule.js`, `app/lib/schedule.dart`), in the
patient's own time zone (`users.tzOffset`):

```json
{ "times": ["08:00", "21:00"], "every": 2, "unit": "week", "days": [1, 4], "start": "2026-12-10", "end": "" }
```

- `times`: one to eight times of day.
- `every` and `unit`: every N days (1 to 365), weeks (1 to 52) or months (1 to 12); or `once`.
- `days`: for weeks, ISO weekdays (1 Monday to 7 Sunday); none means the start's weekday.
- `start` and `end`: the first day, and an optional last one. Monthly on the 31st falls back to a
  month's last day.

In words, as exports and the access log say it: "every 2 weeks on Monday and Thursday at 08:00".

### Questionnaires and exercises

On the Send screen, under How often, and when: the presets (Once, Daily, Weekly, Fortnightly,
Monthly, Quarterly) take an optional time, and Custom… sets anything else.

- **No time** works as before 1.5: there as soon as it's sent; a repeat comes back from the start of
  the next day, week or month after the patient answers, with the 07:00 morning nudge.
- **With a time** it's there at that time, and the patient's phone gets the usual push then (the
  minute cron, `steady_reminders`; a server that was down catches up within two hours). Once a
  patient answers, the next one is the schedule's next time after their answer. A single one whose
  time has passed is there at once.
- A waiting one's timing can be changed (Change when it reaches them, on its page): a schedule, or
  none for "now".
- `assignments.schedule` and `notifiedAt`; `repeat` is the preset's name, or `custom`.

## Medication reminders

On the Send screen, Medication reminder: the medicine, the dose, instructions (all as the
clinician writes them; the patient sees exactly that), when (a schedule; a time is a must), and
**Ask them to confirm they took it**, off unless the clinician turns it on.

- **At each time** the patient's phone gets the usual empty push ("Steady: New notification"), and
  the app's home screen shows *Your medication today*: each time, each medicine, dose and
  instructions. A note says to follow the label on the medicine and ask a pharmacist or doctor if
  anything differs.
- **If asked to confirm**, each time has Taken and Not taken. They can answer from an hour before
  (then no reminder comes for it) until a day after; a mistap can be undone in that window. An
  unanswered one reads "No answer". Every answer is in the access log.
- **The clinician** sees, on the patient's page, each medicine with its wording and times, and
  when confirmations are asked, "Taken 12 of 14 times in 14 days · 1 not taken · 1 no answer".
  Their own clinician adds, changes and stops reminders; a colleague the patient is shared with
  reads them. A change starts from the next time (nothing is sent for a time already past).
- **Exports** carry them: a section in the PDF report and the AI note-taking file, and a Medication
  sheet in the workbook with each reminder and answer.
- **Moving** a patient's Steady (SHARING.md) takes them along, with their history; reminders start
  again from the move.
- Steady reminds; it doesn't check doses, interactions or prescriptions, and doesn't decide
  anything clinical. Each time is a separate reminder: for a tablet in the morning with food and
  another at night, add both times, or one reminder per medicine.

### Later: from the practice's own system

When Sorted runs alongside Steady, a script written there for a patient on Steady can fill these in
(`source: "sorted"`), in the same shape as a clinician's:

```json
{ "name": "Epilim CR", "dose": "500 mg, 1 tablet", "instructions": "With breakfast. Swallow whole.",
  "schedule": { "times": ["08:00"], "every": 1, "unit": "day", "days": [], "start": "2026-12-10", "end": "2027-03-10" },
  "confirm": true }
```

How Sorted is allowed to write them (which server, signed how, for which patients) is for when it's
built; nothing accepts them from outside Steady yet.

## Files

- `server/pb_hooks/lib/schedule.js`: schedules (pure; `server/tests/schedule.test.js`)
- `server/pb_hooks/lib/meds.js`: timed delivery, medication reminders, answers, exports, moving
- `server/pb_hooks/steady_meds.pb.js`: the routes; the minute cron is in `steady.pb.js`
- `server/pb_migrations/1763600000_steady_schedules.js`: `assignments.schedule`, `notifiedAt`,
  `medications`, `medlog`
- `app/lib/schedule.dart`, `app/lib/services/meds.dart`, `app/lib/ui/clinician/schedule_editor.dart`,
  `app/lib/ui/clinician/medication_screen.dart`, `app/lib/ui/patient/medication.dart`
