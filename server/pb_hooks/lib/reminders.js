/*
 * Steady - daily check-in reminders. Off unless the patient's clinician sets a time for them (in
 * the patient's own time zone): then, once a day at that time, if they haven't checked in yet
 * that day, their phone gets the usual push ("Steady: New notification", nothing else) and the
 * app opens on their check-in. Sent by a cron every minute; a server that was down at the time
 * catches up within two hours, and never later.
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

var s = require(__hooks + "/lib/server.js");

var LATE = 120; // minutes after the time when a missed reminder is no longer sent

function parse(at) {
  var m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(String(at || ""));
  return m ? Number(m[1]) * 60 + Number(m[2]) : -1;
}

function tz(p) { return p.getInt("tzOffset") || 120; }

/** The patient's day (YYYY-MM-DD) and minute of the day, where they are. */
function localNow(p, now) {
  var t = new Date(now + tz(p) * 60000);
  return { day: t.toISOString().slice(0, 10), minute: t.getUTCHours() * 60 + t.getUTCMinutes() };
}

/** Check-ins in the patient's last `days` days, today included: { days, checkedIn, last }. */
function participation(app, p, now, days) {
  var start = s.core.startOfDayUtc(now, tz(p)) - (days - 1) * s.core.DAY;
  var rows = app.findRecordsByFilter("checkins", "patient = {:p} && created >= {:since}", "-created", 500, 0,
    { p: p.id, since: s.dateValue(start - s.core.DAY).string() });
  var seen = {};
  var last = 0;
  rows.forEach(function (r) {
    var at = s.answeredMs(r);
    if (at < start) return;
    seen[new Date(at + tz(p) * 60000).toISOString().slice(0, 10)] = true;
    if (at > last) last = at;
  });
  return { days: days, checkedIn: Object.keys(seen).length, last: last || null };
}

function checkedInToday(app, p, now) {
  return participation(app, p, now, 1).checkedIn > 0;
}

/** The reminder as the clinician's screen shows it. */
function view(app, p, now) {
  var at = p.getString("reminderAt");
  return {
    on: !!at,
    at: at || null,
    setBy: p.getString("reminderSetBy") || null,
    setAt: s.toMs(p, "reminderSetAt") || null,
    participation: participation(app, p, now, 14)
  };
}

/** Sets the time ("HH:MM"), or switches it off (empty). By: the clinician's name. */
function set(app, p, at, by, now) {
  var at2 = String(at || "");
  if (at2 && parse(at2) < 0) throw s.badRequest("Give the time as HH:MM, for example 19:30.");
  p.set("reminderAt", at2);
  p.set("reminderSetBy", at2 ? by : "");
  p.set("reminderSetAt", new DateTime());
  // a time already past today starts tomorrow: no surprise reminder the moment it's set
  var l = localNow(p, now);
  p.set("reminderSentDay", at2 && l.minute >= parse(at2) ? l.day : "");
  app.unsafeWithoutHooks().save(p);
}

/** Sends today's due reminders. Returns how many went out. */
function run(app, now) {
  var list = app.findRecordsByFilter("users",
    "role = 'patient' && active = true && reminderAt != '' && careStatus != 'archived'", "", 20000, 0, {});
  var sent = 0;
  list.forEach(function (p) {
    if (p.getString("deletionRequestedAt")) return;
    var target = parse(p.getString("reminderAt"));
    if (target < 0) return;
    var l = localNow(p, now);
    if (l.minute < target || l.minute >= target + LATE || p.getString("reminderSentDay") === l.day) return;
    // done for today either way
    p.set("reminderSentDay", l.day);
    app.unsafeWithoutHooks().save(p);
    if (checkedInToday(app, p, now)) return;
    s.push(app, p.id);
    sent++;
  });
  return sent;
}

module.exports = { parse: parse, view: view, set: set, run: run, participation: participation };
