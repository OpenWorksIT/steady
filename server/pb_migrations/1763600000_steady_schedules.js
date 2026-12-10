/// <reference path="../pb_data/types.d.ts" />
// Steady 1.5 - when things reach a patient (lib/schedule.js), and medication reminders
// (lib/meds.js, docs/MEDICATION.md).
//   assignments.schedule    a time of day, or a custom frequency, for a questionnaire or exercise
//   assignments.notifiedAt  when the patient was told it's there (at its time)
//   assignments.repeat      gains "custom" (a schedule that isn't one of the presets)
//   medications             a medicine the patient's clinician reminds them about: name, dose,
//                           instructions, schedule, and whether to ask them to confirm
//   medlog                  each reminder, and the patient's answer (taken, or not)
// Neither medications nor medlog is open through the REST API: /api/steady routes only.
// SPDX-License-Identifier: AGPL-3.0-or-later

const STEADY_REPEATS_15 = ["once", "daily", "weekly", "fortnightly", "monthly", "quarterly", "custom"];

migrate((app) => {
  const asg = app.findCollectionByNameOrId("assignments");
  asg.fields.add(new JSONField({ name: "schedule", maxSize: 2000 }));
  asg.fields.add(new DateField({ name: "notifiedAt" }));
  asg.fields.getByName("repeat").values = STEADY_REPEATS_15;
  app.save(asg);

  const users = app.findCollectionByNameOrId("users");
  const meds = new Collection({
    type: "base",
    name: "medications",
    fields: [
      { name: "patient", type: "relation", collectionId: users.id, maxSelect: 1, required: true, cascadeDelete: true },
      { name: "clinician", type: "relation", collectionId: users.id, maxSelect: 1 },
      { name: "byName", type: "text", max: 200 },
      { name: "name", type: "text", required: true, max: 120 },
      { name: "dose", type: "text", max: 120 },
      { name: "instructions", type: "text", max: 500 },
      { name: "schedule", type: "json", required: true, maxSize: 2000 },
      { name: "confirm", type: "bool" },
      { name: "status", type: "select", values: ["active", "stopped"], maxSelect: 1, required: true },
      // reminders count from here: one set (or changed) at 10:00 for 09:00 starts tomorrow
      { name: "activeFrom", type: "date" },
      { name: "stoppedAt", type: "date" },
      { name: "stoppedBy", type: "text", max: 200 },
      // who wrote it: a clinician in Steady, or later a script from the practice's system
      { name: "source", type: "text", max: 40 },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true }
    ],
    indexes: ["CREATE INDEX `idx_medications_patient` ON `medications` (`patient`, `status`)"]
  });
  app.save(meds);

  app.save(new Collection({
    type: "base",
    name: "medlog",
    fields: [
      { name: "medication", type: "relation", collectionId: meds.id, maxSelect: 1, required: true, cascadeDelete: true },
      { name: "patient", type: "relation", collectionId: users.id, maxSelect: 1, required: true, cascadeDelete: true },
      { name: "slot", type: "date", required: true },
      // reminded: no confirmation asked; due: asked, no answer yet; taken / not-taken: the answer
      { name: "status", type: "select", values: ["reminded", "due", "taken", "not-taken"], maxSelect: 1, required: true },
      { name: "answeredAt", type: "date" },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true }
    ],
    indexes: [
      "CREATE UNIQUE INDEX `idx_medlog_slot` ON `medlog` (`medication`, `slot`)",
      "CREATE INDEX `idx_medlog_patient` ON `medlog` (`patient`, `slot`)"
    ]
  }));
}, (app) => {
  ["medlog", "medications"].forEach((n) => {
    try { app.delete(app.findCollectionByNameOrId(n)); } catch (_) { /* gone */ }
  });
  const asg = app.findCollectionByNameOrId("assignments");
  asg.fields.removeByName("schedule");
  asg.fields.removeByName("notifiedAt");
  asg.fields.getByName("repeat").values = ["once", "daily", "weekly", "fortnightly", "monthly", "quarterly"];
  app.save(asg);
});
