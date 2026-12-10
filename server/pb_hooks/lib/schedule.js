/*
 * Steady - when something reaches a patient: a questionnaire or exercise that repeats, or a
 * medication reminder (docs/MEDICATION.md). One shape for both, in the patient's own time zone:
 *
 *   { times: ["08:00", "21:00"],   one to eight times of day
 *     every: 2,                    every N ...
 *     unit: "day" | "week" | "month" | "once",
 *     days: [1, 4],                for weeks: ISO weekdays (1 Monday ... 7 Sunday)
 *     start: "2026-12-10",         the first day
 *     end: "" }                    the last day, or none
 *
 * The presets (daily, weekly, fortnightly, monthly, quarterly) are schedules too, once a time is
 * chosen; a repeat without a time works as before 1.5 (lib/core.js nextAvailable).
 *
 * Pure: no PocketBase globals, so the tests run it directly. ES2015 for goja.
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

var DAY = 86400000;
var MINUTE = 60000;
var UNITS = ["once", "day", "week", "month"];
var MAX_TIMES = 8;
var LOOK_AHEAD = 1200; // days searched for the next slot (a year's repeat and some)

function parseTime(t) {
  var m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(String(t || ""));
  return m ? Number(m[1]) * 60 + Number(m[2]) : -1;
}

function dayNumber(ymd) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(ymd || ""));
  if (!m) return null;
  var ms = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  var d = new Date(ms);
  if (d.getUTCFullYear() !== Number(m[1]) || d.getUTCMonth() !== Number(m[2]) - 1 || d.getUTCDate() !== Number(m[3])) return null;
  return Math.floor(ms / DAY);
}

function ymd(dayNum) { return new Date(dayNum * DAY).toISOString().slice(0, 10); }

/** ISO weekday (1 Monday ... 7 Sunday) of a day number (day 0, 1 Jan 1970, was a Thursday). */
function weekday(dayNum) { return ((dayNum % 7) + 7 + 3) % 7 + 1; }

/** The patient's local day number for a moment. */
function localDay(ms, tzMinutes) { return Math.floor((ms + (tzMinutes || 0) * MINUTE) / DAY); }

/**
 * Checks and tidies a schedule. today: the patient's local day (YYYY-MM-DD), the start when none
 * is given. Returns { ok: true, schedule } or { ok: false, error } (words a clinician can read).
 */
function validate(input, today) {
  var x = input && typeof input === "object" && !Array.isArray(input) ? input : null;
  if (!x) return { ok: false, error: "Choose when it arrives." };
  var times = (Array.isArray(x.times) ? x.times : []).map(String).filter(function (t) { return parseTime(t) >= 0; });
  times = times.filter(function (t, i) { return times.indexOf(t) === i; }).sort();
  if (!times.length) return { ok: false, error: "Choose at least one time of day, like 08:00." };
  if (times.length > MAX_TIMES) return { ok: false, error: "Up to " + MAX_TIMES + " times a day." };
  var unit = UNITS.indexOf(String(x.unit)) >= 0 ? String(x.unit) : "day";
  var every = Math.floor(Number(x.every) || 1);
  var maxEvery = unit === "day" ? 365 : unit === "week" ? 52 : 12;
  if (unit === "once") every = 1;
  if (every < 1 || every > maxEvery) return { ok: false, error: "Every 1 to " + maxEvery + " " + unit + "s." };
  var start = String(x.start || today || "");
  var s0 = dayNumber(start);
  if (s0 === null) return { ok: false, error: "The first day is a date like 2026-12-10." };
  var end = String(x.end || "");
  if (end) {
    var e0 = dayNumber(end);
    if (e0 === null) return { ok: false, error: "The last day is a date like 2027-03-31." };
    if (e0 < s0) return { ok: false, error: "The last day comes before the first." };
  }
  var days = [];
  if (unit === "week") {
    days = (Array.isArray(x.days) ? x.days : []).map(Number).filter(function (d) { return d >= 1 && d <= 7 && Math.floor(d) === d; });
    days = days.filter(function (d, i) { return days.indexOf(d) === i; }).sort();
    if (!days.length) days = [weekday(s0)];
  }
  return { ok: true, schedule: { times: times, every: every, unit: unit, days: days, start: start, end: unit === "once" ? "" : end } };
}

function monthParts(dayNum) {
  var d = new Date(dayNum * DAY);
  return { y: d.getUTCFullYear(), m: d.getUTCMonth(), dom: d.getUTCDate() };
}

function lastDayOfMonth(y, m) { return new Date(Date.UTC(y, m + 1, 0)).getUTCDate(); }

function onDay(sch, d, s0) {
  if (d < s0) return false;
  if (sch.unit === "once") return d === s0;
  if (sch.unit === "day") return (d - s0) % sch.every === 0;
  if (sch.unit === "week") {
    if (sch.days.indexOf(weekday(d)) < 0) return false;
    var monday0 = s0 - (weekday(s0) - 1);
    return Math.floor((d - monday0) / 7) % sch.every === 0;
  }
  // month: the start's day of the month (the 31st falls back to the month's last day)
  var a = monthParts(s0), b = monthParts(d);
  var months = (b.y - a.y) * 12 + (b.m - a.m);
  if (months % sch.every !== 0) return false;
  return b.dom === Math.min(a.dom, lastDayOfMonth(b.y, b.m));
}

/** The first moment after afterMs (UTC ms) that the schedule reaches the patient, or null. */
function nextSlot(sch, afterMs, tzMinutes) {
  if (!sch || !Array.isArray(sch.times) || !sch.times.length) return null;
  var tz = (tzMinutes || 0) * MINUTE;
  var s0 = dayNumber(sch.start);
  if (s0 === null) return null;
  var last = sch.end ? dayNumber(sch.end) : null;
  if (sch.unit === "once") last = s0;
  var mins = sch.times.map(parseTime).filter(function (m) { return m >= 0; }).sort(function (a, b) { return a - b; });
  var from = Math.max(localDay(afterMs, tzMinutes), s0);
  for (var d = from; d < from + LOOK_AHEAD; d++) {
    if (last !== null && d > last) return null;
    if (!onDay(sch, d, s0)) continue;
    for (var i = 0; i < mins.length; i++) {
      var at = d * DAY + mins[i] * MINUTE - tz;
      if (at > afterMs) return at;
    }
  }
  return null;
}

/** Every slot in (fromMs, toMs], oldest first (at most `max`). */
function slotsBetween(sch, fromMs, toMs, tzMinutes, max) {
  var out = [];
  var at = nextSlot(sch, fromMs, tzMinutes);
  while (at !== null && at <= toMs && out.length < (max || 500)) {
    out.push(at);
    at = nextSlot(sch, at, tzMinutes);
  }
  return out;
}

var PRESETS = { daily: { every: 1, unit: "day" }, weekly: { every: 1, unit: "week" }, fortnightly: { every: 2, unit: "week" },
  monthly: { every: 1, unit: "month" }, quarterly: { every: 3, unit: "month" }, once: { every: 1, unit: "once" } };

/** A preset repeat at a time of day, as a schedule (or null for an unknown repeat). */
function fromRepeat(repeat, at, today) {
  var p = PRESETS[String(repeat || "once")];
  if (!p) return null;
  var v = validate({ times: [at], every: p.every, unit: p.unit, start: today }, today);
  return v.ok ? v.schedule : null;
}

/** The preset name a schedule matches (one time, weeks on the start's weekday), or "custom". */
function repeatName(sch) {
  var names = Object.keys(PRESETS);
  for (var i = 0; i < names.length; i++) {
    var p = PRESETS[names[i]];
    if (p.unit !== sch.unit || p.every !== sch.every || sch.times.length !== 1 || sch.end) continue;
    if (sch.unit === "week" && (sch.days.length !== 1 || sch.days[0] !== weekday(dayNumber(sch.start)))) continue;
    return names[i];
  }
  return "custom";
}

var WEEKDAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];

function joinWords(list) {
  if (list.length <= 1) return list.join("");
  return list.slice(0, -1).join(", ") + " and " + list[list.length - 1];
}

/** In words, for exports and the access log: "every 2 weeks on Monday and Thursday at 08:00". */
function describe(sch) {
  if (!sch || !sch.times) return "";
  var at = " at " + joinWords(sch.times);
  var until = sch.end ? ", until " + sch.end : "";
  if (sch.unit === "once") return "once, on " + sch.start + at;
  var n = sch.every;
  if (sch.unit === "day") return (n === 1 ? "every day" : "every " + n + " days") + at + until;
  if (sch.unit === "week") {
    var on = joinWords(sch.days.map(function (d) { return WEEKDAYS[d - 1]; }));
    return (n === 1 ? "every week" : "every " + n + " weeks") + " on " + on + at + until;
  }
  return (n === 1 ? "every month" : "every " + n + " months") + " on day " + Number(sch.start.slice(8, 10)) + at + until;
}

module.exports = {
  parseTime: parseTime, validate: validate, nextSlot: nextSlot, slotsBetween: slotsBetween,
  fromRepeat: fromRepeat, repeatName: repeatName, describe: describe, localDay: localDay, ymd: ymd, weekday: weekday
};
