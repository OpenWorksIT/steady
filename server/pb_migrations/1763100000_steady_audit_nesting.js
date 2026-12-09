/// <reference path="../pb_data/types.d.ts" />
// Steady 1.4 - the audit log nests: a look at several patients at once (the patient list, a list
// of notifications, an export of everyone) is one row with the patients in it, instead of a row
// per patient.
//   auditlog.patients   the patients' ids, space-separated (up to 5000 a row; more make more rows)
// A patient's access request still finds these rows: the audit routes search this list too.
// SPDX-License-Identifier: AGPL-3.0-or-later

migrate((app) => {
  const audit = app.findCollectionByNameOrId("auditlog");
  audit.fields.add(new TextField({ name: "patients", max: 100000 }));
  app.save(audit);
}, (app) => {
  const audit = app.findCollectionByNameOrId("auditlog");
  audit.fields.removeByName("patients");
  app.save(audit);
});
