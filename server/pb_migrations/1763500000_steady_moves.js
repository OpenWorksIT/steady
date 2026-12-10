/// <reference path="../pb_data/types.d.ts" />
// Steady 1.5 - exports for everyone who can see a patient, and moving a patient's Steady to
// another practice's server (lib/moves.js, docs/SHARING.md).
//   patientmoves          on the patient's own server: each move another practice asked for,
//                         the practice's and the patient's answers, and the releasing
//                         clinician's signed statement. Kept after the patient's data is
//                         removed here (no relation to the patient, so nothing cascades).
//   users.movedTo         the practice a patient's Steady moved to (their app follows it)
//   users.movedFrom       on the new server: where a patient's Steady came from
//   users.moveCode        on the new server: the one-time code the patient's app signs in with
//   users.moveCodeUntil   (a hash, and until when; never in any API)
//   users.lastHeidiExport now one mark per clinician (lib/heidi.js), so it holds more
//   peerlinks, remotepatients: status "moved"; remotepatients.move, the move as the asking
//                         practice sees it
// SPDX-License-Identifier: AGPL-3.0-or-later

const MOVE_USER_FIELDS = ["movedTo", "movedFrom", "moveCode", "moveCodeUntil"];

migrate((app) => {
  app.save(new Collection({
    type: "base",
    name: "patientmoves",
    fields: [
      { name: "patientRef", type: "text", required: true, max: 40 },
      { name: "patientName", type: "text", max: 120 },
      { name: "peer", type: "text", required: true, max: 40 },
      { name: "peerName", type: "text", max: 120 },
      { name: "link", type: "text", required: true, max: 40 },
      { name: "requestedBy", type: "text", max: 250 },
      { name: "message", type: "text", max: 500 },
      { name: "status", type: "select", values: ["asked", "agreed", "ready", "copied", "declined", "released"], maxSelect: 1, required: true },
      { name: "practiceBy", type: "text", max: 120 },
      { name: "practiceAt", type: "date" },
      { name: "patientAt", type: "date" },
      { name: "copiedAt", type: "date" },
      { name: "newRef", type: "text", max: 40 },
      { name: "code", type: "text", max: 80, hidden: true },
      { name: "releaseBy", type: "text", max: 40 },
      { name: "releaseName", type: "text", max: 120 },
      { name: "releaseText", type: "text", max: 2000 },
      { name: "releaseAt", type: "date" },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true }
    ],
    indexes: ["CREATE INDEX `idx_patientmoves_patient` ON `patientmoves` (`patientRef`, `status`)"]
  }));

  const users = app.findCollectionByNameOrId("users");
  users.fields.add(new TextField({ name: "movedTo", max: 120 }));
  users.fields.add(new TextField({ name: "movedFrom", max: 120, hidden: true }));
  users.fields.add(new TextField({ name: "moveCode", max: 80, hidden: true }));
  users.fields.add(new DateField({ name: "moveCodeUntil", hidden: true }));
  users.fields.getByName("lastHeidiExport").maxSize = 20000;
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    MOVE_USER_FIELDS.forEach((f) => {
      if (rule.indexOf("@request.body." + f + ":isset") < 0) rule += " && @request.body." + f + ":isset = false";
    });
    users.updateRule = rule;
  }
  app.save(users);

  ["peerlinks", "remotepatients"].forEach((n) => {
    const c = app.findCollectionByNameOrId(n);
    c.fields.getByName("status").values = ["asked", "granted", "declined", "withdrawn", "left", "moved"];
    if (n === "remotepatients") c.fields.add(new JSONField({ name: "move", maxSize: 4000 }));
    app.save(c);
  });

  // a patient whose Steady moved checks in at the new practice, not here
  const checkins = app.findCollectionByNameOrId("checkins");
  if (checkins.createRule && String(checkins.createRule).indexOf("movedTo") < 0) {
    checkins.createRule = String(checkins.createRule) + " && @request.auth.movedTo = ''";
    app.save(checkins);
  }
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("patientmoves")); } catch (_) { /* gone */ }
  const users = app.findCollectionByNameOrId("users");
  MOVE_USER_FIELDS.forEach((f) => users.fields.removeByName(f));
  users.fields.getByName("lastHeidiExport").maxSize = 2000;
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    MOVE_USER_FIELDS.forEach((f) => { rule = rule.split(" && @request.body." + f + ":isset = false").join(""); });
    users.updateRule = rule;
  }
  app.save(users);
  ["peerlinks", "remotepatients"].forEach((n) => {
    const c = app.findCollectionByNameOrId(n);
    c.fields.getByName("status").values = ["asked", "granted", "declined", "withdrawn", "left"];
    if (n === "remotepatients") c.fields.removeByName("move");
    app.save(c);
  });
  const checkins = app.findCollectionByNameOrId("checkins");
  if (checkins.createRule) {
    checkins.createRule = String(checkins.createRule).split(" && @request.auth.movedTo = ''").join("");
    app.save(checkins);
  }
});
