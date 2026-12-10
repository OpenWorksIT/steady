/*
 * Steady - things that reach a patient at a time of day (docs/MEDICATION.md):
 *   - a questionnaire or exercise sent for a time, or on a custom frequency (assignments.schedule)
 *   - medication reminders: a medicine, its dose and instructions as the patient's clinician
 *     writes them, and when. Optionally (off unless the clinician asks) the patient confirms
 *     each time whether they took it, and that is recorded.
 *
 * Reminders go out from the minute cron (steady_reminders) as the usual empty push ("Steady: New
 * notification"); the app shows what it's about. A server that was down catches up within two
 * hours, never later. Times are the patient's own (users.tzOffset).
 *
 * Steady shows what the clinician wrote; it doesn't check doses or interactions, and says so to
 * the patient: the prescription and the pharmacist come first.
 *
 * Later, a practice's own system (Sorted) may write a script's medicines here for a patient on
 * Steady, with source "sorted"; the shape below is the one it would fill.
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

var s = require(__hooks + "/lib/server.js");
var S = require(__hooks + "/lib/schedule.js");

var MINUTE = 60000;
var DAY = 86400000;
var LATE = 120 * MINUTE;        // a reminder the server missed by more than this isn't sent
var EARLY = 60 * MINUTE;        // a patient may say they took it this long before the time
var ANSWER_FOR = DAY;           // and answer this long after

function str(v, n) { return s.core.str(v, n); }
function tzOf(p) { return p.getInt("tzOffset") || 120; }
function today(p, now) { return S.ymd(S.localDay(now, tzOf(p))); }

/* ---------- questionnaires and exercises at a time of day ---------- */

/**
 * Sets when an assignment reaches the patient: raw is a schedule (lib/schedule.js), or null for
 * "as soon as it's sent, and repeats as before 1.5". opts.keepRepeat: a schedule taken off a
 * waiting activity makes it available now.
 */
function applySchedule(app, r, p, raw, opts) {
  r.set("notifiedAt", "");
  if (!raw) {
    r.set("schedule", null);
    if (r.getString("repeat") === "custom") r.set("repeat", "once");
    if (opts && opts.keepRepeat) r.set("availableFrom", "");
    return;
  }
  var v = S.validate(raw, today(p, s.nowMs()));
  if (!v.ok) throw s.badRequest(v.error);
  r.set("schedule", v.schedule);
  r.set("repeat", S.repeatName(v.schedule));
  var first = S.nextSlot(v.schedule, s.nowMs(), tzOf(p));
  if (first === null && v.schedule.unit !== "once") throw s.badRequest("That schedule has no times left: check its last day.");
  // a single one whose time has passed is there now
  r.set("availableFrom", first === null ? "" : s.dateValue(first));
}

function scheduleWords(r) {
  var sch = s.readJson(r, "schedule");
  return sch && sch.times ? S.describe(sch) : "as soon as it's sent";
}

function patientOk(app, id, cache) {
  if (cache && id in cache) return cache[id];
  var p = null;
  try { p = app.findRecordById("users", id); } catch (_) { p = null; }
  if (p && (!p.getBool("active") || p.getString("careStatus") === "archived" || p.getString("movedTo") || p.getString("deletionRequestedAt"))) p = null;
  if (cache) cache[id] = p;
  return p;
}

/** Tells patients about questionnaires and exercises that just reached their time. */
function deliverScheduled(app, now) {
  var due = app.findRecordsByFilter("assignments",
    "status = 'pending' && notifiedAt = '' && availableFrom != '' && availableFrom <= {:now} && availableFrom > {:since}",
    "availableFrom", 2000, 0, { now: s.dateValue(now).string(), since: s.dateValue(now - LATE).string() });
  var cache = {};
  var told = 0;
  due.forEach(function (a) {
    if (!s.readJson(a, "schedule")) return;
    a.set("notifiedAt", s.dateValue(now));
    app.unsafeWithoutHooks().save(a);
    var p = patientOk(app, a.getString("patient"), cache);
    if (!p) return;
    var name = "something new";
    try { name = app.findRecordById("instruments", a.getString("instrument")).getString("name"); } catch (_) { /* keep generic */ }
    s.notify(app, { recipient: p.id, kind: "assigned", assignment: a.id, title: "From your clinician",
      body: name + (a.getString("note") ? ": " + a.getString("note") : ""), severity: "none" });
    told++;
  });
  return told;
}

/* ---------- medication reminders ---------- */

function check(b, p, now) {
  var name = str(b.name, 120).trim();
  if (!name) throw s.badRequest("Name the medicine.");
  var v = S.validate(b.schedule, today(p, now));
  if (!v.ok) throw s.badRequest(v.error);
  return { name: name, dose: str(b.dose, 120).trim(), instructions: str(b.instructions, 500).trim(), schedule: v.schedule, confirm: b.confirm === true };
}

function medOf(app, p, id) {
  var m = null;
  try { m = app.findRecordById("medications", String(id || "")); } catch (_) { m = null; }
  if (!m || m.getString("patient") !== p.id) throw new NotFoundError("Not found.");
  return m;
}

function logsOf(app, m, fromMs, toMs) {
  return app.findRecordsByFilter("medlog", "medication = {:m} && slot >= {:a} && slot <= {:b}", "slot", 2000, 0,
    { m: m.id, a: s.dateValue(fromMs).string(), b: s.dateValue(toMs).string() });
}

/** For the clinician: of the reminders in the last `days` days, how many were taken. */
function adherence(app, m, now, days) {
  var out = { days: days, reminded: 0, taken: 0, notTaken: 0, noAnswer: 0 };
  logsOf(app, m, now - days * DAY, now).forEach(function (l) {
    out.reminded++;
    var st = l.getString("status");
    if (st === "taken") out.taken++;
    else if (st === "not-taken") out.notTaken++;
    else if (st === "due") out.noAnswer++;
  });
  return out;
}

function view(app, p, m, now) {
  var sch = s.readJson(m, "schedule");
  var active = m.getString("status") === "active";
  return {
    id: m.id, name: m.getString("name"), dose: m.getString("dose"), instructions: m.getString("instructions"),
    schedule: sch, words: S.describe(sch), confirm: m.getBool("confirm"), status: m.getString("status"),
    byName: m.getString("byName"), source: m.getString("source") || "steady", created: s.toMs(m, "created"),
    stoppedAt: s.toMs(m, "stoppedAt") || null, stoppedBy: m.getString("stoppedBy") || null,
    next: active ? S.nextSlot(sch, Math.max(now, s.toMs(m, "activeFrom")), tzOf(p)) : null,
    adherence: m.getBool("confirm") ? adherence(app, m, now, 14) : null
  };
}

/** The patient's page: medicines being reminded, and those stopped in the last 90 days. */
function clinicianView(app, p, now) {
  return app.findRecordsByFilter("medications", "patient = {:p}", "-created", 200, 0, { p: p.id })
    .filter(function (m) { return m.getString("status") === "active" || s.toMs(m, "stoppedAt") > now - 90 * DAY; })
    .map(function (m) { return view(app, p, m, now); });
}

function create(app, e, p, b, now) {
  var x = check(b, p, now);
  var m = new Record(app.findCollectionByNameOrId("medications"));
  m.set("patient", p.id);
  m.set("clinician", e.auth.id);
  m.set("byName", str(e.auth.getString("name"), 200));
  m.set("name", x.name);
  m.set("dose", x.dose);
  m.set("instructions", x.instructions);
  m.set("schedule", x.schedule);
  m.set("confirm", x.confirm);
  m.set("status", "active");
  m.set("activeFrom", s.dateValue(now));
  m.set("source", "steady");
  app.save(m);
  s.audit(app, e, "medication.create", "medication:" + m.id + " " + x.name + ", " + S.describe(x.schedule) + (x.confirm ? ", confirmed" : ""), p.id);
  return view(app, p, m, now);
}

function update(app, e, p, id, b, now) {
  var m = medOf(app, p, id);
  if (m.getString("status") !== "active") throw s.badRequest("This reminder was stopped. Add it again to start it.");
  var x = check(b, p, now);
  m.set("name", x.name);
  m.set("dose", x.dose);
  m.set("instructions", x.instructions);
  m.set("schedule", x.schedule);
  m.set("confirm", x.confirm);
  m.set("activeFrom", s.dateValue(now));
  app.save(m);
  s.audit(app, e, "medication.update", "medication:" + m.id + " " + x.name + ", " + S.describe(x.schedule) + (x.confirm ? ", confirmed" : ""), p.id);
  return view(app, p, m, now);
}

function stop(app, e, p, id, now) {
  var m = medOf(app, p, id);
  if (m.getString("status") === "stopped") return view(app, p, m, now);
  m.set("status", "stopped");
  m.set("stoppedAt", s.dateValue(now));
  m.set("stoppedBy", str(e.auth.getString("name"), 200));
  app.save(m);
  s.audit(app, e, "medication.stop", "medication:" + m.id + " " + m.getString("name"), p.id);
  return view(app, p, m, now);
}

/**
 * The patient's day: each time for each medicine, in their own time, with what they answered.
 * status: later (not yet), reminded (no confirmation asked), due (asked: taken or not?), taken,
 * not-taken, missed (asked, the time to answer has passed).
 */
function patientView(app, p, now) {
  var tz = tzOf(p);
  var d = S.localDay(now, tz);
  var start = d * DAY - tz * MINUTE;
  var meds = app.findRecordsByFilter("medications", "patient = {:p} && status = 'active'", "created", 100, 0, { p: p.id });
  var items = [];
  meds.forEach(function (m) {
    var sch = s.readJson(m, "schedule");
    var from = Math.max(start - 1, s.toMs(m, "activeFrom"));
    var logs = {};
    logsOf(app, m, start, start + DAY).forEach(function (l) { logs[s.toMs(l, "slot")] = l; });
    S.slotsBetween(sch, from, start + DAY - 1, tz, 20).forEach(function (at) {
      var l = logs[at];
      var st = l ? l.getString("status") : at > now ? "later" : m.getBool("confirm") ? "due" : "reminded";
      if (st === "due" && now - at > ANSWER_FOR) st = "missed";
      // a confirmation can be given a little early, so an early dose doesn't also get a reminder
      var canAnswer = m.getBool("confirm") && at - now <= EARLY && now - at <= ANSWER_FOR;
      items.push({ medication: m.id, name: m.getString("name"), dose: m.getString("dose"), instructions: m.getString("instructions"),
        at: at, status: st, confirm: m.getBool("confirm"), canAnswer: canAnswer });
    });
  });
  items.sort(function (a, b) { return a.at - b.at; });
  return {
    day: S.ymd(d),
    items: items,
    medicines: meds.map(function (m) {
      return { id: m.id, name: m.getString("name"), dose: m.getString("dose"), instructions: m.getString("instructions"),
        words: S.describe(s.readJson(m, "schedule")), confirm: m.getBool("confirm") };
    })
  };
}

/** The patient says whether they took it (only for a reminder that asks). */
function answer(app, e, p, medId, at, taken, now) {
  var m = medOf(app, p, medId);
  if (!m.getBool("confirm") || m.getString("status") !== "active") throw s.badRequest("This reminder doesn't ask for an answer.");
  var slot = Number(at);
  var sch = s.readJson(m, "schedule");
  if (!slot || S.nextSlot(sch, slot - 1, tzOf(p)) !== slot || slot <= s.toMs(m, "activeFrom")) throw s.badRequest("That isn't one of this medicine's times.");
  if (slot - now > EARLY || now - slot > ANSWER_FOR) throw s.badRequest("That time can't be answered now.");
  var l = logsOf(app, m, slot, slot).filter(function (x) { return s.toMs(x, "slot") === slot; })[0];
  if (!l) {
    l = new Record(app.findCollectionByNameOrId("medlog"));
    l.set("medication", m.id);
    l.set("patient", p.id);
    l.set("slot", s.dateValue(slot));
  }
  l.set("status", taken ? "taken" : "not-taken");
  l.set("answeredAt", s.dateValue(now));
  app.save(l);
  s.audit(app, e, taken ? "medication.taken" : "medication.not-taken", "medication:" + m.id + " " + m.getString("name") + " " + new Date(slot).toISOString(), p.id);
  return patientView(app, p, now);
}

/** Sends the reminders that are due (every minute). Returns how many patients were pushed. */
function run(app, now) {
  var meds = app.findRecordsByFilter("medications", "status = 'active'", "", 5000, 0, {});
  var cache = {};
  var pushTo = {};
  meds.forEach(function (m) {
    var p = patientOk(app, m.getString("patient"), cache);
    if (!p) return;
    var sch = s.readJson(m, "schedule");
    if (!sch || !sch.times) return;
    var from = Math.max(now - LATE, s.toMs(m, "activeFrom"));
    var slots = S.slotsBetween(sch, from, now, tzOf(p), 10);
    if (!slots.length) return;
    var have = {};
    logsOf(app, m, from, now).forEach(function (l) { have[s.toMs(l, "slot")] = true; });
    slots.forEach(function (at) {
      if (have[at]) return;
      var l = new Record(app.findCollectionByNameOrId("medlog"));
      l.set("medication", m.id);
      l.set("patient", p.id);
      l.set("slot", s.dateValue(at));
      l.set("status", m.getBool("confirm") ? "due" : "reminded");
      app.save(l);
      pushTo[p.id] = true;
    });
  });
  Object.keys(pushTo).forEach(function (id) { s.push(app, id); });
  return Object.keys(pushTo).length;
}

/** For exports: each medicine reminded in the period, with each reminder and answer. */
function forRecord(app, p, fromMs, toMs) {
  return app.findRecordsByFilter("medications", "patient = {:p} && created <= {:b}", "created", 200, 0, { p: p.id, b: s.dateValue(toMs).string() })
    .filter(function (m) { return m.getString("status") === "active" || s.toMs(m, "stoppedAt") >= fromMs; })
    .map(function (m) {
      return {
        name: m.getString("name"), dose: m.getString("dose"), instructions: m.getString("instructions"),
        schedule: S.describe(s.readJson(m, "schedule")), confirm: m.getBool("confirm"), status: m.getString("status"),
        by: m.getString("byName"), started: new Date(s.toMs(m, "created")).toISOString(),
        stopped: s.toMs(m, "stoppedAt") ? new Date(s.toMs(m, "stoppedAt")).toISOString() : null,
        log: logsOf(app, m, fromMs, toMs).map(function (l) {
          return { at: new Date(s.toMs(l, "slot")).toISOString(), status: l.getString("status"),
            answeredAt: s.toMs(l, "answeredAt") ? new Date(s.toMs(l, "answeredAt")).toISOString() : null };
        })
      };
    });
}

/* ---------- moving a patient's Steady (lib/moves.js) ---------- */

function bundle(app, p) {
  return app.findRecordsByFilter("medications", "patient = {:p}", "created", 500, 0, { p: p.id }).map(function (m) {
    return {
      created: m.getString("created"), name: m.getString("name"), dose: m.getString("dose"), instructions: m.getString("instructions"),
      schedule: s.readJson(m, "schedule"), confirm: m.getBool("confirm"), status: m.getString("status"), byName: m.getString("byName"),
      stoppedAt: m.getString("stoppedAt"), stoppedBy: m.getString("stoppedBy"), source: m.getString("source"),
      log: app.findRecordsByFilter("medlog", "medication = {:m}", "slot", 20000, 0, { m: m.id }).map(function (l) {
        return { slot: l.getString("slot"), status: l.getString("status"), answeredAt: l.getString("answeredAt") };
      })
    };
  });
}

/** Re-creates them for the patient's new server (reminders carry on from now, not before). */
function build(app, u, cl, from, list) {
  var q = app.unsafeWithoutHooks();
  var n = 0;
  (list || []).forEach(function (x) {
    var v = S.validate(x.schedule, S.ymd(S.localDay(s.nowMs(), tzOf(u))));
    if (!v.ok || !str(x.name, 120)) return;
    var m = new Record(app.findCollectionByNameOrId("medications"));
    m.set("patient", u.id);
    m.set("clinician", cl.id);
    m.set("byName", str((x.byName || "") + (from ? " (" + from + ")" : ""), 200));
    m.set("name", str(x.name, 120));
    m.set("dose", str(x.dose, 120));
    m.set("instructions", str(x.instructions, 500));
    m.set("schedule", v.schedule);
    m.set("confirm", x.confirm === true);
    m.set("status", x.status === "stopped" ? "stopped" : "active");
    m.set("activeFrom", s.dateValue(s.nowMs()));
    if (x.stoppedAt) m.set("stoppedAt", String(x.stoppedAt));
    m.set("stoppedBy", str(x.stoppedBy, 200));
    m.set("source", str(x.source || "steady", 40));
    if (x.created) m.setRaw("created", new DateTime(String(x.created)));
    q.save(m);
    n++;
    var seen = {};
    (x.log || []).forEach(function (l) {
      if (!l.slot || seen[l.slot] || ["reminded", "due", "taken", "not-taken"].indexOf(l.status) < 0) return;
      seen[l.slot] = true;
      var r = new Record(app.findCollectionByNameOrId("medlog"));
      r.set("medication", m.id);
      r.set("patient", u.id);
      r.set("slot", String(l.slot));
      r.set("status", l.status);
      if (l.answeredAt) r.set("answeredAt", String(l.answeredAt));
      q.save(r);
    });
  });
  return n;
}

module.exports = {
  applySchedule: applySchedule, scheduleWords: scheduleWords, deliverScheduled: deliverScheduled,
  clinicianView: clinicianView, create: create, update: update, stop: stop,
  patientView: patientView, answer: answer, run: run, forRecord: forRecord, bundle: bundle, build: build
};
