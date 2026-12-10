/*
 * Steady - a patient seen at more than one practice (docs/SHARING.md).
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Two sides of one link:
 *   home    the practice's server the patient joined: their data, their app and every access log
 *           entry of who looked. A link record (peerlinks) per clinician elsewhere who asked.
 *   viewer  another practice's server: a remotepatients record per patient its clinician asked
 *           to see, holding the ID number's last four, and once the patient says yes, their name
 *           and id at home. Everything else is read live from home, which logs each look.
 *
 * A clinician elsewhere finds a patient only by their exact ID number, and sees nothing until the
 * patient says yes on their own phone. One clinician at a time is the patient's primary clinician:
 * only they send questionnaires and exercises and set reminders. That's the clinician who invited
 * them, until they agree to hand over to a clinician elsewhere (users.primaryPeer, primaryLink).
 * The patient can stop any practice seeing their Steady, at any time.
 *
 * Keep to ES2015 for goja; PocketBase globals only inside functions.
 */

var s = require(__hooks + "/lib/server.js");
var N = require(__hooks + "/lib/network.js");
var ids = require(__hooks + "/lib/ids.js");

var REQ = /^[a-z0-9]{16,40}$/;
// a search by ID number is the one thing here that could be used to look people up: a few a day
// for each clinician (checked on both servers), and a ceiling for a whole practice
var SEARCHES_PER_DAY = 20;
var PRACTICE_SEARCHES_PER_DAY = 200;
var ASK_AGAIN_DAYS = 7;

function str(v, n) { return s.core.str(v, n); }

/** What the access log can say about who, at which practice. */
function whoAt(name, practice) { return str(name, 80) + " (" + str(practice, 80) + ")"; }

function peerEvent(e) { return { auth: null, realIP: function () { return e && e.realIP ? e.realIP() : ""; } }; }

/** A patient's summary as another practice sees it: the name they gave themselves, and nothing
 *  that's only for the practice here (its label and notes, contact answer, phone details). */
function forPeer(sum, p) {
  if (!sum) return sum;
  sum.name = p.getString("name");
  delete sum.selfName;
  delete sum.lastNote;
  delete sum.contact;
  delete sum.app;
  delete sum.movedFrom;
  return sum;
}

function sinceDay() { return s.dateValue(s.nowMs() - s.core.DAY).string(); }

/** How many access-log rows of this action match `like` in the last day. */
function countSince(app, action, like, max) {
  return app.findRecordsByFilter("auditlog", "action = {:a} && target ~ {:t} && created >= {:s}", "", max + 1, 0,
    { a: action, t: like, s: sinceDay() }).length;
}

/* =====================================================================
 * Home: the patient's own server
 * ===================================================================== */

function selfName(app) {
  var c = N.config(app);
  return c ? c.self.name : require(__hooks + "/lib/brand.js").current().name;
}

function patientByNumber(app, kind, value) {
  try {
    var p = app.findFirstRecordByFilter("users",
      "role = 'patient' && active = true && idKind = {:k} && idNumber = {:v}", { k: kind, v: value });
    return p.getString("deletionRequestedAt") ? null : p;
  } catch (_) {
    return null;
  }
}

function linksOf(app, patientId, statuses) {
  return app.findRecordsByFilter("peerlinks", "patient = {:p}", "-created", 200, 0, { p: patientId })
    .filter(function (l) { return !statuses || statuses.indexOf(l.getString("status")) >= 0; });
}

/** The patient's primary clinician: { here: true, name } or { here: false, link, name, practice }. */
function primaryOf(app, p) {
  var lid = p.getString("primaryLink");
  if (p.getString("primaryPeer") && lid) {
    try {
      var l = app.findRecordById("peerlinks", lid);
      if (l.getString("status") === "granted") {
        return { here: false, link: l, peer: l.getString("peer"), name: l.getString("remoteName"), practice: l.getString("remotePractice") };
      }
    } catch (_) { /* the link is gone: primary care is back here */ }
  }
  return { here: true, name: s.clinicianName(app, p.getString("clinician"), {}), practice: selfName(app) };
}

/** Only the primary clinician sends things to the patient. A clinician here, while a clinician
 *  elsewhere is primary, is told who to ask. */
function requireLocalPrimary(app, p) {
  var pr = primaryOf(app, p);
  if (!pr.here) {
    throw new ForbiddenError(pr.name + " at " + pr.practice + " is " + s.displayName(p) + "'s primary clinician now: only they send things to " +
      s.displayName(p) + " and set their reminder. Ask them to hand primary care back (on " + s.displayName(p) + "'s page).");
  }
}

/** Back to the clinician here (a link ended, or care was handed back). */
function clearPrimary(app, p) {
  p.set("primaryPeer", "");
  p.set("primaryLink", "");
  app.unsafeWithoutHooks().save(p);
}

function homeClinicianNotice(app, p, title, body) {
  var c = p.getString("clinician");
  if (c) s.notify(app, { recipient: c, kind: "system", patient: p.id, title: title, body: body, severity: "info" });
}

/** For the home clinician's screens: where the patient is registered, who is primary, who else
 *  sees them and what's waiting. */
function homeView(app, p) {
  var pr = primaryOf(app, p);
  var c = N.config(app);
  var links = linksOf(app, p.id, ["asked", "granted"]);
  return {
    registeredAt: { practice: selfName(app), server: c ? c.self.id : "" },
    primary: pr.here ? { here: true, name: pr.name, practice: pr.practice } : { here: false, linkId: pr.link.id, name: pr.name, practice: pr.practice },
    links: links.map(function (l) {
      var h = s.readJson(l, "handover");
      return {
        id: l.id,
        name: l.getString("remoteName"),
        practice: l.getString("remotePractice"),
        status: l.getString("status"),
        askedAt: s.toMs(l, "created"),
        decidedAt: s.toMs(l, "decidedAt") || null,
        primary: !pr.here && pr.link.id === l.id,
        // this clinician asks to become primary (for the clinician here to answer, while care is here)
        asksPrimary: h && h.by === "peer" ? { message: h.message || "", at: h.at } : null,
        // the clinician here asked this (primary) clinician to hand care back
        askedBack: h && h.by === "home" ? { message: h.message || "", at: h.at } : null
      };
    }),
    // a move to another practice, asked for or under way (lib/moves.js)
    move: require(__hooks + "/lib/moves.js").homeMoveView(app, p)
  };
}

/** Rows of the overview get who else sees each patient, and who is primary (records: the
 *  patients' user records, in any order). */
function decorate(app, rows, records) {
  if (!rows.length) return rows;
  var byPatient = {};
  rows.forEach(function (r) { byPatient[r.id] = r; });
  var recs = {};
  (records || []).forEach(function (p) { recs[p.id] = p; });
  var links = app.findRecordsByFilter("peerlinks", "status = 'granted'", "", 5000, 0, {})
    .filter(function (l) { return byPatient[l.getString("patient")]; });
  links.forEach(function (l) {
    var r = byPatient[l.getString("patient")];
    (r.linked = r.linked || []).push({ name: l.getString("remoteName"), practice: l.getString("remotePractice") });
  });
  rows.forEach(function (r) {
    if (!r.linked) r.linked = [];
    var p = recs[r.id];
    if (p && p.getString("primaryPeer")) {
      var pr = primaryOf(app, p);
      if (!pr.here) r.primaryElsewhere = { name: pr.name, practice: pr.practice };
    }
  });
  return rows;
}

/* ---------- what another practice's server asks of this one ---------- */

/** A clinician elsewhere asks to see the patient with this ID number. */
function receiveRequest(app, e, peer, b) {
  var c = ids.check(b.kind, b.number);
  var rid = String(b.requestId || "");
  var cl = b.clinician || {};
  if (!c.ok || !REQ.test(rid) || !/^[a-z0-9]{1,40}$/.test(String(cl.id || "")) || !String(cl.name || "").trim()) {
    throw new BadRequestError("A request needs an ID number, a request id and the clinician.");
  }
  var who = whoAt(cl.name, peer.name);
  var via = "via " + peer.id + ":" + String(cl.id) + ";";
  if (countSince(app, "peer.search", "via " + peer.id + ":", PRACTICE_SEARCHES_PER_DAY) >= PRACTICE_SEARCHES_PER_DAY ||
      countSince(app, "peer.search", via, SEARCHES_PER_DAY) >= SEARCHES_PER_DAY) {
    s.audit(app, peerEvent(e), "peer.refused", via + " by " + who + ": too many searches", "");
    throw new ApiError(429, "That's enough searches at " + selfName(app) + " for today. Try again tomorrow.");
  }
  var found = function (what, pid) { s.audit(app, peerEvent(e), "peer.search", via + " by " + who + ": " + what, pid || ""); };
  var p = patientByNumber(app, c.kind, c.value);
  if (!p) {
    found("not found");
    return { found: false };
  }
  // one request at a time for the same clinician and patient; a "no" stands for a week
  var mine = linksOf(app, p.id).filter(function (l) { return l.getString("peer") === peer.id && l.getString("remoteClinician") === String(cl.id); });
  for (var i = 0; i < mine.length; i++) {
    var st = mine[i].getString("status");
    if (st === "asked" || st === "granted") {
      found("already " + st, p.id);
      return { found: true, already: st, requestId: mine[i].getString("requestId") };
    }
    if (st === "declined" && s.nowMs() - s.toMs(mine[i], "decidedAt") < ASK_AGAIN_DAYS * s.core.DAY) {
      found("said no recently", p.id);
      throw new BadRequestError("They said no to this recently. They can be asked again a week after they answered.");
    }
  }
  var l = new Record(app.findCollectionByNameOrId("peerlinks"));
  l.set("patient", p.id);
  l.set("peer", peer.id);
  l.set("requestId", rid);
  l.set("remoteClinician", String(cl.id));
  l.set("remoteName", str(cl.name, 120));
  l.set("remotePractice", str(peer.name, 120));
  l.set("status", "asked");
  app.save(l);
  found("asked", p.id);
  homeClinicianNotice(app, p, cl.name + " at " + peer.name + " asked to see " + s.displayName(p) + "'s Steady",
    s.displayName(p) + " decides on their phone. You'll be told if they say yes.");
  // their phone: the usual push with nothing in it; the app asks them when it opens
  s.notify(app, { recipient: p.id, kind: "system", title: str(cl.name, 80) + " at " + str(peer.name, 80) + " asks to see your Steady",
    body: "Open Steady to say yes or no. Nothing is shared until you say yes.", severity: "none" });
  return { found: true };
}

/** The link a clinician elsewhere may use: theirs, by request id. */
function linkFor(app, peer, b) {
  var rid = String(b.requestId || "");
  if (!REQ.test(rid)) throw new NotFoundError("Not found.");
  var l;
  try {
    l = app.findFirstRecordByFilter("peerlinks", "peer = {:p} && requestId = {:r}", { p: peer.id, r: rid });
  } catch (_) {
    throw new NotFoundError("Not found.");
  }
  if (l.getString("remoteClinician") !== String(b.clinician || "")) throw new NotFoundError("Not found.");
  return l;
}

function grantedPatient(app, l) {
  if (l.getString("status") !== "granted") throw new ForbiddenError("They haven't said yes to this.");
  var p = app.findRecordById("users", l.getString("patient"));
  if (!p.getBool("active")) throw new ForbiddenError("Their account here is stopped.");
  return p;
}

/** One row of the other practice's list: the link's state, and once granted, the patient. */
function rowFor(app, l, p, summary) {
  var row = { requestId: l.getString("requestId"), status: l.getString("status") };
  if (l.getString("status") !== "granted" || !p) return row;
  var pr = primaryOf(app, p);
  var h = s.readJson(l, "handover");
  row.patient = { ref: p.id, name: p.getString("name") };
  row.summary = summary;
  row.home = { practice: selfName(app), clinician: s.clinicianName(app, p.getString("clinician"), {}) };
  row.primary = pr.here ? { you: false, name: pr.name, practice: pr.practice, here: true } : { you: pr.link.id === l.id, name: pr.name, practice: pr.practice, here: false };
  row.others = linksOf(app, p.id, ["granted"]).filter(function (x) { return x.id !== l.id; })
    .map(function (x) { return { name: x.getString("remoteName"), practice: x.getString("remotePractice") }; });
  row.asksPrimary = h && h.by === "peer" ? { message: h.message || "", at: h.at } : null;
  row.move = require(__hooks + "/lib/moves.js").forLink(app, l);
  // others waiting for this clinician's answer, while they're primary
  if (row.primary.you) {
    row.waitingForYou = linksOf(app, p.id, ["granted"]).filter(function (x) { return x.id !== l.id; }).map(function (x) {
      var hx = s.readJson(x, "handover");
      return hx && hx.by === "peer" ? { requestId: x.getString("requestId"), name: x.getString("remoteName"), practice: x.getString("remotePractice"), message: hx.message || "", at: hx.at } : null;
    }).filter(function (x) { return x; });
    if (h && h.by === "home") row.waitingForYou.push({ requestId: "home", name: row.home.clinician, practice: row.home.practice, message: h.message || "", at: h.at });
  }
  return row;
}

/** The other practice's list: each of its clinician's requests, as it stands. One access-log row
 *  for the patients it shows. */
function sync(app, e, peer, b) {
  var reqs = (Array.isArray(b.requestIds) ? b.requestIds : []).map(String).filter(function (r) { return REQ.test(r); }).slice(0, 500);
  var who = whoAt(b.clinicianName || "a clinician", peer.name);
  var rows = [], granted = [];
  reqs.forEach(function (rid) {
    var l = null;
    try { l = linkFor(app, peer, { requestId: rid, clinician: b.clinician }); } catch (_) { l = null; }
    if (!l) { rows.push({ requestId: rid, status: "gone" }); return; }
    var p = null;
    if (l.getString("status") === "granted") {
      try { p = grantedPatient(app, l); } catch (_) { p = null; }
    }
    rows.push({ link: l, patient: p });
    if (p) granted.push(p);
  });
  var sums = {};
  s.patientSummaries(app, granted, Number(b.tz) || 120).forEach(function (r, i) { sums[r.id] = forPeer(r, granted[i]); });
  if (granted.length) s.auditMany(app, peerEvent(e), "peer.overview", "by " + who, granted.map(function (p) { return p.id; }), true);
  return {
    practice: selfName(app),
    rows: rows.map(function (x) {
      if (!x.link) return x;
      return rowFor(app, x.link, x.patient, x.patient ? sums[x.patient.id] : null);
    })
  };
}

/** Reads one granted patient's data for a clinician elsewhere: what = summary | activity | radr |
 *  radr-explain | biometrics | instruments. Logged here before anything is read. */
function read(app, e, peer, b) {
  var l = linkFor(app, peer, b);
  var p = grantedPatient(app, l);
  var who = whoAt(l.getString("remoteName"), peer.name);
  var q = b.query && typeof b.query === "object" ? b.query : {};
  var w = require(__hooks + "/lib/wearable.js");
  var what = String(b.what || "");
  if (what === "summary") {
    s.audit(app, peerEvent(e), "peer.patient.summary", "by " + who, p.id, true);
    var out = forPeer(s.patientSummary(app, p, Number(b.tz) || 120), p);
    out.shared = true;
    out.owner = s.clinicianName(app, p.getString("clinician"), {});
    out.network = rowFor(app, l, p, null);
    return out;
  }
  if (what === "radr" || what === "radr-explain") {
    var R = require(__hooks + "/lib/radr.js");
    var D = require(__hooks + "/lib/radr_data.js");
    var tz = p.getInt("tzOffset") || 120;
    var today = w.localDay(s.nowMs(), tz);
    s.audit(app, peerEvent(e), "peer.patient." + what, "by " + who, p.id, true);
    if (what === "radr") {
      var days = Math.max(14, Math.min(365, Number(q.days) || 56));
      var r = D.forPatient(app, p, R.addDays(today, -(days - 1)), today);
      r.flags = D.current(app, p).flags;
      return r;
    }
    var asked = String(q.day || "");
    if (asked && (!w.validDay(asked) || asked > today || asked < w.addDays(today, -400))) throw new BadRequestError("day must be a date in the last 400 days.");
    var cur = D.current(app, p);
    var latest = cur.latest ? cur.latest.day : null;
    var day = asked || latest || today;
    var ex = D.explain(app, p, day);
    ex.latestDay = latest;
    ex.flags = day === latest ? cur.flags : [];
    return ex;
  }
  if (what === "biometrics") {
    var v = w.view(app, s, p, q);
    s.audit(app, peerEvent(e), "peer.patient.biometrics", "by " + who + " " + v.from + ".." + v.to, p.id, true);
    return v;
  }
  if (what === "activity") {
    // what was sent and answered (scores, not the answers themselves), and 14 days of check-ins,
    // shaped like the records the app reads for a patient of its own practice
    s.audit(app, peerEvent(e), "peer.patient.activity", "by " + who, p.id, true);
    var insts = {};
    var instrument = function (id) {
      if (!(id in insts)) {
        try {
          var i = app.findRecordById("instruments", id);
          insts[id] = { id: i.id, collectionId: "instruments", collectionName: "instruments", key: i.getString("key"), name: i.getString("name"),
            kind: i.getString("kind"), definition: s.readJson(i, "definition"), builtin: i.getBool("builtin"), active: i.getBool("active") };
        } catch (_) { insts[id] = null; }
      }
      return insts[id];
    };
    var assignments = app.findRecordsByFilter("assignments", "patient = {:p} && status != 'cancelled'", "-created", 60, 0, { p: p.id }).map(function (a) {
      var inst = instrument(a.getString("instrument"));
      return { id: a.id, collectionId: "assignments", collectionName: "assignments", instrument: a.getString("instrument"), status: a.getString("status"),
        note: a.getString("note"), repeat: a.getString("repeat"), selfStarted: a.getBool("selfStarted"), created: a.getString("created"),
        availableFrom: a.getString("availableFrom"), completedAt: a.getString("completedAt"), score: s.readJson(a, "score"),
        byName: a.getString("byName"), expand: inst ? { instrument: inst } : {} };
    });
    var checkins = app.findRecordsByFilter("checkins", "patient = {:p} && created >= {:s}", "-created", 200, 0,
      { p: p.id, s: s.dateValue(s.nowMs() - 15 * s.core.DAY).string() }).map(function (c) {
      return { id: c.id, collectionId: "checkins", collectionName: "checkins", created: c.getString("created"), answeredAt: c.getString("answeredAt"),
        mood: c.getInt("mood"), anxiety: c.getInt("anxiety"), sleep: c.getInt("sleep"), energy: c.getInt("energy"), note: c.getString("note") };
    });
    return { assignments: assignments, checkins: checkins };
  }
  if (what === "export") {
    // a file for their own clinical record: what an export here holds, without this practice's
    // own notes; it opens with the patient's ID number, as every export
    if (!p.getString("idNumber")) throw new ApiError(409, s.displayName(p) + "'s ID number isn't on file at " + selfName(app) + " any more, so there's nothing to lock an export with.");
    var rr = require(__hooks + "/lib/records.js");
    var span = rr.range(q, 3660, Math.ceil((s.nowMs() - s.toMs(p, "created")) / s.core.DAY) + 1);
    var rec = rr.patientRecord(app, p, span[0], span[1], { answers: true, radr: true, clinical: true, heidiKey: peerKey(peer, l) });
    delete rec.notes;
    rec.patient.name = p.getString("name");
    s.audit(app, peerEvent(e), "peer.patient.export", "by " + who + " " + rec.from.slice(0, 10) + ".." + rec.to.slice(0, 10), p.id, true);
    return { practice: selfName(app), generatedAt: rr.iso(s.nowMs()), lock: { kind: p.getString("idKind") || "sa", value: p.getString("idNumber") }, patients: [rec] };
  }
  if (what === "heidi-export") {
    return { last: require(__hooks + "/lib/heidi.js").get(p, peerKey(peer, l)), radr: require(__hooks + "/lib/radr.js").VERSION };
  }
  if (what === "instruments") {
    // only for the primary clinician: what this server can send
    if (!isPrimaryLink(app, p, l)) throw new ForbiddenError("Only their primary clinician sends things.");
    var list = app.findRecordsByFilter("instruments", "active = true", "name", 500, 0, {})
      .filter(function (i) { return s.sendable(i); })
      .map(function (i) { return { id: i.id, key: i.getString("key"), name: i.getString("name"), kind: i.getString("kind") }; });
    return { instruments: list };
  }
  throw new BadRequestError("Nothing to read called " + str(what, 40) + ".");
}

/** A clinician elsewhere's own "since the last export" series (lib/heidi.js). */
function peerKey(peer, l) { return "peer:" + peer.id + ":" + l.getString("remoteClinician"); }

function isPrimaryLink(app, p, l) {
  var pr = primaryOf(app, p);
  return !pr.here && pr.link.id === l.id;
}

/** Makes link l the patient's primary clinician, or (l null) the clinician here. */
function setPrimary(app, e, p, l, by) {
  var before = primaryOf(app, p);
  if (l) {
    p.set("primaryPeer", l.getString("peer"));
    p.set("primaryLink", l.id);
    app.unsafeWithoutHooks().save(p);
  } else {
    clearPrimary(app, p);
  }
  // every request that was waiting is answered by this
  linksOf(app, p.id).forEach(function (x) {
    if (s.readJson(x, "handover")) { x.set("handover", null); app.save(x); }
  });
  var after = primaryOf(app, p);
  s.audit(app, e, "patient.primary", "from " + whoAt(before.name, before.practice) + " to " + whoAt(after.name, after.practice) + (by ? ", " + by : ""), p.id);
  homeClinicianNotice(app, p, after.name + " (" + after.practice + ") is now " + s.displayName(p) + "'s primary clinician",
    after.here ? "Primary care is back here: you send things and set their reminder again." :
      "Only they send things to " + s.displayName(p) + " and set their reminder now. You still see everything, as before.");
}

/** What a clinician elsewhere does through this server. */
function act(app, e, peer, b) {
  var l = linkFor(app, peer, b);
  var action = String(b.action || "");
  var who = whoAt(l.getString("remoteName"), peer.name);
  if (action === "leave") {
    var pl = app.findRecordById("users", l.getString("patient"));
    var was = isPrimaryLink(app, pl, l);
    l.set("status", "left");
    l.set("decidedAt", new DateTime());
    l.set("handover", null);
    app.save(l);
    if (was) setPrimary(app, peerEvent(e), pl, null, "they stopped seeing the patient");
    s.audit(app, peerEvent(e), "peer.link.left", "by " + who, pl.id);
    homeClinicianNotice(app, pl, l.getString("remoteName") + " (" + peer.name + ") no longer sees " + s.displayName(pl) + "'s Steady", "They took themselves off.");
    return { status: "left" };
  }
  var p = grantedPatient(app, l);
  if (action === "move-request") return require(__hooks + "/lib/moves.js").request(app, e, peer, l, p, b.message);
  if (action === "heidi-mark") {
    var H = require(__hooks + "/lib/heidi.js");
    var mark = H.next(H.get(p, peerKey(peer, l)), H.check(b), b.from, b.to, l.getString("remoteName"));
    H.set(app, p, peerKey(peer, l), mark);
    s.audit(app, peerEvent(e), "peer.patient.export.heidi", "by " + who + " " + mark.from + ".." + mark.to + " part:" + mark.part, p.id, true);
    return mark;
  }
  if (action === "primary-request") {
    if (isPrimaryLink(app, p, l)) throw new BadRequestError("You're already their primary clinician.");
    l.set("handover", { by: "peer", message: str(b.message, 500), at: s.nowMs() });
    app.save(l);
    s.audit(app, peerEvent(e), "peer.primary.asked", "by " + who, p.id);
    var pr = primaryOf(app, p);
    if (pr.here) {
      homeClinicianNotice(app, p, l.getString("remoteName") + " (" + peer.name + ") asks to take over " + s.displayName(p) + "'s primary care",
        (b.message ? "“" + str(b.message, 300) + "” " : "") + "Answer on " + s.displayName(p) + "'s page.");
    }
    return { asked: true };
  }
  if (action === "primary-answer") {
    // the primary clinician (elsewhere) answers someone who asked: a link's request id, or "home"
    if (!isPrimaryLink(app, p, l)) throw new ForbiddenError("Only their primary clinician can hand over primary care.");
    var to = String(b.to || "");
    var yes = b.yes === true;
    if (to === "home") {
      var h = s.readJson(l, "handover");
      if (!h || h.by !== "home") throw new BadRequestError("Nobody here asked for primary care back.");
      if (!yes) { l.set("handover", null); app.save(l); s.audit(app, peerEvent(e), "peer.primary.kept", "by " + who, p.id); return { primary: "you" }; }
      setPrimary(app, peerEvent(e), p, null, "handed back by " + who);
      return { primary: "home" };
    }
    var asker = null;
    linksOf(app, p.id, ["granted"]).forEach(function (x) { if (x.getString("requestId") === to) asker = x; });
    var ha = asker ? s.readJson(asker, "handover") : null;
    if (!asker || !ha || ha.by !== "peer") throw new BadRequestError("That request isn't waiting any more.");
    if (!yes) { asker.set("handover", null); app.save(asker); s.audit(app, peerEvent(e), "peer.primary.kept", "by " + who, p.id); return { primary: "you" }; }
    setPrimary(app, peerEvent(e), p, asker, "handed over by " + who);
    return { primary: "them" };
  }
  // the rest only for the primary clinician
  if (!isPrimaryLink(app, p, l)) throw new ForbiddenError("Only their primary clinician sends things and sets their reminder.");
  if (action === "assign") {
    var inst = null;
    try { inst = app.findRecordById("instruments", String(b.instrument || "")); } catch (_) { inst = null; }
    if (!inst || !s.sendable(inst)) throw new BadRequestError("Choose something to send.");
    var repeat = s.core.REPEATS.indexOf(String(b.repeat || "once")) >= 0 ? String(b.repeat || "once") : "once";
    var a = new Record(app.findCollectionByNameOrId("assignments"));
    a.set("patient", p.id);
    a.set("clinician", p.getString("clinician"));
    a.set("instrument", inst.id);
    a.set("status", "pending");
    a.set("repeat", repeat);
    // a time of day or a custom frequency (1.5), as for a clinician here
    require(__hooks + "/lib/meds.js").applySchedule(app, a, p, b.schedule && typeof b.schedule === "object" ? b.schedule : null);
    a.set("note", str(b.note, 280));
    a.set("byName", str(whoAt(l.getString("remoteName"), peer.name), 200));
    // the patient is told as for any activity (steady.pb.js, after an assignment is created)
    app.save(a);
    s.audit(app, peerEvent(e), "peer.assignment.create", "assignment:" + a.id + " by " + who, p.id);
    return { id: a.id, status: "pending" };
  }
  if (action === "cancel") {
    var asg = null;
    try { asg = app.findRecordById("assignments", String(b.assignment || "")); } catch (_) { asg = null; }
    if (!asg || asg.getString("patient") !== p.id) throw new NotFoundError("Not found.");
    if (asg.getString("status") !== "pending") throw new BadRequestError("Only waiting activities can be cancelled.");
    asg.set("status", "cancelled");
    app.save(asg);
    s.audit(app, peerEvent(e), "peer.assignment.cancel", "assignment:" + asg.id + " by " + who, p.id);
    return { id: asg.id, status: "cancelled" };
  }
  if (action === "remind-watch") {
    if (s.toMs(p, "wearableConsentAt") === 0) throw new BadRequestError("They don't share watch data.");
    var recent = app.findRecordsByFilter("notifications", "recipient = {:p} && kind = 'system' && title = {:t} && created >= {:s}", "", 1, 0,
      { p: p.id, t: "Reconnect your watch", s: s.dateValue(s.nowMs() - 12 * 3600000).string() });
    if (recent.length) throw new BadRequestError("They were reminded in the last 12 hours.");
    s.notify(app, { recipient: p.id, kind: "system", title: "Reconnect your watch",
      body: "Steady can't read your watch data at the moment. This can happen after an update. Open Steady and tap the notice to allow it again.", severity: "none" });
    s.audit(app, peerEvent(e), "patient.remind-watch", "by " + who, p.id);
    return { sent: true };
  }
  if (action === "reminder") {
    var R2 = require(__hooks + "/lib/reminders.js");
    var at = String(b.at || "");
    if (b.view !== true) {
      R2.set(app, p, at, l.getString("remoteName") + " (" + peer.name + ")", s.nowMs());
      s.audit(app, peerEvent(e), "patient.reminder", (at ? "on " + at : "off") + " by " + who, p.id);
    }
    return R2.view(app, p, s.nowMs());
  }
  throw new BadRequestError("Steady doesn't know how to " + str(action, 40) + ".");
}

/* ---------- the clinician here, about primary care ---------- */

function homeLink(app, p, linkId) {
  var l = null;
  try { l = app.findRecordById("peerlinks", String(linkId || "")); } catch (_) { l = null; }
  if (!l || l.getString("patient") !== p.id) throw new NotFoundError("Not found.");
  return l;
}

/** The patient's clinician here answers a clinician elsewhere who asked to take over primary care
 *  (while it's here). */
function answerHere(app, e, p, linkId, yes) {
  var pr = primaryOf(app, p);
  if (!pr.here) throw new ForbiddenError(pr.name + " at " + pr.practice + " is " + s.displayName(p) + "'s primary clinician now: they answer this.");
  var l = homeLink(app, p, linkId);
  var h = s.readJson(l, "handover");
  if (l.getString("status") !== "granted" || !h || h.by !== "peer") throw s.badRequest("That request isn't waiting any more.");
  if (!yes) {
    l.set("handover", null);
    app.save(l);
    s.audit(app, e, "patient.primary.kept", "asked by " + whoAt(l.getString("remoteName"), l.getString("remotePractice")), p.id);
    return homeView(app, p);
  }
  setPrimary(app, e, p, l, "handed over by " + e.auth.getString("name"));
  return homeView(app, p);
}

/** The patient's clinician here asks the primary clinician elsewhere to hand primary care back. */
function askBack(app, e, p, message) {
  var pr = primaryOf(app, p);
  if (pr.here) throw s.badRequest("You're already " + s.displayName(p) + "'s primary clinician.");
  pr.link.set("handover", { by: "home", message: str(message, 500), at: s.nowMs() });
  app.save(pr.link);
  s.audit(app, e, "patient.primary.asked-back", "from " + whoAt(pr.name, pr.practice), p.id);
  return homeView(app, p);
}

/** A master clinician here takes primary care back, only when the other practice has left
 *  Steady's network and nobody there can hand it back. */
function takeBack(app, e, p) {
  var pr = primaryOf(app, p);
  if (pr.here) throw s.badRequest(s.displayName(p) + "'s primary care is already here.");
  if (N.peer(app, pr.peer)) {
    throw new ForbiddenError("Ask " + pr.name + " (" + pr.practice + ") to hand primary care back. It can only be taken back here if their practice has left Steady's network.");
  }
  setPrimary(app, e, p, null, "taken back by " + e.auth.getString("name") + ": " + pr.practice + " left Steady's network");
  return homeView(app, p);
}

/* ---------- the patient's own say ---------- */

/** The patient's app: who asks to see their Steady, and who does. */
function patientView(app, p) {
  var pr = primaryOf(app, p);
  var mine = linksOf(app, p.id, ["asked", "granted"]);
  var one = function (l) {
    return { id: l.id, clinician: l.getString("remoteName"), practice: l.getString("remotePractice"), askedAt: s.toMs(l, "created"),
      since: s.toMs(l, "decidedAt") || null, primary: !pr.here && pr.link.id === l.id };
  };
  return {
    asks: mine.filter(function (l) { return l.getString("status") === "asked"; }).map(one),
    links: mine.filter(function (l) { return l.getString("status") === "granted"; }).map(one),
    registeredAt: selfName(app),
    primary: { name: pr.name, practice: pr.practice },
    // whether this server is in Steady's network: until it is, the app doesn't offer the page
    network: !!N.config(app),
    // a move to another practice to answer, under way, or done (lib/moves.js)
    move: require(__hooks + "/lib/moves.js").patientMove(app, p)
  };
}

/** The patient answers (yes / no) or stops a practice seeing their Steady (stop). */
function patientAnswer(app, e, p, linkId, answer) {
  var l = null;
  try { l = app.findRecordById("peerlinks", linkId); } catch (_) { l = null; }
  if (!l || l.getString("patient") !== p.id) throw new NotFoundError("Not found.");
  var st = l.getString("status");
  var who = whoAt(l.getString("remoteName"), l.getString("remotePractice"));
  if (answer === "yes" || answer === "no") {
    if (st !== "asked") throw new BadRequestError("This was already answered.");
    l.set("status", answer === "yes" ? "granted" : "declined");
    l.set("decidedAt", new DateTime());
    app.save(l);
    s.audit(app, e, answer === "yes" ? "link.granted" : "link.declined", who, p.id);
    if (answer === "yes") {
      homeClinicianNotice(app, p, l.getString("remoteName") + " (" + l.getString("remotePractice") + ") can now see " + s.displayName(p) + "'s Steady",
        s.displayName(p) + " said yes on their phone. They see it read only; you stay " + s.displayName(p) + "'s primary clinician.");
    }
    return patientView(app, p);
  }
  if (answer === "stop") {
    if (st !== "granted") throw new BadRequestError("They can't see it now anyway.");
    var was = isPrimaryLink(app, p, l);
    l.set("status", "withdrawn");
    l.set("decidedAt", new DateTime());
    l.set("handover", null);
    app.save(l);
    s.audit(app, e, "link.withdrawn", who, p.id);
    if (was) setPrimary(app, e, p, null, "the patient stopped sharing with them");
    homeClinicianNotice(app, p, s.displayName(p) + " stopped " + l.getString("remoteName") + " (" + l.getString("remotePractice") + ") seeing their Steady",
      "Done on their phone.");
    return patientView(app, p);
  }
  throw new BadRequestError("Answer yes, no or stop.");
}

/* =====================================================================
 * Viewer: another practice's server, where a clinician asked to see a patient
 * ===================================================================== */

function remoteOf(app, e, id) {
  var r = null;
  try { r = app.findRecordById("remotepatients", String(id || "")); } catch (_) { r = null; }
  if (!r || r.getString("clinician") !== e.auth.id) throw new NotFoundError("Not found.");
  return r;
}

/** A clinician here asks a practice in the network to see the patient with this ID number. */
function ask(app, e, peerId, kind, number) {
  var c = ids.check(kind, number);
  if (!c.ok) throw s.badRequest(c.error);
  var peer = N.peer(app, String(peerId || ""));
  if (!peer) throw s.badRequest("Choose a practice in Steady's network.");
  // a search box is the one thing that could be used to look people up: a few a day, each logged
  var since = s.dateValue(s.nowMs() - s.core.DAY).string();
  var today = app.findRecordsByFilter("auditlog", "actor = {:a} && action = 'linked.search' && created >= {:s}", "", SEARCHES_PER_DAY + 1, 0, { a: e.auth.id, s: since });
  if (today.length >= SEARCHES_PER_DAY) throw s.badRequest("That's " + SEARCHES_PER_DAY + " searches today. Try again tomorrow.");
  var rid = $security.randomStringWithAlphabet(24, "abcdefghijklmnopqrstuvwxyz0123456789");
  var res;
  try {
    res = N.call(app, peer.id, "/api/steady/peer/link-request", {
      requestId: rid, kind: c.kind, number: c.value, clinician: { id: e.auth.id, name: e.auth.getString("name") }
    });
  } catch (err) {
    // a refused search counts too
    s.audit(app, e, "linked.search", "at " + peer.name + ": " + String(err.message || err), "");
    throw err;
  }
  var found = res.found === true;
  s.audit(app, e, "linked.search", "at " + peer.name + ": " + (found ? (res.already ? "already " + res.already : "asked") : "not found"), "");
  if (!found) return { found: false, practice: peer.name };
  if (res.already) {
    // asked before: carry on with that request
    try {
      var old = app.findFirstRecordByFilter("remotepatients", "peer = {:p} && requestId = {:r} && clinician = {:c}", { p: peer.id, r: String(res.requestId || ""), c: e.auth.id });
      return { found: true, already: res.already, id: old.id, practice: peer.name };
    } catch (_) { rid = String(res.requestId || rid); }
  }
  var r = new Record(app.findCollectionByNameOrId("remotepatients"));
  r.set("clinician", e.auth.id);
  r.set("peer", peer.id);
  r.set("requestId", rid);
  r.set("idKind", c.kind);
  r.set("ending", c.value.slice(-4));
  r.set("status", res.already === "granted" ? "granted" : "asked");
  // what the clinician has been told so far (syncAll tells them what changes)
  r.set("seen", { status: "asked", primaryYou: false });
  app.save(r);
  return { found: true, already: res.already || null, id: r.id, practice: peer.name };
}

/** Brings the records of one clinician's requests at one practice up to date; returns the rows. */
function syncPeer(app, clinician, peerId, recs, bring) {
  var peer = N.peer(app, peerId);
  if (!peer) return recs.map(function (r) { return { rec: r, row: null, unreachable: "That practice has left Steady's network." }; });
  var res;
  try {
    res = N.call(app, peerId, "/api/steady/peer/sync", {
      clinician: clinician.id, clinicianName: clinician.getString("name"), tz: clinician.getInt("tzOffset") || 120,
      requestIds: recs.map(function (r) { return r.getString("requestId"); })
    });
  } catch (err) {
    return recs.map(function (r) { return { rec: r, row: null, unreachable: String(err.message || err) }; });
  }
  var byReq = {};
  (res.rows || []).forEach(function (row) { byReq[row.requestId] = row; });
  return recs.map(function (r) {
    var row = byReq[r.getString("requestId")] || { status: "gone" };
    var st = row.status === "gone" ? "withdrawn" : row.status;
    var changed = false;
    var mv = s.readJson(r, "move") || {};
    // (a move this server is bringing here keeps its own state until it's done)
    var bringing = mv.localId && st !== "moved";
    if (["asked", "granted", "declined", "withdrawn", "left", "moved"].indexOf(st) >= 0 && st !== r.getString("status") && !bringing) { r.set("status", st); changed = true; }
    if (row.patient) {
      if (r.getString("name") !== String(row.patient.name || "")) { r.set("name", str(row.patient.name, 120)); changed = true; }
      if (r.getString("homeRef") !== String(row.patient.ref || "")) { r.set("homeRef", str(row.patient.ref, 40)); changed = true; }
    }
    if (row.move && !mv.localId && row.move.status !== mv.status) {
      r.set("move", { status: row.move.status, practiceBy: row.move.practiceBy || null, at: row.move.at || s.nowMs(), told: mv.told || "" });
      changed = true;
    }
    if (changed) app.save(r);
    var M = require(__hooks + "/lib/moves.js");
    var m2 = s.readJson(r, "move") || {};
    if (bring && r.getString("status") === "granted" && (m2.status === "ready" || m2.localId)) {
      try {
        M.bring(app, clinician, r);
        r = app.findRecordById("remotepatients", r.id);
      } catch (err) {
        // tried again at the next sync; the clinician is told once what's in the way
        var why = String(err.message || err);
        var m3 = s.readJson(r, "move") || {};
        if (m3.error !== why) {
          m3.error = why;
          r.set("move", m3);
          app.save(r);
          s.notify(app, { recipient: clinician.id, kind: "system", severity: "warn", title: "A patient's Steady couldn't move here yet",
            body: (r.getString("name") || "A patient") + " (" + peer.name + "): " + why });
        }
      }
    }
    return { rec: r, row: row, practice: res.practice || peer.name };
  });
}

function remoteRow(x) {
  var r = x.rec;
  var row = x.row || {};
  var out = {
    id: "peer:" + r.id,
    status: r.getString("status"),
    practice: x.practice || "",
    name: r.getString("name") || "",
    idKind: r.getString("idKind"),
    ending: r.getString("ending"),
    askedAt: s.toMs(r, "created"),
    unreachable: x.unreachable || null
  };
  if (row.summary) {
    out.summary = row.summary;
    out.summary.id = "peer:" + r.id;
  }
  ["home", "primary", "others", "asksPrimary", "waitingForYou"].forEach(function (k) { if (row[k] !== undefined) out[k] = row[k]; });
  var mv = s.readJson(r, "move");
  if (mv && mv.status) out.move = { status: mv.status, practiceBy: mv.practiceBy || null, error: mv.error || null };
  return out;
}

/** This clinician's patients at other practices, as they stand, for the patient list. */
function list(app, e) {
  var recs = app.findRecordsByFilter("remotepatients", "clinician = {:c} && (status = 'asked' || status = 'granted')", "-created", 500, 0, { c: e.auth.id });
  var byPeer = {};
  recs.forEach(function (r) { (byPeer[r.getString("peer")] = byPeer[r.getString("peer")] || []).push(r); });
  var out = [];
  Object.keys(byPeer).forEach(function (peerId) {
    syncPeer(app, e.auth, peerId, byPeer[peerId]).forEach(function (x) { out.push(remoteRow(x)); });
  });
  if (recs.length) s.audit(app, e, "linked.overview", "patients:" + recs.length, "", true);
  return { patients: out, network: !!N.config(app) };
}

/** One patient elsewhere: reads through their home server (logged there and here). */
function remoteLabel(app, r) {
  var peer = N.peer(app, r.getString("peer"));
  return "at " + (peer ? peer.name : r.getString("peer")) + ": " + (r.getString("name") || "ID ending " + r.getString("ending"));
}

function readRemote(app, e, id, what, query) {
  var r = remoteOf(app, e, id);
  if (r.getString("status") !== "granted") throw new ForbiddenError("They haven't said yes to this, or stopped it.");
  s.audit(app, e, "linked.patient." + what, remoteLabel(app, r), "", true);
  var q = {};
  Object.keys(query || {}).forEach(function (k) { if (["days", "day", "from", "to", "metric"].indexOf(k) >= 0) q[k] = String(query[k]).slice(0, 40); });
  var out = N.call(app, r.getString("peer"), "/api/steady/peer/patient", {
    clinician: e.auth.id, requestId: r.getString("requestId"), what: what, query: q, tz: e.auth.getInt("tzOffset") || 120
  });
  if (what === "summary") out.id = "peer:" + r.id;
  return out;
}

/** Something a clinician here does through the patient's home server. */
function actRemote(app, e, id, action, body) {
  var r = remoteOf(app, e, id);
  var payload = { clinician: e.auth.id, requestId: r.getString("requestId"), action: action };
  Object.keys(body || {}).forEach(function (k) { if (["instrument", "note", "repeat", "schedule", "assignment", "at", "view", "message", "to", "yes", "kind", "from"].indexOf(k) >= 0) payload[k] = body[k]; });
  var out = N.call(app, r.getString("peer"), "/api/steady/peer/act", payload);
  if (action === "leave") { r.set("status", "left"); app.save(r); }
  if (!(action === "reminder" && body && body.view === true)) s.audit(app, e, "linked." + action, remoteLabel(app, r), "");
  return out;
}

/** Every few minutes: what changed for each clinician's patients elsewhere becomes a notification
 *  here (said yes or no, stopped, primary care, and for the primary clinician check-ins and
 *  answers), as it would for a patient of this practice. */
function syncAll(app) {
  if (!N.config(app)) return 0;
  var recs = app.findRecordsByFilter("remotepatients", "(status = 'asked' || status = 'granted')", "", 5000, 0, {});
  var groups = {};
  recs.forEach(function (r) {
    var k = r.getString("clinician") + "|" + r.getString("peer");
    (groups[k] = groups[k] || []).push(r);
  });
  var told = 0;
  Object.keys(groups).forEach(function (k) {
    var cl = null;
    try { cl = app.findRecordById("users", k.split("|")[0]); } catch (_) { cl = null; }
    if (!cl || !cl.getBool("active")) return;
    syncPeer(app, cl, k.split("|")[1], groups[k], true).forEach(function (x) {
      if (!x.row) return;
      var r = x.rec;
      var seen = s.readJson(r, "seen") || {};
      var name = r.getString("name") || ("the patient with ID ending " + r.getString("ending"));
      var at = x.practice || r.getString("peer");
      var notes = [];
      var st = r.getString("status");
      if (seen.status && seen.status !== st) {
        if (st === "granted") notes.push([name + " said yes", "You can see their Steady from " + at + ", read only."]);
        if (st === "declined") notes.push(["They said no", "The patient at " + at + " said no to sharing their Steady."]);
        if (st === "withdrawn") notes.push([name + " stopped sharing", "You no longer see their Steady from " + at + "."]);
        // someone else's move: the patient is at another practice now (their own move is told when it arrives)
        if (st === "moved" && !(s.readJson(r, "move") || {}).localId) notes.push([name + "'s Steady moved", "It's no longer at " + at + ". To see it again, ask the practice it moved to."]);
      }
      var mv = s.readJson(r, "move") || {};
      if (mv.status && mv.status !== (seen.move || "")) {
        if (mv.status === "agreed") notes.push([at + " agreed to move " + name + "'s Steady to you", name + " is asked on their phone now."]);
        if (mv.status === "declined") notes.push(["Moving " + name + "'s Steady: not now", "The practice or " + name + " said no. Their Steady stays at " + at + "."]);
      }
      var row = x.row;
      var you = !!(row.primary && row.primary.you);
      if (seen.primaryYou !== undefined && seen.primaryYou !== you) {
        notes.push(you ? ["You're now " + name + "'s primary clinician", "You send things to them and set their reminder; " + at + " keeps their Steady."] :
          [name + "'s primary care moved", (row.primary ? row.primary.name + " (" + row.primary.practice + ")" : "Their other clinician") + " is their primary clinician now."]);
      }
      var waiting = (row.waitingForYou || []).map(function (w) { return w.requestId; }).sort().join(",");
      if (waiting && waiting !== (seen.waiting || "")) notes.push(["Asked about " + name + "'s primary care", "Answer on their page."]);
      var last = row.summary && row.summary.lastCheckin ? row.summary.lastCheckin.ts || 0 : 0;
      var pending = row.summary ? row.summary.pending || 0 : 0;
      if (you && seen.last && last > seen.last) notes.push([name + " checked in", "At " + at + "."]);
      if (you && seen.pending > pending) notes.push([name + " answered something you sent", "At " + at + "."]);
      notes.forEach(function (n) {
        s.notify(app, { recipient: cl.id, kind: "system", title: n[0], body: n[1], severity: "info" });
        told++;
      });
      r.set("seen", { status: st, primaryYou: you, waiting: waiting, last: last || seen.last || 0, pending: pending, move: mv.status || "" });
      app.save(r);
    });
  });
  return told;
}

module.exports = {
  // shared with lib/moves.js
  whoAt: whoAt, peerEvent: peerEvent, selfName: selfName, linkFor: linkFor,
  // home
  primaryOf: primaryOf, requireLocalPrimary: requireLocalPrimary, homeView: homeView, decorate: decorate,
  answerHere: answerHere, askBack: askBack, takeBack: takeBack,
  receiveRequest: receiveRequest, sync: sync, read: read, act: act, setPrimary: setPrimary,
  patientView: patientView, patientAnswer: patientAnswer, linksOf: linksOf,
  // viewer
  ask: ask, list: list, readRemote: readRemote, actRemote: actRemote, syncAll: syncAll, remoteOf: remoteOf
};
