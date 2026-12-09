/// <reference path="../pb_data/types.d.ts" />
// Steady 1.4 - a patient's ID number, added by their clinician (lib/ids.js):
//   users.idNumber     a South African ID number (checked) or a passport or other ID number
//   users.idKind       "sa" or "passport"
//   users.idNumberAt   when it was added or last changed
// Every export needs it: PDF reports and workbooks open only with it. Hidden (never sent by the
// REST API, not even to the patient), and set only through /api/steady/patients/{id}/id-number.
// SPDX-License-Identifier: AGPL-3.0-or-later

const ID_FIELDS = ["idNumber", "idKind", "idNumberAt"];

migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  users.fields.add(new TextField({ name: "idNumber", max: 20, hidden: true }));
  users.fields.add(new SelectField({ name: "idKind", maxSelect: 1, values: ["sa", "passport"], hidden: true }));
  users.fields.add(new DateField({ name: "idNumberAt", hidden: true }));
  users.indexes = (users.indexes || []).concat(["CREATE INDEX `idx_users_idnumber` ON `users` (`idNumber`)"]);
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    ID_FIELDS.forEach((f) => {
      if (rule.indexOf("@request.body." + f + ":isset") < 0) rule += " && @request.body." + f + ":isset = false";
    });
    users.updateRule = rule;
  }
  app.save(users);
}, (app) => {
  const users = app.findCollectionByNameOrId("users");
  users.indexes = (users.indexes || []).filter((i) => i.indexOf("idx_users_idnumber") < 0);
  ID_FIELDS.forEach((f) => users.fields.removeByName(f));
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    ID_FIELDS.forEach((f) => { rule = rule.split(" && @request.body." + f + ":isset = false").join(""); });
    users.updateRule = rule;
  }
  app.save(users);
});
