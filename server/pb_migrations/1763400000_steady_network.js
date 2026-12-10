/// <reference path="../pb_data/types.d.ts" />
// Steady 1.4 - sharing a patient between practices, server to server (lib/network.js, lib/links.js,
// docs/SHARING.md). No patient data is kept anywhere new: a practice that a patient lets see their
// Steady reads it live from the patient's own server, which keeps the access log of every look.
//   settings "network"   what the fleet view sets: this server's id, and the other practices'
//                        servers with the key each pair shares (no API rules: the server only)
//   peerlinks            on the patient's own server: each other practice's clinician who asked
//                        to see a patient, the patient's answer, and handover requests
//   remotepatients       on the other practice's server: the patients its clinicians asked to
//                        see elsewhere (the ID's last four, and once the patient says yes, their
//                        name and id there), nothing else
//   peernonces           each signed request's nonce, kept an hour, so none can be replayed
//   users.primaryPeer    the practice whose clinician is the patient's primary clinician, when it
//   users.primaryLink    isn't this one (and that clinician's link); empty: the patient's own
//                        clinician here
//   assignments.byName   who sent it, when that was a primary clinician at another practice
// SPDX-License-Identifier: AGPL-3.0-or-later

const NET_USER_FIELDS = ["primaryPeer", "primaryLink"];

migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  app.save(new Collection({
    type: "base",
    name: "peerlinks",
    listRule: null, viewRule: null, createRule: null, updateRule: null, deleteRule: null,
    fields: [
      { name: "patient", type: "relation", collectionId: users.id, maxSelect: 1, required: true, cascadeDelete: true },
      { name: "peer", type: "text", required: true, max: 40 },
      { name: "requestId", type: "text", required: true, max: 40 },
      { name: "remoteClinician", type: "text", required: true, max: 40 },
      { name: "remoteName", type: "text", max: 120 },
      { name: "remotePractice", type: "text", max: 120 },
      { name: "status", type: "select", values: ["asked", "granted", "declined", "withdrawn", "left"], maxSelect: 1, required: true },
      { name: "decidedAt", type: "date" },
      // a request to become (or give back) primary: { by: "peer" | "home", name, practice, message, at }
      { name: "handover", type: "json", maxSize: 4000 },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true }
    ],
    indexes: [
      "CREATE UNIQUE INDEX `idx_peerlinks_request` ON `peerlinks` (`peer`, `requestId`)",
      "CREATE INDEX `idx_peerlinks_patient` ON `peerlinks` (`patient`, `status`)"
    ]
  }));
  app.save(new Collection({
    type: "base",
    name: "remotepatients",
    listRule: null, viewRule: null, createRule: null, updateRule: null, deleteRule: null,
    fields: [
      { name: "clinician", type: "relation", collectionId: users.id, maxSelect: 1, required: true, cascadeDelete: true },
      { name: "peer", type: "text", required: true, max: 40 },
      { name: "requestId", type: "text", required: true, max: 40 },
      { name: "idKind", type: "select", values: ["sa", "passport"], maxSelect: 1 },
      { name: "ending", type: "text", max: 4 },
      { name: "status", type: "select", values: ["asked", "granted", "declined", "withdrawn", "left"], maxSelect: 1, required: true },
      { name: "name", type: "text", max: 120 },
      { name: "homeRef", type: "text", max: 40 },
      // what the last sync saw, so only what's new becomes a notification
      { name: "seen", type: "json", maxSize: 4000 },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true }
    ],
    indexes: [
      "CREATE UNIQUE INDEX `idx_remotepatients_request` ON `remotepatients` (`peer`, `requestId`)",
      "CREATE INDEX `idx_remotepatients_clinician` ON `remotepatients` (`clinician`, `status`)"
    ]
  }));
  app.save(new Collection({
    type: "base",
    name: "peernonces",
    listRule: null, viewRule: null, createRule: null, updateRule: null, deleteRule: null,
    fields: [
      { name: "nonce", type: "text", required: true, max: 120 },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false }
    ],
    indexes: ["CREATE UNIQUE INDEX `idx_peernonces_nonce` ON `peernonces` (`nonce`)"]
  }));
  users.fields.add(new TextField({ name: "primaryPeer", max: 40, hidden: true }));
  users.fields.add(new TextField({ name: "primaryLink", max: 40, hidden: true }));
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    NET_USER_FIELDS.forEach((f) => {
      if (rule.indexOf("@request.body." + f + ":isset") < 0) rule += " && @request.body." + f + ":isset = false";
    });
    users.updateRule = rule;
  }
  app.save(users);
  const asg = app.findCollectionByNameOrId("assignments");
  asg.fields.add(new TextField({ name: "byName", max: 200 }));
  app.save(asg);
}, (app) => {
  ["peerlinks", "remotepatients", "peernonces"].forEach((n) => { try { app.delete(app.findCollectionByNameOrId(n)); } catch (_) { /* gone */ } });
  const users = app.findCollectionByNameOrId("users");
  NET_USER_FIELDS.forEach((f) => users.fields.removeByName(f));
  let rule = users.updateRule === null || users.updateRule === undefined ? null : String(users.updateRule);
  if (rule !== null) {
    NET_USER_FIELDS.forEach((f) => { rule = rule.split(" && @request.body." + f + ":isset = false").join(""); });
    users.updateRule = rule;
  }
  app.save(users);
  const asg = app.findCollectionByNameOrId("assignments");
  asg.fields.removeByName("byName");
  app.save(asg);
});
