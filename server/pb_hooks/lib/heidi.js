/*
 * Steady - "since the last export" for AI note-taking, one series per clinician: everyone who can
 * see a patient may export them (their own clinician, a colleague the patient is shared with, a
 * clinician at another practice the patient said yes to), and each carries on from their own
 * last file. Kept on the patient as users.lastHeidiExport = { byClinician: { key: mark } }, where
 * key is a clinician's id here, or "peer:<server>:<their id there>" for a clinician elsewhere.
 * Before 1.5 it held one mark, the patient's own clinician's; that still reads as theirs.
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

var s = require(__hooks + "/lib/server.js");

var MAX = 40;

function marks(p) {
  var v = s.readJson(p, "lastHeidiExport");
  if (!v || typeof v !== "object" || Array.isArray(v)) return {};
  if (v.byClinician && typeof v.byClinician === "object") return v.byClinician;
  // the one mark from before 1.5
  if (v.from && v.to) {
    var old = {};
    old[p.getString("clinician")] = v;
    return old;
  }
  return {};
}

/** This clinician's last mark for the patient, or null. */
function get(p, key) {
  var m = marks(p)[String(key || "")];
  return m && typeof m === "object" ? m : null;
}

/** Records this clinician's latest export (keeps the most recent MAX clinicians' marks). */
function set(app, p, key, mark) {
  var m = marks(p);
  m[String(key)] = mark;
  var keys = Object.keys(m).sort(function (a, b) { return (m[b].at || 0) - (m[a].at || 0); });
  var kept = {};
  keys.slice(0, MAX).forEach(function (k) { kept[k] = m[k]; });
  p.set("lastHeidiExport", { byClinician: kept });
  app.unsafeWithoutHooks().save(p);
}

/** The next mark after `prev` (kind: since | all; days YYYY-MM-DD). */
function next(prev, kind, from, to, by) {
  var part = kind === "since" && prev && prev.part ? prev.part + 1 : 1;
  return { at: s.nowMs(), from: String(from), to: String(to), part: part, by: String(by || ""), radr: require(__hooks + "/lib/radr.js").VERSION };
}

var DAY = /^\d{4}-\d{2}-\d{2}$/;

/** Checks a request's { kind, from, to }; returns the kind. */
function check(b) {
  if (!DAY.test(String(b.from || "")) || !DAY.test(String(b.to || "")) || b.from > b.to) throw s.badRequest("from and to are dates like 2026-10-01.");
  return b.kind === "all" ? "all" : "since";
}

module.exports = { get: get, set: set, next: next, check: check };
