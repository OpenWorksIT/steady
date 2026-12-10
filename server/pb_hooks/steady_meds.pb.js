/// <reference path="../pb_data/types.d.ts" />
/*
 * Steady - medication reminders (lib/meds.js, docs/MEDICATION.md).
 *
 * For the clinician:
 *   GET  /api/steady/patients/{id}/medications          the patient's reminders, and how often taken
 *                                                       (their own clinician, or a colleague it's shared with)
 *   POST /api/steady/patients/{id}/medications          { name, dose, instructions, schedule, confirm }
 *   POST /api/steady/patients/{id}/medications/{med}    { action: update, ...the same } | { action: stop }
 *                                                       (their own clinician, while primary care is here)
 * For the patient:
 *   GET  /api/steady/me/medications                     today's times, and the medicines
 *   POST /api/steady/me/medications                     { medication, at, taken }: whether they took it
 *
 * Handlers are self-contained (PocketBase JSVM): each requires what it needs.
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

routerAdd("GET", "/api/steady/patients/{id}/medications", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.viewablePatient($app, e.auth.id, e.request.pathValue("id")).patient;
  return e.json(200, { medications: require(`${__hooks}/lib/meds.js`).clinicianView($app, p, s.nowMs()) });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/patients/{id}/medications", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  // while a clinician at another practice is primary, only they send things (lib/links.js)
  require(`${__hooks}/lib/links.js`).requireLocalPrimary($app, p);
  return e.json(200, require(`${__hooks}/lib/meds.js`).create($app, e, p, s.body(e), s.nowMs()));
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/patients/{id}/medications/{med}", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const M = require(`${__hooks}/lib/meds.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  require(`${__hooks}/lib/links.js`).requireLocalPrimary($app, p);
  const b = s.body(e);
  const med = e.request.pathValue("med");
  if (b.action === "stop") return e.json(200, M.stop($app, e, p, med, s.nowMs()));
  if (b.action === "update") return e.json(200, M.update($app, e, p, med, b, s.nowMs()));
  throw s.badRequest("Change the reminder, or stop it.");
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/me/medications", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  e.response.header().set("Cache-Control", "no-store");
  return e.json(200, require(`${__hooks}/lib/meds.js`).patientView($app, e.auth, s.nowMs()));
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/me/medications", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  const b = s.body(e);
  if (typeof b.taken !== "boolean") throw s.badRequest("Say whether you took it.");
  return e.json(200, require(`${__hooks}/lib/meds.js`).answer($app, e, e.auth, String(b.medication || ""), b.at, b.taken, s.nowMs()));
}, $apis.requireAuth());
