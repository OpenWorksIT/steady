/*
 * Steady - helpers that use PocketBase globals ($app, Record, $http, $os...).
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Every hook handler runs in its own isolated runtime, so handlers require() this
 * module themselves. Keep to ES2015 syntax for goja.
 */

var core = require(__hooks + "/lib/core.js");

/* ---------- small utilities ---------- */

function nowMs() { return Date.now(); }

function toMs(rec, field) {
  var dt = rec.getDateTime(field);
  if (!dt || dt.isZero()) return 0;
  return dt.unix() * 1000;
}

function dateValue(ms) {
  return new DateTime(new Date(ms).toISOString());
}

function readJson(rec, field) {
  var s = rec.getString(field);
  if (!s || s === "null") return null;
  try { return JSON.parse(s); } catch (e) { return null; }
}

/* Request body as plain JS values (Go maps/slices round-tripped through JSON). */
function body(e) {
  var info = e.requestInfo();
  if (!info.body) return {};
  try { return JSON.parse(JSON.stringify(info.body)) || {}; } catch (err) { return {}; }
}

function role(e) {
  return e.auth ? e.auth.getString("role") : "";
}

/** Signed in, not stopped, and not waiting to replace a temporary password. */
function requireSignedIn(e) {
  if (!e.auth || e.auth.isSuperuser()) throw new UnauthorizedError("Please sign in.");
  // tokens issued before an account was stopped stay valid until they expire, so check here too
  if (!e.auth.getBool("active")) throw new ForbiddenError("This account has been stopped. Please contact the practice.");
  if (e.auth.getBool("mustChangePassword")) throw new ForbiddenError("Please choose a new password first.");
  if (needsTwoStep(e.auth)) throw new ForbiddenError("Please set up two-step sign-in first.");
}

/** wanted: a role, or a list of roles. */
function requireRole(e, wanted, opts) {
  var list = Array.isArray(wanted) ? wanted : [wanted];
  if (!e.auth || e.auth.isSuperuser() || list.indexOf(role(e)) < 0) throw new ForbiddenError("This action is only available to " + list.join(" or ") + "s.");
  requireSignedIn(e);
  // a patient whose Steady moved to another practice carries on there (lib/moves.js); here they
  // can only find out where (opts.moved)
  if (role(e) === "patient" && e.auth.getString("movedTo") && !(opts && opts.moved)) {
    var why = "Your Steady has moved to " + e.auth.getString("movedTo") + ". Open Steady to carry on there.";
    throw new ApiError(410, why, { move: new ValidationError("moved", why) });
  }
}

/** Clinicians, the practice admin and OpenWorks support. */
function isStaff(rec) {
  var r = rec.getString("role");
  return r === "clinician" || r === "admin" || r === "support";
}

/** OpenWorks support: clinicians and the system, never patients. */
function isSupport(rec) {
  return rec.getString("role") === "support";
}

function isMaster(rec) {
  return rec.getString("role") === "clinician" && rec.getBool("master");
}

/** The practice administrator, OpenWorks support, or a master clinician. */
function requireManager(e) {
  requireRole(e, ["clinician", "admin"]);
  if (role(e) === "clinician" && !e.auth.getBool("master")) throw new ForbiddenError("Only the practice's master clinician or administrator can do this.");
}

function requireMaster(e) {
  requireRole(e, "clinician");
  if (!e.auth.getBool("master")) throw new ForbiddenError("Only the practice's master clinician can do this.");
}

/* Two-step sign-in is required for staff unless STEADY_REQUIRE_2FA=off. */
/** The app stores' reviewers' clinician account (accounts.sh reviewer, steady_reviewers.pb.js):
 *  a clinician marked demo, on a server that allows it (STEADY_REVIEWERS=on). It signs in with
 *  its password alone, so Apple's and Google's reviewers can see the clinician's side with
 *  fictional patients. The test branch only: OpenWorks' test server, never a practice's. */
function reviewer(rec) {
  return !!rec && typeof rec.getBool === "function" && rec.getString("role") === "clinician" && rec.getBool("demo") &&
    env("STEADY_REVIEWERS", "off") === "on";
}

function twoStepRequired(rec) {
  if (reviewer(rec)) return false;
  var mode = env("STEADY_REQUIRE_2FA", "staff");
  if (mode === "off") return false;
  if (mode === "all") return true;
  return isStaff(rec);
}

function twoStepOn(rec) {
  return toMs(rec, "totpEnabledAt") > 0 && !!rec.getString("totpSecret");
}

function needsTwoStep(rec) {
  return twoStepRequired(rec) && !twoStepOn(rec);
}

/** Who may check for and install server updates: the master clinician, OpenWorks support, and
 *  any clinician marked "serverAdmin". The practice admin sees the server's health only. */
function canUpdate(rec) {
  return rec.getBool("serverAdmin") || isMaster(rec) || isSupport(rec);
}

/** From 1.4 the app locks every export with the patient's ID number (or, for everyone's workbook,
 *  a password the clinician chooses) and says so with lock=1. An older app can't, so it gets no
 *  export: the store apps catch up later, and the web app comes with the server. */
function requireExportLock(e) {
  var q = e.requestInfo().query || {};
  if (String(q.lock || "") !== "1") {
    // (PocketBase passes a code on only as a ValidationError, as with confirm_needed)
    var why = "Update Steady to export. Every export is now locked, and this copy of the app can't lock it. Exports work in the web app now.";
    throw new ApiError(409, why, { export: new ValidationError("update-app", why) });
  }
}

function requireServerAdmin(e) {
  requireRole(e, ["clinician", "admin", "support"]);
  if (!canUpdate(e.auth)) throw new ForbiddenError("Only the master clinician or OpenWorks support can do this.");
}

/* ---------- accounts ---------- */

var TEMP_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789";

/** A temporary password that's easy to read out over the phone: xxxx-xxxx-xxxx. */
function tempPassword() {
  var raw = $security.randomStringWithAlphabet(12, TEMP_ALPHABET);
  return raw.slice(0, 4) + "-" + raw.slice(4, 8) + "-" + raw.slice(8, 12);
}

/** Sets a temporary password, signs the account out everywhere, and returns the password. */
function resetPassword(app, user) {
  var pw = tempPassword();
  user.setPassword(pw);
  user.set("mustChangePassword", true);
  user.refreshTokenKey();
  app.save(user);
  return pw;
}

/** Name, role and status only: what administrators may see about anyone. */
function personRow(app, u, names) {
  var row = {
    id: u.id,
    name: u.getString("role") === "patient" ? displayName(u) : u.getString("name"),
    role: u.getString("role"),
    active: u.getBool("active"),
    joinedAt: toMs(u, "created")
  };
  if (u.getString("role") === "patient") {
    var c = u.getString("clinician");
    row.clinician = c ? { id: c, name: names ? clinicianName(app, c, names) : "" } : null;
  } else {
    row.email = u.email();
    row.master = u.getBool("master");
    row.serverAdmin = u.getBool("serverAdmin");
    row.twoStep = twoStepOn(u);
    row.community = u.getBool("community");
    if (reviewer(u)) row.reviewer = true;
  }
  row.app = { build: u.getString("appBuild"), platform: u.getString("appPlatform"), seenAt: toMs(u, "appSeenAt") };
  return row;
}

function clinicianName(app, id, cache) {
  if (cache[id] === undefined) {
    try { cache[id] = app.findRecordById("users", id).getString("name"); } catch (e) { cache[id] = ""; }
  }
  return cache[id];
}

function findUser(app, id) {
  try { return app.findRecordById("users", id); } catch (e) { return null; }
}

function activeClinician(app, id) {
  var c = findUser(app, id);
  if (!c || c.getString("role") !== "clinician" || !c.getBool("active")) throw badRequest("Choose an active clinician.");
  return c;
}

function publicDir() {
  return env("STEADY_PUBLIC_DIR", __hooks + "/../pb_public");
}

/** True when the request carries this server's STEADY_MONITOR_KEY (deploy/health.sh, a dashboard). */
function monitorKeyOk(e) {
  var key = $os.getenv("STEADY_MONITOR_KEY") || "";
  var given = String(e.request.header.get("X-Steady-Monitor") || "");
  return key.length >= 24 && given.length > 0 && $security.equal(given, key);
}

/** OpenWorks' fleet view (fleet/): its own key, which reads only the fleet route. */
function fleetKeyOk(e) {
  var key = $os.getenv("STEADY_FLEET_KEY") || "";
  var given = String(e.request.header.get("X-Steady-Fleet") || "");
  return key.length >= 24 && given.length > 0 && $security.equal(given, key);
}

/** The master clinician, OpenWorks support and server admins, or the monitor key.
 *  opts.practiceAdmin: the practice admin may see it too (server health). */
function requireUpdaterOrMonitor(e, what, opts) {
  if (monitorKeyOk(e)) return;
  if (!e.auth) throw new UnauthorizedError("Sign in first.");
  requireSignedIn(e);
  if (canUpdate(e.auth)) return;
  if (opts && opts.practiceAdmin && e.auth.getString("role") === "admin") return;
  throw new ForbiddenError("Only the master clinician and OpenWorks support can see " + what + ".");
}

/** OpenWorks support, or the monitor key (a central dashboard). */
function requireSupportOrMonitor(e, what) {
  if (monitorKeyOk(e)) return;
  if (!e.auth) throw new UnauthorizedError("Sign in first.");
  requireSignedIn(e);
  if (!isSupport(e.auth)) throw new ForbiddenError("Only OpenWorks support can see " + what + ".");
}

function ctlDir() {
  return env("STEADY_CTL_DIR", "/ctl");
}

function badRequest(msg, errors) {
  return new BadRequestError(msg, errors ? { errors: errors } : undefined);
}

function env(name, fallback) {
  var v = $os.getenv(name);
  return v ? v : fallback;
}

/* ---------- audit ---------- */

/** Writes one access-log row. strict (reads of patient data): if the row can't be written,
 *  the read is refused rather than shown without a trace. */
function audit(app, e, action, target, patientId, strict) {
  try {
    var rec = new Record(app.findCollectionByNameOrId("auditlog"));
    rec.set("actor", e && e.auth ? e.auth.id : "");
    rec.set("action", action);
    rec.set("target", core.str(target, 200));
    if (patientId) {
      rec.set("patient", patientId);
      // plain text too: the relation is emptied when the account is deleted, and the log of
      // who opened the record must stay findable afterwards
      rec.set("patientRef", patientId);
    }
    rec.set("ip", e && e.realIP ? e.realIP() : "");
    app.save(rec);
  } catch (err) {
    app.logger().warn("steady: audit write failed", "error", String(err));
    if (strict) throw new ApiError(500, "Steady couldn't record this access, so nothing was shown. Please try again.");
  }
}

/** How many patients one nested row lists at most (about 16 characters each). */
var AUDIT_NEST_MAX = 5000;

/**
 * One access-log row for a look at several patients at once (the patient list, a list of
 * notifications, an export of everyone), with the patients nested in it rather than a row per
 * patient: the report stays readable, and a patient's own access request still finds the row
 * (the audit routes search the list). One patient: an ordinary row. None: a row without one.
 * strict as for audit().
 */
function auditMany(app, e, action, target, patientIds, strict) {
  var seen = {};
  var ids = [];
  (patientIds || []).forEach(function (id) {
    id = String(id || "");
    if (id && !seen[id]) { seen[id] = true; ids.push(id); }
  });
  ids.sort();
  if (ids.length <= 1) return audit(app, e, action, target, ids[0] || "", strict);
  for (var i = 0; i < ids.length; i += AUDIT_NEST_MAX) {
    var part = ids.slice(i, i + AUDIT_NEST_MAX);
    try {
      var rec = new Record(app.findCollectionByNameOrId("auditlog"));
      rec.set("actor", e && e.auth ? e.auth.id : "");
      rec.set("action", action);
      rec.set("target", core.str((target ? target + " " : "") + "patients:" + part.length, 200));
      rec.set("patients", part.join(" "));
      rec.set("ip", e && e.realIP ? e.realIP() : "");
      app.save(rec);
    } catch (err) {
      app.logger().warn("steady: audit write failed", "error", String(err));
      if (strict) throw new ApiError(500, "Steady couldn't record this access, so nothing was shown. Please try again.");
    }
  }
}

/** The patient ids a row is about: its own patient, or the ones nested in it. */
function auditPatients(rec) {
  var one = rec.getString("patient") || rec.getString("patientRef");
  if (one) return [one];
  var many = rec.getString("patients");
  return many ? many.split(" ").filter(function (x) { return x; }) : [];
}

/**
 * The patient overview shows each patient's latest check-in, flags and scores: a look at each
 * of them. Written once a day per clinician and patient (the overview opens many times a
 * day), before the answer goes out, as one row with the patients nested in it; which ones are
 * already written today is remembered in memory, so a restart costs at most one more row.
 */
function auditOverview(app, e, patientIds) {
  var day = new Date(nowMs()).toISOString().slice(0, 10);
  var key = "steady.overview." + (e && e.auth ? e.auth.id : "");
  var seen = {};
  var mem = null;
  try { mem = app.store(); } catch (err) { mem = null; }
  if (mem) {
    try {
      var prev = JSON.parse(String(mem.get(key) || "{}"));
      if (prev && prev.d === day && prev.ids) seen = prev.ids;
    } catch (err) { seen = {}; }
  }
  var todo = (patientIds || []).filter(function (id) { return id && !seen[id]; });
  if (!(patientIds || []).length) audit(app, e, "patients.overview", "count:0", "", true);
  if (!todo.length) return;
  auditMany(app, e, "patients.overview", "daily", todo, true);
  todo.forEach(function (id) { seen[id] = 1; });
  if (mem) mem.set(key, JSON.stringify({ d: day, ids: seen }));
}

/* ---------- invites ---------- */

/** A new 8-character invite for clinicianId, valid for 7 days. */
function createInvite(app, e, clinicianId, label) {
  var col = app.findCollectionByNameOrId("invites");
  var rec = null;
  for (var i = 0; i < 5 && !rec; i++) {
    var code = $security.randomStringWithAlphabet(8, core.CODE_ALPHABET);
    try {
      app.findFirstRecordByFilter("invites", "code = {:c}", { c: code });
    } catch (err) {
      rec = new Record(col);
      rec.set("code", code);
    }
  }
  if (!rec) throw new ApiError(500, "Couldn't create a unique code. Please try again.");
  rec.set("clinician", clinicianId);
  rec.set("label", core.str(label, 80));
  rec.set("expiresAt", dateValue(nowMs() + 7 * core.DAY));
  app.save(rec);
  audit(app, e, "invite.create", "invite:" + rec.id + (e.auth && e.auth.id !== clinicianId ? " for:" + clinicianId : ""), "");
  return {
    id: rec.id,
    code: core.formatCode(rec.getString("code")),
    label: rec.getString("label"),
    expiresAt: toMs(rec, "expiresAt")
  };
}

/* ---------- names ---------- */

/** What the clinician calls a patient: the invite name, else the patient's own name. */
/** How long an answer waited on the patient's phone before the server could be reached (the
 *  app's outbox), as the phone measured it: seconds in, ms out. A length of time rather than a
 *  clock time, so a phone whose clock is wrong still files it at the right time. 0 when not
 *  given; -1 when it's more than 30 days (too old to file). */
var MAX_WAIT_DAYS = 30;
function waited(v) {
  var n = typeof v === "number" ? v : parseInt(String(v || ""), 10);
  if (!n || isNaN(n) || n < 0) return 0;
  if (n > MAX_WAIT_DAYS * 86400) return -1;
  return Math.floor(n) * 1000;
}

/** A check-in's time: when the patient answered it, or else when it arrived. */
function answeredMs(rec) {
  return toMs(rec, "answeredAt") || toMs(rec, "created");
}

/** The phone's own id for an answer (15 of a-z, 0-9), or "". */
function clientId(v) {
  var c = String(v || "");
  return /^[a-z0-9]{15}$/.test(c) ? c : "";
}

/** " · answered 4 h before it arrived": for an answer that waited on the phone 15 minutes or more. */
function lateNote(answered, arrived) {
  if (!answered || arrived - answered < 15 * 60000) return "";
  var mins = Math.round((arrived - answered) / 60000);
  var text = mins < 60 ? mins + " min" : mins < 48 * 60 ? Math.round(mins / 60) + " h" : Math.round(mins / 1440) + " days";
  return " · answered " + text + " before it arrived";
}

function displayName(patient) {
  return patient.getString("clinicianLabel") || patient.getString("name");
}

/* ---------- ownership ---------- */

/** Returns the patient record if it belongs to clinicianId, otherwise throws 404. */
function ownPatient(app, clinicianId, patientId) {
  var p = findUser(app, patientId);
  if (!p || p.getString("role") !== "patient" || p.getString("clinician") !== clinicianId) {
    throw new NotFoundError("Patient not found.");
  }
  return p;
}

function sharedIds(p) {
  var ids = p.get("sharedWith");
  try { ids = typeof ids === "string" ? JSON.parse(ids || "[]") : JSON.parse(JSON.stringify(ids)); } catch (e) { ids = []; }
  return Array.isArray(ids) ? ids : [];
}

/** The patient if it's clinicianId's own, or a colleague shared it with them (read only). */
function viewablePatient(app, clinicianId, patientId) {
  var p = findUser(app, patientId);
  if (!p || p.getString("role") !== "patient") throw new NotFoundError("Patient not found.");
  if (p.getString("clinician") === clinicianId) return { patient: p, own: true };
  if (sharedIds(p).indexOf(clinicianId) >= 0) return { patient: p, own: false };
  throw new NotFoundError("Patient not found.");
}

function instrumentDef(app, instrumentId) {
  var rec = app.findRecordById("instruments", instrumentId);
  var raw = readJson(rec, "definition");
  var v = core.validateInstrument(raw);
  if (!v.ok) throw badRequest("This instrument's definition is invalid.", v.errors);
  return { rec: rec, def: v.def };
}

function sendable(rec) {
  var s = rec.getString("licenceStatus");
  return rec.getBool("active") && (s === "cleared" || s === "custom");
}

/* ---------- notifications and push ---------- */

/**
 * Stores an in-app notification and sends a push that says only "New notification" to the
 * recipient's devices. The title, body and kind stay here, in the app.
 * opts: { recipient, kind, patient, assignment, title, body, severity, push }
 */
function notify(app, opts) {
  var rec = new Record(app.findCollectionByNameOrId("notifications"));
  rec.set("recipient", opts.recipient);
  rec.set("kind", opts.kind);
  if (opts.patient) rec.set("patient", opts.patient);
  if (opts.assignment) rec.set("assignment", opts.assignment);
  rec.set("title", core.str(opts.title, 160));
  rec.set("body", core.str(opts.body, 400));
  rec.set("severity", opts.severity || "none");
  rec.set("read", false);
  app.save(rec);
  if (opts.push !== false) push(app, opts.recipient);
  return rec;
}

/*
 * Pushes travel through Apple's and Google's servers and show on lock screens, so they carry
 * nothing: every one says "Steady" and "New notification" (the relay sets those words). The
 * relay is told which devices to notify and nothing else, not who or why. The app loads what's
 * new over its own connection when it's opened.
 */
var PUSH_PROVIDERS = { apns: true, fcm: true };

function push(app, userId) {
  var url = env("STEADY_PUSHER_URL", "");
  if (!url) return;
  var devices;
  try {
    devices = app.findRecordsByFilter("devices", "user = {:u}", "-updated", 10, 0, { u: userId });
  } catch (e) { return; }
  if (!devices || !devices.length) return;
  var targets = devices.filter(function (d) { return PUSH_PROVIDERS[d.getString("provider")] === true; }).map(function (d) {
    return { id: d.id, provider: d.getString("provider"), token: d.getString("token"), sandbox: d.getBool("sandbox") };
  });
  if (!targets.length) return;
  var payload = { targets: targets };
  try {
    var res = $http.send({
      url: url.replace(/\/+$/, "") + "/send",
      method: "POST",
      body: JSON.stringify(payload),
      headers: { "Content-Type": "application/json", "Authorization": "Bearer " + env("STEADY_PUSHER_SECRET", "") },
      // the relay sends to every device at once and gives up on a slow one well within this
      timeout: 10
    });
    if (res.statusCode !== 200) {
      app.logger().warn("steady: pusher returned " + res.statusCode);
      return;
    }
    var parsed = {};
    try { parsed = JSON.parse(toString(res.body)) || {}; } catch (err) { parsed = {}; }
    var gone = Array.isArray(parsed.invalid) ? parsed.invalid : [];
    // only this request's own devices: the relay's answer must never be able to remove anyone
    // else's registration
    var mine = {};
    targets.forEach(function (t) { mine[t.id] = true; });
    gone.forEach(function (id) {
      if (!mine[String(id)]) return;
      try { app.delete(app.findRecordById("devices", String(id))); } catch (e) { /* already removed */ }
    });
  } catch (err) {
    app.logger().warn("steady: push failed", "error", String(err));
  }
}

/* ---------- data shaping ---------- */

function checkinRow(r) {
  return {
    ts: answeredMs(r),
    mood: r.getInt("mood"),
    anxiety: r.getInt("anxiety"),
    sleep: r.getInt("sleep"),
    energy: r.getInt("energy")
  };
}

function assignmentRow(app, r, namesById) {
  var instId = r.getString("instrument");
  var name = namesById[instId];
  if (name === undefined) {
    try { name = app.findRecordById("instruments", instId).getString("name"); } catch (e) { name = "Activity"; }
    namesById[instId] = name;
  }
  return {
    id: r.id,
    status: r.getString("status"),
    name: name,
    assignedAt: toMs(r, "created"),
    availableFrom: toMs(r, "availableFrom"),
    completedAt: toMs(r, "completedAt"),
    score: readJson(r, "score")
  };
}

/** Summary used by the clinician's patient list and patient header. */
function patientSummary(app, patient, tzOffset) {
  var now = nowMs();
  var since = dateValue(now - 15 * core.DAY);
  var cks = app.findRecordsByFilter("checkins", "patient = {:p} && created >= {:since}", "-created", 200, 0, { p: patient.id, since: since.string() });
  var asg = app.findRecordsByFilter("assignments", "patient = {:p} && status != 'cancelled' && created >= {:since}", "-created", 200, 0,
    { p: patient.id, since: dateValue(now - 45 * core.DAY).string() });
  var older = cks.length ? [] : app.findRecordsByFilter("checkins", "patient = {:p}", "-created", 1, 0, { p: patient.id });
  var w = require(__hooks + "/lib/wearable.js");
  var today = w.localDay(now, patient.getInt("tzOffset") || 120);
  var recent = app.findRecordsByFilter("biometrics", "patient = {:p} && day >= {:d}", "-day", 14, 0,
    { p: patient.id, d: w.addDays(today, -13) });
  var reviews = reviewsByKey(app.findRecordsByFilter("flagreviews", "patient = {:p}", "-created", 1000, 0, { p: patient.id }));
  return summaryOf(app, patient, tzOffset, now, cks, asg, older, recent, {}, reviews);
}

/** Flag reviews as { key: { by, at, note } }. */
function reviewsByKey(recs) {
  var out = {};
  (recs || []).forEach(function (r) {
    var k = r.getString("key");
    if (!out[k]) out[k] = { by: r.getString("reviewerName"), at: toMs(r, "created"), note: r.getString("note") };
  });
  return out;
}

var BATCH = 400;

function inList(ids, prefix, params) {
  return ids.map(function (id, i) { params[prefix + i] = id; return "{:" + prefix + i + "}"; }).join(",");
}

/** Records from one SQL condition (PocketBase's record query), or null where that isn't available. */
function query(app, collection, where, params, order) {
  if (typeof app.recordQuery !== "function" || typeof arrayOf !== "function") return null;
  var out = arrayOf(new Record());
  var q = app.recordQuery(collection).andWhere($dbx.exp(where, params));
  if (order) q = q.orderBy(order);
  q.all(out);
  return out;
}

function groupBy(list, field) {
  var out = {};
  list.forEach(function (r) { var k = r.getString(field); (out[k] = out[k] || []).push(r); });
  return out;
}

/**
 * patientSummary for a whole list, in a handful of queries rather than five per patient, so a
 * psychiatrist's list of thousands still opens quickly. Same output as patientSummary.
 */
function patientSummaries(app, patients, tzOffset) {
  var now = nowMs();
  if (!patients.length) return [];
  var probe = query(app, "checkins", "1 = 0", {}, null);
  if (probe === null) return patients.map(function (p) { return patientSummary(app, p, tzOffset); });
  var w = require(__hooks + "/lib/wearable.js");
  var since15 = dateValue(now - 15 * core.DAY).string();
  var since45 = dateValue(now - 45 * core.DAY).string();
  var firstDay = null;
  patients.forEach(function (p) {
    var d = w.addDays(w.localDay(now, p.getInt("tzOffset") || 120), -13);
    if (firstDay === null || d < firstDay) firstDay = d;
  });
  var cks = {}, asg = {}, older = {}, bio = {}, rev = {};
  for (var i = 0; i < patients.length; i += BATCH) {
    var ids = patients.slice(i, i + BATCH).map(function (p) { return p.id; });
    var pa = {};
    var list = inList(ids, "p", pa);
    pa.since = since15;
    var got = groupBy(query(app, "checkins", "[[patient]] IN (" + list + ") AND [[created]] >= {:since}", pa, "[[created]] DESC"), "patient");
    Object.keys(got).forEach(function (k) { cks[k] = got[k].slice(0, 200); });
    var pb = {};
    list = inList(ids, "p", pb);
    pb.since = since45;
    got = groupBy(query(app, "assignments", "[[patient]] IN (" + list + ") AND [[status]] != 'cancelled' AND [[created]] >= {:since}", pb, "[[created]] DESC"), "patient");
    Object.keys(got).forEach(function (k) { asg[k] = got[k].slice(0, 200); });
    var quiet = ids.filter(function (id) { return !cks[id]; });
    if (quiet.length) {
      var pc = {};
      var ql = inList(quiet, "p", pc);
      // each quiet patient's latest check-in, however old
      got = groupBy(query(app, "checkins",
        "[[id]] IN (SELECT (SELECT c2.id FROM checkins c2 WHERE c2.patient = u.id ORDER BY c2.created DESC LIMIT 1) FROM users u WHERE u.id IN (" + ql + "))",
        pc, null), "patient");
      Object.keys(got).forEach(function (k) { older[k] = got[k]; });
    }
    var pd = {};
    list = inList(ids, "p", pd);
    pd.d = firstDay;
    got = groupBy(query(app, "biometrics", "[[patient]] IN (" + list + ") AND [[day]] >= {:d}", pd, "[[day]] DESC"), "patient");
    Object.keys(got).forEach(function (k) { bio[k] = got[k]; });
    var pr = {};
    list = inList(ids, "p", pr);
    got = groupBy(query(app, "flagreviews", "[[patient]] IN (" + list + ")", pr, "[[created]] DESC"), "patient");
    Object.keys(got).forEach(function (k) { rev[k] = reviewsByKey(got[k]); });
  }
  var names = {};
  return patients.map(function (p) {
    var d = w.addDays(w.localDay(now, p.getInt("tzOffset") || 120), -13);
    var recent = (bio[p.id] || []).filter(function (r) { return r.getString("day") >= d; }).slice(0, 14);
    return summaryOf(app, p, tzOffset, now, cks[p.id] || [], asg[p.id] || [], older[p.id] || [], recent, names, rev[p.id] || {});
  });
}

function summaryOf(app, patient, tzOffset, now, cks, asg, older, recent, names, reviews) {
  // newest answered first (one that waited on a phone can arrive after a later one)
  var byTime = function (a, b) { return b.ts - a.ts; };
  var rows = cks.map(checkinRow).sort(byTime);
  var arows = asg.map(function (r) { return assignmentRow(app, r, names); });
  var allRows = rows.length ? rows : older.map(checkinRow).sort(byTime);
  var last = allRows.length ? allRows[0] : null;
  var flags = core.reviewFlags(allRows, arows, now);
  flags.forEach(function (f) { if (f.key && reviews && reviews[f.key]) f.reviewed = reviews[f.key]; });
  var R = require(__hooks + "/lib/radr.js");
  var w = require(__hooks + "/lib/wearable.js");
  var radr = readJson(patient, "radrLatest");
  var radrLevel = R.level(radr, w.localDay(now, patient.getInt("tzOffset") || 120));
  var careStatus = patient.getString("careStatus");
  // RADR's flags on its latest day (kept by radr_data.js refreshLatest; older days kept none)
  var radrFlags = radr && Array.isArray(radr.flags) ? radr.flags : [];
  var awayNames = (radrFlags.length ? radrFlags.map(function (f) { return f.domain; }) :
    R.DOMAINS.filter(function (k) { return radr && radr.domains && radr.domains[k] >= R.NOTABLE; }))
    .map(function (k) { return R.LABELS[k] || k; });
  var place = radr && radrLevel !== "none" ?
    { level: radrLevel, convergent: radr.convergent || 0, at: Date.parse(radr.day + "T12:00:00Z"), dayText: R.dayLabel(radr.day), away: awayNames } : null;
  return {
    careStatus: careStatus,
    radr: radr ? { day: radr.day, watch: radr.watch, convergent: radr.convergent, level: radrLevel, flags: radrFlags } : null,
    lastNote: readJson(patient, "lastNote"),
    // where they are in the list and why (answers waiting for review first, then RADR)
    attention: core.attention(flags, place, careStatus),
    app: { build: patient.getString("appBuild"), platform: patient.getString("appPlatform"), seenAt: toMs(patient, "appSeenAt") },
    // the phone stopped letting Steady read watch data (often after an update)
    watchPermission: watchPermission(patient),
    id: patient.id,
    name: displayName(patient),
    selfName: patient.getString("name"),
    joinedAt: toMs(patient, "created"),
    // the patient asked for their account to be deleted (lib/deletion.js)
    deletionRequestedAt: toMs(patient, "deletionRequestedAt"),
    // their Steady moved to another practice (to sign off and remove here), or came from one (lib/moves.js)
    movedTo: patient.getString("movedTo") || null,
    movedFrom: patient.getString("movedFrom") || null,
    // may the practice contact them about what they share in Steady: "yes", "no", "" (not asked yet)
    contact: { answer: patient.getString("contactConsent"), at: toMs(patient, "contactConsentAt") },
    active: patient.getBool("active"),
    lastCheckin: last,
    mood: core.dailySeries(rows, "mood", now, 14, tzOffset),
    anxiety: core.dailySeries(rows, "anxiety", now, 14, tzOffset),
    flags: flags,
    pending: arows.filter(function (a) { return a.status === "pending"; }).length,
    wearable: wearableSummary(patient, recent)
  };
}

function watchPermission(p) {
  var h = readJson(p, "healthPerm");
  if (!h || typeof h !== "object") return null;
  return { status: h.status, since: h.since || h.at || 0, lapsed: toMs(p, "wearableConsentAt") > 0 && h.status === "missing" };
}

function wearableSummary(patient, recent) {
  return {
    connected: toMs(patient, "wearableConsentAt") > 0,
    days14: recent.length,
    lastDay: recent.length ? recent[0].getString("day") : ""
  };
}

/* The wording patients answer about being contacted ("my practice may contact me about what I
   share in Steady", app/lib/ui/patient/contact_consent.dart): a new version when it changes. */
var CONTACT_VERSION = "contact-1";

module.exports = {
  CONTACT_VERSION: CONTACT_VERSION,
  core: core,
  nowMs: nowMs,
  toMs: toMs,
  waited: waited,
  MAX_WAIT_DAYS: MAX_WAIT_DAYS,
  answeredMs: answeredMs,
  clientId: clientId,
  lateNote: lateNote,
  dateValue: dateValue,
  readJson: readJson,
  body: body,
  role: role,
  requireSignedIn: requireSignedIn,
  requireRole: requireRole,
  requireManager: requireManager,
  requireMaster: requireMaster,
  requireServerAdmin: requireServerAdmin,
  requireExportLock: requireExportLock,
  canUpdate: canUpdate,
  monitorKeyOk: monitorKeyOk,
  fleetKeyOk: fleetKeyOk,
  requireUpdaterOrMonitor: requireUpdaterOrMonitor,
  requireSupportOrMonitor: requireSupportOrMonitor,
  query: query,
  inList: inList,
  groupBy: groupBy,
  isStaff: isStaff,
  isSupport: isSupport,
  isMaster: isMaster,
  twoStepRequired: twoStepRequired,
  twoStepOn: twoStepOn,
  needsTwoStep: needsTwoStep,
  tempPassword: tempPassword,
  reviewer: reviewer,
  resetPassword: resetPassword,
  personRow: personRow,
  clinicianName: clinicianName,
  findUser: findUser,
  activeClinician: activeClinician,
  sharedIds: sharedIds,
  viewablePatient: viewablePatient,
  publicDir: publicDir,
  ctlDir: ctlDir,
  badRequest: badRequest,
  createInvite: createInvite,
  env: env,
  audit: audit,
  auditMany: auditMany,
  auditPatients: auditPatients,
  auditOverview: auditOverview,
  ownPatient: ownPatient,
  displayName: displayName,
  instrumentDef: instrumentDef,
  sendable: sendable,
  notify: notify,
  push: push,
  patientSummary: patientSummary,
  patientSummaries: patientSummaries,
  reviewsByKey: reviewsByKey
};
