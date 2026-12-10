/// <reference path="../pb_data/types.d.ts" />
// Steady 1.4 - a patient seen at more than one practice (lib/links.js, lib/network.js,
// docs/SHARING.md). Each clinician signs in only at their own practice's server; the servers talk
// to each other directly, and a patient's data stays on their own practice's server, which logs
// every look.
//
// From OpenWorks' fleet view (its key, as the other fleet routes):
//   GET  /api/steady/fleet/network          this server's place in the network (never the keys)
//   POST /api/steady/fleet/network          { on, self: {id, name, test}, peers: [{id, name, url, key}] }
//
// From another practice's server (signed, lib/network.js; anything else gets a plain 404):
//   POST /api/steady/peer/link-request      a clinician there asks to see the patient with an ID number
//   POST /api/steady/peer/sync              their requests as they stand, and the patients' summaries
//   POST /api/steady/peer/patient           one patient's summary, RADR, watch data (read only)
//   POST /api/steady/peer/act               what their clinician does: as primary clinician, or leave,
//                                           ask to move the patient there, mark an AI note-taking export
//   POST /api/steady/peer/move-export       a move both the practice and the patient agreed to: the
//                                           patient's Steady, for their server to copy (lib/moves.js)
//   POST /api/steady/peer/move-done         it's copied: the patient's app is sent there with a code
//
// For a clinician here, about patients at other practices:
//   GET  /api/steady/network                the practices in the network (names only), to choose from
//   GET  /api/steady/linked                 the patients they asked to see, as they stand
//   POST /api/steady/linked                 { practice, kind, number }: ask to see a patient there
//   GET  /api/steady/linked/{id}/{what}     summary | activity | radr | radr-explain | biometrics | instruments
//                                           | heidi-export | export (?lock=1, after confirming it's them)
//   POST /api/steady/linked/{id}/act        { action, ... } (lib/links.js act; move-request: lib/moves.js)
//
// For the patient's own clinician here:
//   GET  /api/steady/patients/{id}/links    where they're registered, who's primary, who else sees them
//   POST /api/steady/patients/{id}/primary  { action: answer, link, yes } | { action: ask-back, message }
//                                           | { action: take-back } (a master clinician, only when the
//                                           other practice has left the network)
//   POST /api/steady/patients/{id}/move     { action: answer, yes } | { action: release, name, agree }
//                                           (their own clinician or a master clinician)
//   GET  /api/steady/moves/released         the signed statements of patients moved away (master
//                                           clinicians and the practice admin)
//
// For the patient:
//   GET  /api/steady/me/sharing             who asks to see their Steady, and who does
//   POST /api/steady/me/sharing             { link, answer: yes | no | stop }
//   GET  /api/steady/me/move                a move to answer, under way, or where their Steady went
//   POST /api/steady/me/move                { move, answer: yes | no }
//
// For the patient's app arriving here from another practice (no account yet on this phone):
//   POST /api/steady/move/claim             { code, password }: signs in, with a password they choose
// SPDX-License-Identifier: AGPL-3.0-or-later

/* ---------- the fleet view ---------- */

routerAdd("GET", "/api/steady/fleet/network", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  if (!s.fleetKeyOk(e)) throw new NotFoundError("Not found.");
  e.response.header().set("Cache-Control", "no-store");
  const c = require(`${__hooks}/lib/network.js`).config($app);
  return e.json(200, c ? { on: true, self: c.self, peers: c.peers.map((p) => ({ id: p.id, name: p.name, url: p.url })) } : { on: false });
});

routerAdd("POST", "/api/steady/fleet/network", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  if (!s.fleetKeyOk(e)) throw new NotFoundError("Not found.");
  e.response.header().set("Cache-Control", "no-store");
  const out = require(`${__hooks}/lib/network.js`).setFromFleet($app, s.body(e));
  s.audit($app, e, "network.set", out.on ? "peers:" + out.peers : "off", "");
  return e.json(200, out);
});

/* ---------- from another practice's server ---------- */

// (each handler runs on its own, so the route is spelled out in each: nothing from outside it)
routerAdd("POST", "/api/steady/peer/link-request", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/link-request");
  return e.json(200, require(`${__hooks}/lib/links.js`).receiveRequest($app, e, v.peer, v.payload));
});

routerAdd("POST", "/api/steady/peer/sync", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/sync");
  return e.json(200, require(`${__hooks}/lib/links.js`).sync($app, e, v.peer, v.payload));
});

routerAdd("POST", "/api/steady/peer/patient", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/patient");
  return e.json(200, require(`${__hooks}/lib/links.js`).read($app, e, v.peer, v.payload));
});

routerAdd("POST", "/api/steady/peer/act", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/act");
  return e.json(200, require(`${__hooks}/lib/links.js`).act($app, e, v.peer, v.payload));
});

routerAdd("POST", "/api/steady/peer/move-export", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/move-export");
  return e.json(200, require(`${__hooks}/lib/moves.js`).exportFor($app, e, v.peer, v.payload));
});

routerAdd("POST", "/api/steady/peer/move-done", (e) => {
  const v = require(`${__hooks}/lib/network.js`).verify($app, e, "/api/steady/peer/move-done");
  return e.json(200, require(`${__hooks}/lib/moves.js`).done($app, e, v.peer, v.payload));
});

/* ---------- a clinician here, about patients elsewhere ---------- */

routerAdd("GET", "/api/steady/network", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const c = require(`${__hooks}/lib/network.js`).config($app);
  return e.json(200, c ? { on: true, practices: c.peers.map((p) => ({ id: p.id, name: p.name })) } : { on: false, practices: [] });
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/linked", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  return e.json(200, require(`${__hooks}/lib/links.js`).list($app, e));
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/linked", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const b = s.body(e);
  return e.json(200, require(`${__hooks}/lib/links.js`).ask($app, e, b.practice, b.kind, b.number));
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/linked/{id}/{what}", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const what = e.request.pathValue("what");
  require(`${__hooks}/lib/links.js`).remoteOf($app, e, e.request.pathValue("id"));
  if (["summary", "activity", "radr", "radr-explain", "biometrics", "instruments", "heidi-export", "export"].indexOf(what) < 0) throw new NotFoundError("Not found.");
  if (what === "export") {
    // as for a patient of this practice: an app that locks the file, after confirming it's them
    s.requireExportLock(e);
    require(`${__hooks}/lib/devices.js`).requireConfirmed(e, "an export");
  }
  const out = require(`${__hooks}/lib/links.js`).readRemote($app, e, e.request.pathValue("id"), what, e.requestInfo().query || {});
  if (what === "export") {
    // it's this clinician's export, for this practice's record, of a Steady kept at another practice
    out.heldAt = out.practice;
    out.practice = require(`${__hooks}/lib/brand.js`).current().name;
    out.clinician = e.auth.getString("name");
  }
  return e.json(200, out);
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/linked/{id}/act", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const L = require(`${__hooks}/lib/links.js`);
  // only the clinician who asked: anyone else gets a 404 before anything else is checked
  L.remoteOf($app, e, e.request.pathValue("id"));
  const b = s.body(e);
  const action = String(b.action || "");
  if (["assign", "cancel", "reminder", "remind-watch", "primary-request", "primary-answer", "leave", "move-request", "heidi-mark"].indexOf(action) < 0) {
    throw s.badRequest("Steady doesn't know how to do that.");
  }
  if (action === "move-request") {
    const r = L.remoteOf($app, e, e.request.pathValue("id"));
    const out = require(`${__hooks}/lib/moves.js`).ask($app, e, r, b.message);
    s.audit($app, e, "linked.move-request", "at " + r.getString("peer") + ": " + (r.getString("name") || "ID ending " + r.getString("ending")), "");
    return e.json(200, out);
  }
  return e.json(200, L.actRemote($app, e, e.request.pathValue("id"), action, b));
}, $apis.requireAuth());

/* ---------- the patient's own clinician here ---------- */

routerAdd("GET", "/api/steady/patients/{id}/links", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.viewablePatient($app, e.auth.id, e.request.pathValue("id")).patient;
  return e.json(200, require(`${__hooks}/lib/links.js`).homeView($app, p));
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/patients/{id}/primary", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const L = require(`${__hooks}/lib/links.js`);
  s.requireRole(e, "clinician");
  const b = s.body(e);
  const action = String(b.action || "");
  if (action === "take-back") {
    if (!s.isMaster(e.auth)) throw new ForbiddenError("Only a master clinician can take primary care back.");
    const p = s.findUser($app, e.request.pathValue("id"));
    if (!p || p.getString("role") !== "patient") throw new NotFoundError("Patient not found.");
    return e.json(200, L.takeBack($app, e, p));
  }
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  if (action === "answer") return e.json(200, L.answerHere($app, e, p, b.link, b.yes === true));
  if (action === "ask-back") return e.json(200, L.askBack($app, e, p, b.message));
  throw s.badRequest("Answer a request, or ask for primary care back.");
}, $apis.requireAuth());

// Moving a patient's Steady to another practice: the practice's answer, and after it moved, the
// signed statement that the practice kept what it must (then it's removed here).
routerAdd("POST", "/api/steady/patients/{id}/move", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const M = require(`${__hooks}/lib/moves.js`);
  s.requireRole(e, "clinician");
  const p = s.findUser($app, e.request.pathValue("id"));
  // their own clinician or a master clinician; anyone else learns nothing
  if (!p || p.getString("role") !== "patient" || (p.getString("clinician") !== e.auth.id && !s.isMaster(e.auth))) throw new NotFoundError("Patient not found.");
  const b = s.body(e);
  const action = String(b.action || "");
  if (action === "answer") return e.json(200, { move: M.answer($app, e, p, b.yes === true) });
  if (action === "release") return e.json(200, M.release($app, e, p, b.name, b.agree === true));
  throw s.badRequest("Answer the request, or sign to release their Steady.");
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/moves/released", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireManager(e);
  return e.json(200, { moves: require(`${__hooks}/lib/moves.js`).released($app) });
}, $apis.requireAuth());

/* ---------- the patient ---------- */

routerAdd("GET", "/api/steady/me/sharing", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  return e.json(200, require(`${__hooks}/lib/links.js`).patientView($app, e.auth));
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/me/sharing", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  const b = s.body(e);
  return e.json(200, require(`${__hooks}/lib/links.js`).patientAnswer($app, e, e.auth, String(b.link || ""), String(b.answer || "")));
}, $apis.requireAuth());

// (open to a patient whose Steady moved: it's how their app learns where it went)
routerAdd("GET", "/api/steady/me/move", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient", { moved: true });
  e.response.header().set("Cache-Control", "no-store");
  return e.json(200, { move: require(`${__hooks}/lib/moves.js`).patientMove($app, e.auth) });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/me/move", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  const b = s.body(e);
  const a = String(b.answer || "");
  if (a !== "yes" && a !== "no") throw s.badRequest("Answer yes or no.");
  return e.json(200, { move: require(`${__hooks}/lib/moves.js`).patientAnswer($app, e, e.auth, String(b.move || ""), a === "yes") });
}, $apis.requireAuth());

/* ---------- a patient's app arriving from another practice ---------- */

routerAdd("POST", "/api/steady/move/claim", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const b = s.body(e);
  const u = require(`${__hooks}/lib/moves.js`).claim($app, e, b.code, b.password);
  return $apis.recordAuthResponse(e, u, "password");
});

/* ---------- every few minutes ---------- */

// what changed for this practice's clinicians' patients elsewhere becomes their notifications here
cronAdd("steady_network_sync", "*/5 * * * *", () => {
  try { require(`${__hooks}/lib/links.js`).syncAll($app); } catch (err) { $app.logger().warn("network sync failed", "error", String(err)); }
});

// a nonce only needs keeping while a request with it could still arrive (five minutes)
cronAdd("steady_network_nonces", "17 * * * *", () => {
  try {
    const old = $app.findRecordsByFilter("peernonces", "created < {:s}", "", 5000, 0, { s: new DateTime(new Date(Date.now() - 3600000).toISOString()).string() });
    old.forEach((r) => $app.delete(r));
  } catch (err) { $app.logger().warn("nonce cleanup failed", "error", String(err)); }
});
