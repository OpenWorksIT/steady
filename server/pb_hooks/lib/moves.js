/*
 * Steady - moving a patient's Steady to another practice's server (docs/SHARING.md, "Moving a
 * patient"). The practices and the patient agree in their own apps, every step goes in both
 * practices' access logs, and the patient's data travels server to server, never through
 * OpenWorks.
 *
 *   1. A clinician at another practice who already sees the patient asks (with a message).
 *   2. The patient's practice here agrees: their own clinician, or a master clinician.
 *   3. The patient agrees on their phone.
 *   4. The other server copies the patient's Steady (profile, check-ins, questionnaires and
 *      exercises, watch data, medication reminders) and makes them a patient of the clinician who asked. This server
 *      gives the patient's app the new address and a one-time code to sign in there with.
 *   5. Here, the patient's clinician (or a master clinician) exports what the practice must keep
 *      in its clinical record and signs that it has; only then is the patient's Steady removed
 *      from this server. The signed statement stays (patientmoves), as does the access log.
 *
 * Steady's data isn't a clinical record until a clinician exports it into one, so nothing here
 * keeps it for a set time: the signature is the practice saying it has kept what the law asks.
 *
 * Keep to ES2015 for goja; PocketBase globals only inside functions.
 */

var s = require(__hooks + "/lib/server.js");
var N = require(__hooks + "/lib/network.js");

var OPEN = ["asked", "agreed", "ready", "copied"];
var CODE_DAYS = 30;
var CODE = /^[A-Za-z0-9]{24,64}$/;

var RELEASE_TEXT = "I confirm that everything in this patient's Steady that the law requires our practice to keep " +
  "(HPCSA's guidelines on keeping patient records) has been exported into their clinical record, and that the practice " +
  "doesn't need it in Steady any more. Their Steady carries on at {to}, and is removed from our practice's server.";

// what travels with the patient (users fields), as text, and as JSON
var TEXT_FIELDS = ["careStatus", "careStatusAt", "consentAt", "consentVersion", "privacyNoticeAt", "privacyNoticeVersion",
  "wearableConsentAt", "wearableConsentVersion", "contactConsent", "contactConsentAt", "idKind", "idNumber", "idNumberAt",
  "reminderAt", "reminderSetBy", "reminderSetAt"];
var JSON_FIELDS = ["radrExclusions", "radrBaseline", "healthPerm"];

function L() { return require(__hooks + "/lib/links.js"); }
function str(v, n) { return s.core.str(v, n); }
function now() { return new DateTime(); }

/* =====================================================================
 * Home: the patient's own server
 * ===================================================================== */

function moves(app, patientId) {
  return app.findRecordsByFilter("patientmoves", "patientRef = {:p}", "-created", 50, 0, { p: patientId });
}

/** The move under way for this patient, or null. */
function openMove(app, patientId) {
  var open = moves(app, patientId).filter(function (m) { return OPEN.indexOf(m.getString("status")) >= 0; });
  return open.length ? open[0] : null;
}

function moveOfLink(app, linkId) {
  var list = app.findRecordsByFilter("patientmoves", "link = {:l}", "-created", 1, 0, { l: linkId });
  return list.length ? list[0] : null;
}

/** Who at the practice decides: the patient's own clinician, or the master clinicians when
 *  that clinician has left. */
function deciders(app, p) { return require(__hooks + "/lib/deletion.js").practiceContacts(app, p); }

function tellPractice(app, p, title, body) {
  deciders(app, p).forEach(function (id) {
    s.notify(app, { recipient: id, kind: "system", patient: p.id, title: title, body: body, severity: "info" });
  });
}

function requireDecider(app, e, p) {
  if (p.getString("clinician") !== e.auth.id && !s.isMaster(e.auth)) {
    throw new ForbiddenError("Only " + s.displayName(p) + "'s own clinician or a master clinician decides this.");
  }
}

/** For the sync row the asking practice reads: the move its clinician asked for. */
function forLink(app, l) {
  var m = moveOfLink(app, l.id);
  if (!m) return null;
  return { status: m.getString("status"), practiceBy: m.getString("practiceBy") || null, at: s.toMs(m, "updated") };
}

/** A clinician elsewhere who sees the patient asks to move their Steady to their practice. */
function request(app, e, peer, l, p, message) {
  var who = L().whoAt(l.getString("remoteName"), peer.name);
  if (openMove(app, p.id)) throw new BadRequestError("A move of " + p.getString("name") + "'s Steady is already under way.");
  var m = new Record(app.findCollectionByNameOrId("patientmoves"));
  m.set("patientRef", p.id);
  m.set("patientName", str(s.displayName(p), 120));
  m.set("peer", peer.id);
  m.set("peerName", str(peer.name, 120));
  m.set("link", l.id);
  m.set("requestedBy", str(who, 250));
  m.set("message", str(message, 500));
  m.set("status", "asked");
  app.save(m);
  s.audit(app, L().peerEvent(e), "peer.move.asked", "to " + peer.name + " by " + who, p.id);
  tellPractice(app, p, l.getString("remoteName") + " at " + peer.name + " asks to move " + s.displayName(p) + "'s Steady there",
    (message ? "“" + str(message, 300) + "” " : "") + "Answer on " + s.displayName(p) + "'s page. Once you agree, " + s.displayName(p) + " is asked too.");
  return { move: "asked" };
}

/** What the clinicians here see on the patient's page. */
function homeMoveView(app, p) {
  var m = openMove(app, p.id);
  if (!m) return null;
  var st = m.getString("status");
  return {
    id: m.id,
    status: st,
    to: m.getString("peerName"),
    by: m.getString("requestedBy"),
    message: m.getString("message"),
    askedAt: s.toMs(m, "created"),
    practiceBy: m.getString("practiceBy") || null,
    practiceAt: s.toMs(m, "practiceAt") || null,
    patientAt: s.toMs(m, "patientAt") || null,
    copiedAt: s.toMs(m, "copiedAt") || null,
    // once copied: what the releasing clinician signs
    release: st === "copied" ? RELEASE_TEXT.replace("{to}", m.getString("peerName")) : null
  };
}

/** The practice here answers (the patient's own clinician, or a master clinician). */
function answer(app, e, p, yes) {
  requireDecider(app, e, p);
  var m = openMove(app, p.id);
  if (!m || m.getString("status") !== "asked") throw s.badRequest("Nothing about moving " + s.displayName(p) + "'s Steady is waiting for an answer.");
  m.set("practiceBy", str(e.auth.getString("name"), 120));
  m.set("practiceAt", now());
  m.set("status", yes ? "agreed" : "declined");
  app.save(m);
  s.audit(app, e, yes ? "patient.move.agreed" : "patient.move.declined", "to " + m.getString("peerName"), p.id);
  if (yes) {
    s.notify(app, { recipient: p.id, kind: "system", title: "Move your Steady to " + m.getString("peerName") + "?",
      body: "Open Steady to say yes or no. Nothing moves until you say yes.", severity: "none" });
  }
  return homeMoveView(app, p);
}

/** What the patient's app shows: a move to answer, one under way, or where their Steady went. */
function patientMove(app, p) {
  var m = openMove(app, p.id);
  if (!m) return null;
  var st = m.getString("status");
  var to = m.getString("peerName");
  var l = null;
  try { l = app.findRecordById("peerlinks", m.getString("link")); } catch (_) { l = null; }
  var clinician = l ? l.getString("remoteName") : "";
  if (st === "agreed") return { id: m.id, status: "asked", to: to, clinician: clinician, message: m.getString("message") };
  if (st === "ready") return { id: m.id, status: "moving", to: to, clinician: clinician };
  if (st === "copied") {
    var peer = N.peer(app, m.getString("peer"));
    return { id: m.id, status: "moved", to: to, clinician: clinician, url: peer ? peer.url : "", code: m.getString("code") };
  }
  return null;
}

/** The patient says yes or no on their phone. */
function patientAnswer(app, e, p, moveId, yes) {
  var m = openMove(app, p.id);
  if (!m || m.id !== String(moveId || "") || m.getString("status") !== "agreed") throw new BadRequestError("This was already answered.");
  m.set("patientAt", now());
  m.set("status", yes ? "ready" : "declined");
  app.save(m);
  var to = m.getString("peerName");
  s.audit(app, e, yes ? "move.patient-yes" : "move.patient-no", "to " + to, p.id);
  tellPractice(app, p, s.displayName(p) + (yes ? " said yes to moving their Steady to " : " said no to moving their Steady to ") + to,
    yes ? "It moves within a few minutes. Then export what belongs in their clinical record, and sign on their page to remove it here." :
      "Their Steady stays here.");
  return patientMove(app, p) || {};
}

/** Everything that travels: the profile, check-ins, questionnaires and exercises (with each
 *  instrument's definition), and watch data. Not the practice's own notes, reviews or access log. */
function bundleOf(app, p) {
  var profile = { name: p.getString("name"), email: p.email(), joinedAt: p.getString("created"), tzOffset: p.getInt("tzOffset") };
  TEXT_FIELDS.forEach(function (f) { profile[f] = p.getString(f); });
  JSON_FIELDS.forEach(function (f) { profile[f] = s.readJson(p, f); });
  var own = s.clinicianName(app, p.getString("clinician"), {});
  var here = L().selfName(app);
  var instruments = {};
  var keyOf = {};
  var instrument = function (id) {
    if (!(id in keyOf)) {
      keyOf[id] = null;
      try {
        var i = app.findRecordById("instruments", id);
        keyOf[id] = i.getString("key");
        instruments[keyOf[id]] = { name: i.getString("name"), kind: i.getString("kind"), definition: s.readJson(i, "definition"),
          builtin: i.getBool("builtin"), licenceStatus: i.getString("licenceStatus") };
      } catch (_) { /* gone */ }
    }
    return keyOf[id];
  };
  var all = function (coll) { return app.findRecordsByFilter(coll, "patient = {:p}", "created", 100000, 0, { p: p.id }); };
  return {
    practice: here,
    patient: profile,
    checkins: all("checkins").map(function (c) {
      return { created: c.getString("created"), answeredAt: c.getString("answeredAt"), mood: c.getInt("mood"), anxiety: c.getInt("anxiety"),
        sleep: c.getInt("sleep"), energy: c.getInt("energy"), note: c.getString("note"), clientId: c.getString("clientId") };
    }),
    biometrics: all("biometrics").map(function (b) {
      return { created: b.getString("created"), day: b.getString("day"), values: s.readJson(b, "values"), platform: b.getString("platform"),
        source: b.getString("source"), algorithm: b.getString("algorithm") };
    }),
    assignments: all("assignments").filter(function (a) { return a.getString("status") !== "cancelled"; }).map(function (a) {
      return { created: a.getString("created"), instrument: instrument(a.getString("instrument")), status: a.getString("status"),
        note: a.getString("note"), repeat: a.getString("repeat"), availableFrom: a.getString("availableFrom"), completedAt: a.getString("completedAt"),
        selfStarted: a.getBool("selfStarted"), result: s.readJson(a, "result"), score: s.readJson(a, "score"), completionId: a.getString("completionId"),
        schedule: s.readJson(a, "schedule"),
        // who sent it, kept: here that was the patient's own clinician unless someone elsewhere did
        byName: a.getString("byName") || (a.getBool("selfStarted") ? "" : L().whoAt(own, here)) };
    }).filter(function (a) { return a.instrument; }),
    instruments: instruments,
    medications: require(__hooks + "/lib/meds.js").bundle(app, p)
  };
}

/** The other server copies the patient's Steady (only once the practice and the patient agreed). */
function exportFor(app, e, peer, b) {
  var l = L().linkFor(app, peer, b);
  var m = moveOfLink(app, l.id);
  if (!m || m.getString("status") !== "ready") throw new ApiError(409, "This move isn't ready: the practice and the patient both need to say yes.");
  var p = app.findRecordById("users", m.getString("patientRef"));
  var who = L().whoAt(l.getString("remoteName"), peer.name);
  s.audit(app, L().peerEvent(e), "peer.move.export", "to " + peer.name + " for " + who, p.id, true);
  return bundleOf(app, p);
}

/** The other server has the patient's Steady: the patient's app is sent there, and the practice
 *  here is asked to export and sign before their Steady is removed. */
function done(app, e, peer, b) {
  var l = L().linkFor(app, peer, b);
  var m = moveOfLink(app, l.id);
  if (m && m.getString("status") === "copied") return { ok: true };
  if (!m || m.getString("status") !== "ready") throw new ApiError(409, "This move isn't ready.");
  var code = String(b.code || "");
  if (!CODE.test(code)) throw new BadRequestError("A move needs the patient's one-time code.");
  var p = app.findRecordById("users", m.getString("patientRef"));
  m.set("status", "copied");
  m.set("copiedAt", now());
  m.set("newRef", str(b.newRef, 40));
  m.set("code", code);
  app.save(m);
  p.set("movedTo", str(peer.name, 120));
  p.set("primaryPeer", "");
  p.set("primaryLink", "");
  p.set("reminderAt", "");
  app.unsafeWithoutHooks().save(p);
  // every practice that saw the patient through this server: they're somewhere else now
  L().linksOf(app, p.id, ["asked", "granted"]).forEach(function (x) {
    x.set("status", "moved");
    x.set("decidedAt", now());
    x.set("handover", null);
    app.save(x);
  });
  s.audit(app, L().peerEvent(e), "peer.move.copied", "to " + peer.name, p.id);
  tellPractice(app, p, s.displayName(p) + "'s Steady moved to " + peer.name,
    "Export what belongs in their clinical record, then sign on their page to remove it from this server.");
  s.notify(app, { recipient: p.id, kind: "system", title: "Your Steady moved to " + peer.name, body: "Open Steady to carry on there.", severity: "none" });
  return { ok: true };
}

/** The clinician here signs that the practice has kept what it must, and the patient's Steady
 *  is removed from this server. */
function release(app, e, p, name, agree) {
  requireDecider(app, e, p);
  var m = openMove(app, p.id);
  if (!m || m.getString("status") !== "copied") throw s.badRequest(s.displayName(p) + "'s Steady hasn't moved anywhere yet.");
  var signed = str(name, 120).trim();
  if (agree !== true || signed.length < 3) throw s.badRequest("Type your full name and tick the statement to sign it.");
  require(__hooks + "/lib/devices.js").requireConfirmed(e, "removing a patient's Steady");
  var text = RELEASE_TEXT.replace("{to}", m.getString("peerName"));
  var D = require(__hooks + "/lib/deletion.js");
  app.runInTransaction(function (tx) {
    m.set("releaseBy", e.auth.id);
    m.set("releaseName", signed);
    m.set("releaseText", text);
    m.set("releaseAt", now());
    m.set("status", "released");
    m.set("code", "");
    tx.save(m);
    s.audit(tx, e, "patient.move.released", "to " + m.getString("peerName") + "; signed by " + signed, p.id);
    D.erase(tx, p.id);
  });
  return { released: true, to: m.getString("peerName") };
}

/** Signed statements, for the practice's own records (master clinicians and the practice admin). */
function released(app) {
  return app.findRecordsByFilter("patientmoves", "status = 'released'", "-releaseAt", 500, 0, {}).map(function (m) {
    return { patient: m.getString("patientName"), to: m.getString("peerName"), askedBy: m.getString("requestedBy"),
      agreedBy: m.getString("practiceBy"), signedBy: m.getString("releaseName"), at: s.toMs(m, "releaseAt"), statement: m.getString("releaseText") };
  });
}

/* =====================================================================
 * The asking practice's server
 * ===================================================================== */

/** A clinician here asks to move a patient they see at another practice to this one. */
function ask(app, e, r, message) {
  if (r.getString("status") !== "granted") throw new ForbiddenError("They haven't said yes to sharing with you, or stopped it.");
  var out = N.call(app, r.getString("peer"), "/api/steady/peer/act", {
    clinician: e.auth.id, requestId: r.getString("requestId"), action: "move-request", message: str(message, 500)
  });
  r.set("move", { status: "asked", at: s.nowMs() });
  app.save(r);
  return out;
}

function exists(app, filter, params) {
  try { app.findFirstRecordByFilter("users", filter, params); return true; } catch (_) { return false; }
}

/** Makes the patient a patient of clinician cl here, with everything that came with them. */
function build(app, cl, bundle) {
  var P = bundle.patient || {};
  var email = str(P.email, 200).toLowerCase();
  var name = str(P.name, 120) || "Patient";
  var from = str(bundle.practice, 120);
  if (email && exists(app, "email = {:e}", { e: email })) {
    throw new BadRequestError("Someone at this practice already signs in with " + name + "'s email address, so their Steady can't move here until that's sorted out.");
  }
  if (P.idNumber && exists(app, "idKind = {:k} && idNumber = {:v}", { k: String(P.idKind || "sa"), v: String(P.idNumber) })) {
    throw new BadRequestError("A patient here already has " + name + "'s ID number. Check whether they're the same person before moving their Steady here.");
  }
  var q = app.unsafeWithoutHooks();
  var u = new Record(app.findCollectionByNameOrId("users"));
  u.set("role", "patient");
  u.set("clinician", cl.id);
  u.set("active", true);
  u.set("name", name);
  if (email) u.setEmail(email);
  u.setRandomPassword();
  u.set("tzOffset", Number(P.tzOffset) || 120);
  TEXT_FIELDS.forEach(function (f) { if (P[f]) u.set(f, String(P[f])); });
  JSON_FIELDS.forEach(function (f) { if (P[f] !== null && P[f] !== undefined) u.set(f, P[f]); });
  if (P.reminderSetBy) u.set("reminderSetBy", str(P.reminderSetBy, 120) + " (" + from + ")");
  u.set("movedFrom", from);
  if (P.joinedAt) u.setRaw("created", new DateTime(String(P.joinedAt)));
  q.save(u);

  // the questionnaires and exercises: this practice's own by key, or a copy (switched off, and
  // its licence for this practice to check before it's sent again) for reading the answers
  var ids = {};
  Object.keys(bundle.instruments || {}).forEach(function (key) {
    var def = bundle.instruments[key];
    try {
      ids[key] = app.findFirstRecordByData("instruments", "key", key).id;
      return;
    } catch (_) { /* not here */ }
    var i = new Record(app.findCollectionByNameOrId("instruments"));
    i.set("key", key);
    i.set("name", str(def.name, 80) || key);
    i.set("kind", def.kind === "exercise" ? "exercise" : "questionnaire");
    i.set("definition", def.definition || {});
    i.set("licenceStatus", def.licenceStatus === "custom" ? "custom" : "review");
    i.set("builtin", false);
    i.set("active", false);
    i.set("createdBy", cl.id);
    q.save(i);
    ids[key] = i.id;
  });

  var n = { checkins: 0, biometrics: 0, assignments: 0, medications: 0 };
  (bundle.checkins || []).forEach(function (c) {
    var r = new Record(app.findCollectionByNameOrId("checkins"));
    r.set("patient", u.id);
    ["mood", "anxiety", "sleep", "energy"].forEach(function (f) { r.set(f, Math.max(1, Math.min(5, Number(c[f]) || 3))); });
    r.set("note", str(c.note, 1000));
    if (c.answeredAt) r.set("answeredAt", String(c.answeredAt));
    if (/^[a-z0-9]{1,15}$/.test(String(c.clientId || ""))) r.set("clientId", String(c.clientId));
    if (c.created) r.setRaw("created", new DateTime(String(c.created)));
    q.save(r);
    n.checkins++;
  });
  var days = {};
  (bundle.biometrics || []).forEach(function (b) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(b.day || "")) || days[b.day]) return;
    days[b.day] = true;
    var r = new Record(app.findCollectionByNameOrId("biometrics"));
    r.set("patient", u.id);
    r.set("day", String(b.day));
    r.set("values", b.values || {});
    if (b.platform === "android" || b.platform === "ios") r.set("platform", b.platform);
    r.set("source", str(b.source, 80));
    r.set("algorithm", str(b.algorithm, 20));
    if (b.created) r.setRaw("created", new DateTime(String(b.created)));
    q.save(r);
    n.biometrics++;
  });
  (bundle.assignments || []).forEach(function (a) {
    if (!ids[a.instrument]) return;
    var r = new Record(app.findCollectionByNameOrId("assignments"));
    r.set("patient", u.id);
    r.set("clinician", cl.id);
    r.set("instrument", ids[a.instrument]);
    r.set("status", a.status === "done" ? "done" : "pending");
    r.set("note", str(a.note, 280));
    if (s.core.REPEATS.indexOf(String(a.repeat || "")) >= 0) r.set("repeat", String(a.repeat));
    if (a.availableFrom) r.set("availableFrom", String(a.availableFrom));
    if (a.completedAt) r.set("completedAt", String(a.completedAt));
    r.set("selfStarted", a.selfStarted === true);
    if (a.result) r.set("result", a.result);
    if (a.score) r.set("score", a.score);
    if (/^[a-z0-9]{1,15}$/.test(String(a.completionId || ""))) r.set("completionId", String(a.completionId));
    r.set("byName", str(a.byName, 200));
    if (a.schedule && a.schedule.times) {
      r.set("schedule", a.schedule);
      r.set("repeat", require(__hooks + "/lib/schedule.js").repeatName(a.schedule));
    }
    if (a.created) r.setRaw("created", new DateTime(String(a.created)));
    q.save(r);
    n.assignments++;
  });
  n.medications = require(__hooks + "/lib/meds.js").build(app, u, cl, from, bundle.medications);
  return { user: u, counts: n };
}

function actorFor(cl) { return { auth: cl, realIP: function () { return ""; } }; }

/** Copies a patient whose move is ready (from the network sync, every few minutes), hands the
 *  patient's app a one-time code through their old server, and ends the link. Safe to run again:
 *  a copy already made is used, with a new code. */
function bring(app, cl, r) {
  var m = s.readJson(r, "move") || {};
  var peerId = r.getString("peer");
  var peer = N.peer(app, peerId);
  if (!peer) return null;
  var local = null;
  if (m.localId) {
    try { local = app.findRecordById("users", String(m.localId)); } catch (_) { local = null; }
  }
  var counts = m.counts || null;
  if (!local) {
    var bundle = N.call(app, peerId, "/api/steady/peer/move-export", { clinician: cl.id, requestId: r.getString("requestId") }, { timeout: 120 });
    app.runInTransaction(function (tx) {
      var got = build(tx, cl, bundle);
      local = got.user;
      counts = got.counts;
      var r2 = tx.findRecordById("remotepatients", r.id);
      r2.set("move", { status: "copied", localId: local.id, counts: counts, at: s.nowMs() });
      tx.save(r2);
      s.audit(tx, actorFor(cl), "linked.move.copied", "from " + peer.name + ": " + counts.checkins + " check-ins, " +
        counts.assignments + " questionnaires and exercises, " + counts.biometrics + " days of watch data, " +
        counts.medications + " medication reminders", local.id);
    });
    r = app.findRecordById("remotepatients", r.id);
    // RADR's latest day for the patient list (it's worked out from what just arrived)
    try { require(__hooks + "/lib/radr_data.js").refreshLatest(app, local); } catch (_) { /* the nightly run does it */ }
  }
  // the code the patient's app signs in with here (only a hash is kept)
  var code = $security.randomStringWithAlphabet(32, "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789");
  local.set("moveCode", $security.sha256(code));
  local.set("moveCodeUntil", s.dateValue(s.nowMs() + CODE_DAYS * s.core.DAY));
  app.unsafeWithoutHooks().save(local);
  N.call(app, peerId, "/api/steady/peer/move-done", { clinician: cl.id, requestId: r.getString("requestId"), code: code, newRef: local.id });
  r.set("status", "moved");
  r.set("move", { status: "moved", localId: local.id, counts: counts, at: s.nowMs() });
  app.save(r);
  s.audit(app, actorFor(cl), "linked.move.done", "from " + peer.name, local.id);
  s.notify(app, { recipient: cl.id, kind: "system", patient: local.id, severity: "info",
    title: local.getString("name") + "'s Steady moved here",
    body: "They're in your patient list now, with what they shared at " + peer.name + ". Their app comes here when they next open it." });
  return local;
}

/** The patient's app signs in here for the first time, with the code their old server gave it,
 *  and a password they choose. */
function claim(app, e, code, password) {
  var G = require(__hooks + "/lib/signin.js");
  var c = String(code || "");
  var bad = function () { return new BadRequestError("That code didn't work. It may have been used already, or run out: ask your clinician to reset your password."); };
  // a few tries per address, as for signing in (the code itself can't be guessed)
  var key = "move-claim:" + String(e.realIP ? e.realIP() : "");
  G.attempt(app, key, null, e, "move");
  if (!CODE.test(c)) throw bad();
  var u = null;
  try { u = app.findFirstRecordByFilter("users", "role = 'patient' && moveCode = {:h}", { h: $security.sha256(c) }); } catch (_) { u = null; }
  if (!u || s.toMs(u, "moveCodeUntil") < s.nowMs() || !u.getBool("active")) throw bad();
  var pw = typeof password === "string" ? password : "";
  if (pw.length < 10 || pw.length > 200) throw new BadRequestError("Choose a password of at least 10 characters.", { password: new ValidationError("short", "At least 10 characters.") });
  G.succeeded(app, key);
  u.setPassword(pw);
  u.set("moveCode", "");
  u.set("moveCodeUntil", "");
  app.save(u);
  s.audit(app, { auth: u, realIP: function () { return e.realIP(); } }, "patient.move.signed-in", "from " + u.getString("movedFrom"), u.id);
  if (u.getString("clinician")) {
    s.notify(app, { recipient: u.getString("clinician"), kind: "system", patient: u.id, severity: "info",
      title: u.getString("name") + " opened Steady here", body: "Their app has moved from " + u.getString("movedFrom") + "." });
  }
  return u;
}

module.exports = {
  RELEASE_TEXT: RELEASE_TEXT,
  // home
  openMove: openMove, forLink: forLink, request: request, homeMoveView: homeMoveView, answer: answer,
  patientMove: patientMove, patientAnswer: patientAnswer, exportFor: exportFor, done: done, release: release, released: released,
  // the asking practice
  ask: ask, bring: bring, claim: claim
};
