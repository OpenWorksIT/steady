/// <reference path="../pb_data/types.d.ts" />
// Steady 1.4 - daily check-in reminders, off until the patient's clinician sets a time
// (lib/reminders.js):
//   users.reminderAt       "HH:MM" in the patient's own time zone; empty: off
//   users.reminderSetBy    who set it (the clinician's name), and users.reminderSetAt when
//   users.reminderSentDay  the patient's day (YYYY-MM-DD) the last reminder was done for
// Hidden, and set only through /api/steady/patients/{id}/reminder.
// SPDX-License-Identifier: AGPL-3.0-or-later

const REMINDER_FIELDS = ["reminderAt", "reminderSetBy", "reminderSetAt", "reminderSentDay"];

migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  users.fields.add(new TextField({ name: "reminderAt", max: 5, hidden: true }));
  users.fields.add(new TextField({ name: "reminderSetBy", max: 120, hidden: true }));
  users.fields.add(new DateField({ name: "reminderSetAt", hidden: true }));
  users.fields.add(new TextField({ name: "reminderSentDay", max: 10, hidden: true }));
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    REMINDER_FIELDS.forEach((f) => {
      if (rule.indexOf("@request.body." + f + ":isset") < 0) rule += " && @request.body." + f + ":isset = false";
    });
    users.updateRule = rule;
  }
  app.save(users);
}, (app) => {
  const users = app.findCollectionByNameOrId("users");
  REMINDER_FIELDS.forEach((f) => users.fields.removeByName(f));
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    REMINDER_FIELDS.forEach((f) => { rule = rule.split(" && @request.body." + f + ":isset = false").join(""); });
    users.updateRule = rule;
  }
  app.save(users);
});
