/// <reference path="../pb_data/types.d.ts" />
// Steady - the clinician looking after each patient: short notes, flags marked as
// reviewed, archiving, "stable, ease off", and RADR measures switched off (or its baseline
// started again) for one patient.
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Same rules as steady.pb.js: require() inside handlers, ES2015 only. Notes and settings are
// the clinician's own: never shown to the patient. Colleagues a patient is shared with can
// read notes; only the patient's own clinician changes anything.

/* ---------- notes ---------- */

routerAdd("GET", "/api/steady/patients/{id}/notes", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const v = s.viewablePatient($app, e.auth.id, e.request.pathValue("id"));
  const p = v.patient;
  const notes = $app.findRecordsByFilter("notes", "patient = {:p}", "-created", 500, 0, { p: p.id }).map((n) => ({
    id: n.id, text: n.getString("text"), by: n.getString("authorName"), at: s.toMs(n, "created")
  }));
  s.audit($app, e, "patient.notes", "user:" + p.id + (v.own ? "" : " shared"), p.id, true);
  return e.json(200, { notes: notes });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/patients/{id}/notes", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const c = require(`${__hooks}/lib/care.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const n = c.addNote($app, p, e.auth, s.body(e).text);
  s.audit($app, e, "patient.note.add", "note:" + n.id, p.id);
  return e.json(200, { id: n.id, text: n.getString("text"), by: n.getString("authorName"), at: s.toMs(n, "created") });
}, $apis.requireAuth());

/* ---------- the patient's ID number (lib/ids.js) ---------- */

// What the clinician's screens show of it: the kind and the last four characters, or null.
routerAdd("GET", "/api/steady/patients/{id}/id-number", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  // (a colleague the patient is shared with sees whether it's there, to export; only the own
  // clinician adds or changes it)
  const seen = s.viewablePatient($app, e.auth.id, e.request.pathValue("id"));
  return e.json(200, { idNumber: require(`${__hooks}/lib/ids.js`).brief(seen.patient), at: s.toMs(seen.patient, "idNumberAt"), own: seen.own });
}, $apis.requireAuth());

// body: { kind: "sa" | "passport", number }. Only the patient's own clinician. The number never
// goes in the access log, only that it was added or changed.
routerAdd("POST", "/api/steady/patients/{id}/id-number", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const ids = require(`${__hooks}/lib/ids.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const b = s.body(e);
  const c = ids.check(b.kind, b.number);
  if (!c.ok) throw s.badRequest(c.error);
  let twin = null;
  try {
    twin = $app.findFirstRecordByFilter("users", "role = 'patient' && idNumber = {:v} && idKind = {:k} && id != {:p}", { v: c.value, k: c.kind, p: p.id });
  } catch (_) { twin = null; }
  // (which patient isn't said: they may be a colleague's)
  if (twin) throw new ApiError(409, "Another patient on this server already has that ID number. Check it, or ask your master clinician whether they're the same person.");
  const had = p.getString("idNumber");
  p.set("idNumber", c.value);
  p.set("idKind", c.kind);
  p.set("idNumberAt", new DateTime());
  $app.unsafeWithoutHooks().save(p);
  s.audit($app, e, "patient.id-number", (had ? "changed:" : "added:") + c.kind, p.id);
  return e.json(200, { idNumber: ids.brief(p) });
}, $apis.requireAuth());

/* ---------- daily check-in reminders (lib/reminders.js) ---------- */

// Off by default. The time is the patient's own, and the push says only "New notification".
// GET: the setting and how often they've checked in over the last 14 days.
routerAdd("GET", "/api/steady/patients/{id}/reminder", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  return e.json(200, require(`${__hooks}/lib/reminders.js`).view($app, p, s.nowMs()));
}, $apis.requireAuth());

// body: { at: "HH:MM" } to set it, { at: "" } to switch it off. Only the patient's own clinician.
routerAdd("POST", "/api/steady/patients/{id}/reminder", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const R = require(`${__hooks}/lib/reminders.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  require(`${__hooks}/lib/links.js`).requireLocalPrimary($app, p);
  const at = String(s.body(e).at || "");
  R.set($app, p, at, e.auth.getString("name"), s.nowMs());
  s.audit($app, e, "patient.reminder", at ? "on " + at : "off", p.id);
  return e.json(200, R.view($app, p, s.nowMs()));
}, $apis.requireAuth());

/* ---------- where the patient is in the clinician's work ---------- */

// status: "" (seeing them), "stable" (doing well: bottom of the list, nothing highlighted) or
// "archived" (no longer seeing them: off the list; their account still works).
routerAdd("POST", "/api/steady/patients/{id}/care", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const status = String(s.body(e).status || "");
  if (["", "stable", "archived"].indexOf(status) < 0) throw s.badRequest("status must be '', 'stable' or 'archived'.");
  p.set("careStatus", status);
  p.set("careStatusAt", status ? new DateTime() : "");
  $app.unsafeWithoutHooks().save(p);
  s.audit($app, e, "patient.care", "user:" + p.id, p.id);
  return e.json(200, { id: p.id, careStatus: status });
}, $apis.requireAuth());

// The clinician's archived patients, to bring someone back (Settings > Archived patients).
routerAdd("GET", "/api/steady/patients-archived", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const list = $app.findRecordsByFilter("users", "role = 'patient' && clinician = {:c} && careStatus = 'archived'", "name", 5000, 0, { c: e.auth.id })
    .map((p) => ({ id: p.id, name: s.displayName(p), archivedAt: s.toMs(p, "careStatusAt"), active: p.getBool("active") }));
  return e.json(200, { patients: list });
}, $apis.requireAuth());

/* ---------- RADR measures for this patient ---------- */

// Switch a RADR domain off (or back on) for one patient, e.g. sleep for a shift worker. The
// data is still collected and shown; it just isn't counted in their RADR. Dated, with who and why.
routerAdd("POST", "/api/steady/patients/{id}/radr-exclusions", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const R = require(`${__hooks}/lib/radr.js`);
  const D = require(`${__hooks}/lib/radr_data.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const b = s.body(e);
  const domain = String(b.domain || "");
  if (R.DOMAINS.indexOf(domain) < 0) throw s.badRequest("domain must be one of " + R.DOMAINS.join(", ") + ".");
  const reason = s.core.str(b.reason, 200);
  let list = D.exclusions(p).filter((x) => x.domain !== domain);
  if (b.excluded === true) {
    if (!reason) throw s.badRequest("Say briefly why, e.g. 'shift worker'. It shows wherever RADR does.");
    list.push({ domain: domain, since: new Date(s.nowMs()).toISOString(), by: e.auth.getString("name"), reason: reason });
  }
  p.set("radrExclusions", list);
  $app.unsafeWithoutHooks().save(p);
  D.refreshLatest($app, p);
  // the reason stays with the patient's settings: the audit report is read by the practice admin
  s.audit($app, e, "patient.radr." + (b.excluded === true ? "exclude" : "include"), domain, p.id);
  return e.json(200, { exclusions: list });
}, $apis.requireAuth());

// Start a patient's RADR baseline again from a day (body: { from: "YYYY-MM-DD", reason }), or
// go back to all their data (from: ""). For someone who joined Steady at a bad time in their
// life: from that day on, each day is compared only with data from then. Nothing is deleted.
// Dated, with who and why; the patient's own clinician only.
routerAdd("POST", "/api/steady/patients/{id}/radr-baseline", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const w = require(`${__hooks}/lib/wearable.js`);
  const R = require(`${__hooks}/lib/radr.js`);
  const D = require(`${__hooks}/lib/radr_data.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const b = s.body(e);
  const from = String(b.from || "");
  let kept = null;
  if (from) {
    const today = w.localDay(s.nowMs(), p.getInt("tzOffset") || 120);
    if (!R.isDay(from) || !w.validDay(from) || from > today || from < R.addDays(today, -400)) {
      throw s.badRequest("Choose a day from the last 400 days, up to today.");
    }
    const reason = s.core.str(b.reason, 200);
    if (!reason) throw s.badRequest("Say briefly why, e.g. 'joined during a crisis, now settled'. It shows wherever RADR does.");
    kept = { from: from, by: e.auth.getString("name"), at: new Date(s.nowMs()).toISOString(), reason: reason };
  }
  p.set("radrBaseline", kept);
  $app.unsafeWithoutHooks().save(p);
  D.refreshLatest($app, p);
  // the reason stays with the patient's settings: the audit report is read by the practice admin
  s.audit($app, e, "patient.radr.baseline" + (kept ? "" : ".undo"), kept ? "from:" + from : "", p.id);
  return e.json(200, { baseline: kept, ratedAgainFrom: kept ? R.firstRated(from) : null });
}, $apis.requireAuth());

/* ---------- flags marked as reviewed ---------- */

// body: { key, label, note }. The flag stays visible with who reviewed it and when, and no
// longer moves the patient up the list. A note is also kept with the patient's notes.
routerAdd("POST", "/api/steady/patients/{id}/flags/review", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const c = require(`${__hooks}/lib/care.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  const b = s.body(e);
  const key = s.core.str(b.key, 160);
  if (!/^(a:|lowmood:)/.test(key)) throw s.badRequest("This flag can't be marked as reviewed.");
  const note = s.core.str(b.note, 500);
  let r = null;
  try { r = $app.findFirstRecordByFilter("flagreviews", "patient = {:p} && key = {:k}", { p: p.id, k: key }); } catch (_) { r = null; }
  if (!r) {
    r = new Record($app.findCollectionByNameOrId("flagreviews"));
    r.set("patient", p.id);
    r.set("key", key);
  }
  r.set("reviewer", e.auth.id);
  r.set("reviewerName", e.auth.getString("name"));
  r.set("note", note);
  $app.save(r);
  if (note) c.addNote($app, p, e.auth, "Reviewed " + (s.core.str(b.label, 160) || "a flag") + ": " + note);
  s.audit($app, e, "patient.flag.review", "flag", p.id);
  return e.json(200, { key: key, reviewed: { by: e.auth.getString("name"), at: s.nowMs(), note: note } });
}, $apis.requireAuth());

/* ---------- keeping each patient's latest RADR day for the list ---------- */

// 03:15 UTC: watch data that stopped arriving should stop counting.
cronAdd("steady_radr_latest", "15 3 * * *", () => {
  const D = require(`${__hooks}/lib/radr_data.js`);
  $app.findRecordsByFilter("users", "role = 'patient' && active = true && wearableConsentAt != ''", "", 50000, 0).forEach((p) => {
    try { D.refreshLatest($app, p); } catch (err) { $app.logger().warn("steady: radr refresh failed", "user", p.id, "error", String(err)); }
  });
});
