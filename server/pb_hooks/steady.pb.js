/// <reference path="../pb_data/types.d.ts" />
// Steady - API routes and record hooks.
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// PocketBase runs each handler in an isolated runtime: anything a handler needs must be
// required inside it. Keep to ES2015 syntax (no ?. or ??) for the goja engine.

/* =====================================================================
 * Public
 * ===================================================================== */

// App configuration: practice name, crisis lines, consent text.
routerAdd("GET", "/api/steady/config", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const brand = require(`${__hooks}/lib/brand.js`);
  const consent = brand.consent();
  // The national lines are always there, first. A practice can add its own after them (checked:
  // a label and a phone number), never replace or remove them.
  const crisis = [
    { label: "SADAG Suicide Crisis Line", number: "0800 567 567", hours: "24 hours, free" },
    { label: "Emergency services from a mobile", number: "112", hours: "24 hours" }
  ];
  const custom = s.env("STEADY_CRISIS_LINES_JSON", "");
  if (custom) {
    let extra = [];
    try { extra = JSON.parse(custom); } catch (_) { extra = []; }
    (Array.isArray(extra) ? extra : []).slice(0, 5).forEach((l) => {
      const label = s.core.str(l && l.label, 60);
      const number = s.core.str(l && l.number, 20);
      if (!label || !/^\+?[0-9][0-9 ()-]{2,19}$/.test(number)) return;
      if (crisis.some((c) => c.number.replace(/\D/g, "") === number.replace(/\D/g, ""))) return;
      crisis.push({ label: label, number: number, hours: s.core.str(l.hours, 40) });
    });
  }
  const b = brand.current();
  return e.json(200, {
    practiceName: b.name,
    // the practice's own look, installed on this server by OpenWorks IT (deploy/brand.sh)
    brand: brand.forConfig(b),
    crisisLines: crisis,
    crisisNotice: s.env("STEADY_CRISIS_NOTICE", "This app isn't monitored around the clock. If you need help now, call one of these numbers."),
    consentVersion: consent.version,
    consentText: consent.text,
    // patients are asked whether the practice may contact them about what they share (1.3.0)
    contactAsk: true,
    // Steady's own draft (or placeholders left): the practice still has to write its statement
    consentDraft: consent.draft,
    // "staff": clinicians and administrators sign in with a code from an authenticator app
    twoStep: s.env("STEADY_REQUIRE_2FA", "staff") === "off" ? "off" : "staff",
    // staff sign in only from devices they've linked with a code by email
    deviceLink: require(`${__hooks}/lib/devices.js`).required(),
    // the newest Android build on this server, so older copies can offer the update
    app: require(`${__hooks}/lib/dist.js`).appInfo(s.publicDir()),
    // the Steady community for clinicians and practice admins (docs/COMMUNITY.md): its
    // Community tab opens it, signed in through Steady; only when this server is set up for it
    // (lib/community.js)
    communityUrl: (require(`${__hooks}/lib/community.js`).config() || { forum: "" }).forum,
    // whether OpenWorks support opens it here: only on OpenWorks' own server, never a practice's
    communitySupport: !!(require(`${__hooks}/lib/community.js`).config() || {}).support
  });
});

// Invite QR codes point here. Android: Google Play, then scan again. iPhone: the App Store
// (the test server may give a TestFlight link in STEADY_IOS_URL), then scan again. Elsewhere
// (a computer): straight on to the web app with the code filled in.
routerAdd("GET", "/join", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const d = require(`${__hooks}/lib/dist.js`);
  const code = d.cleanCode((e.requestInfo().query || {}).invite);
  const ua = String(e.request.header.get("User-Agent") || "");
  const test = s.env("STEADY_TRACK", "main") === "test";
  const iphone = /iPhone|iPad|iPod/i.test(ua);
  if (!/Android/i.test(ua) && !iphone) return e.redirect(302, "/" + (code ? "?invite=" + code : ""));
  e.response.header().set("Cache-Control", "no-store");
  const b = require(`${__hooks}/lib/brand.js`).current();
  return e.html(200, d.joinPage({
    practice: b.name,
    logo: b.logo ? "/api/steady/brand/logo?v=" + encodeURIComponent(b.version) : "",
    code: code,
    app: d.appInfo(s.publicDir()),
    ios: iphone ? d.iosLink(s.env("STEADY_IOS_URL", ""), test) : "",
    test: test
  }));
});

// The practice's logo, from the brand folder on this server (deploy/brand.sh installs it).
routerAdd("GET", "/api/steady/brand/logo", (e) => {
  const brand = require(`${__hooks}/lib/brand.js`);
  const dir = $os.getenv("STEADY_BRAND_DIR") || "/pb/brand";
  if (!brand.current().logo) throw new NotFoundError("This server has no practice logo.");
  e.response.header().set("Content-Type", "image/png");
  // the address carries a version, so a new logo gets a new address
  e.response.header().set("Cache-Control", "public, max-age=86400");
  return e.fileFS($os.dirFS(dir), "logo.png");
});

// The test server's Android build, as an installable download. Everywhere else (since 1.2.5)
// a page saying Steady is on Google Play: copies installed from a practice's server before
// are offered an update that opens this.
routerAdd("GET", "/download/steady.apk", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  if (s.env("STEADY_TRACK", "main") !== "test") {
    e.response.header().set("Cache-Control", "no-store");
    return e.html(200, require(`${__hooks}/lib/dist.js`).storePage());
  }
  const dir = s.publicDir() + "/download";
  try { $os.stat(dir + "/steady.apk"); } catch (_) { throw new NotFoundError("No Android build on this server yet."); }
  e.response.header().set("Content-Type", "application/vnd.android.package-archive");
  e.response.header().set("Content-Disposition", "attachment; filename=\"steady.apk\"");
  e.response.header().set("Cache-Control", "no-cache");
  return e.fileFS($os.dirFS(dir), "steady.apk");
});

// A patient joins with the invite code their clinician gave them.
routerAdd("POST", "/api/steady/join", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const core = s.core;
  const b = s.body(e);
  const code = core.normaliseCode(b.code);
  const email = core.str(b.email, 200).toLowerCase();
  const name = core.str(b.name, 80);
  const password = typeof b.password === "string" ? b.password : "";

  if (code.length !== 8) throw s.badRequest("That invite code doesn't look right. It has 8 letters and numbers.");
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) throw s.badRequest("Please enter a valid email address.");
  if (!name) throw s.badRequest("Please enter your name.");
  if (password.length < 10) throw s.badRequest("Choose a password of at least 10 characters.");
  if (b.consent !== true) throw s.badRequest("Please read and accept the consent statement to continue.");

  let invite = null;
  try { invite = $app.findFirstRecordByFilter("invites", "code = {:c}", { c: code }); } catch (_) { invite = null; }
  if (!invite || invite.getString("usedBy") || s.toMs(invite, "expiresAt") < s.nowMs()) {
    throw s.badRequest("This invite code has expired or was already used. Ask your clinician for a new one.");
  }

  let user = null;
  let taken = false;
  try { $app.findAuthRecordByEmail("users", email); taken = true; } catch (_) { taken = false; }
  // the same answer whether or not the email has an account (it would say who is a patient)
  if (taken) throw s.badRequest("Steady couldn't set up an account with these details. If you already use Steady, sign in instead; otherwise ask the practice.");
  $app.runInTransaction((tx) => {
    // checked again inside the transaction: two people joining at once can't both use one code
    const inv = tx.findRecordById("invites", invite.id);
    if (inv.getString("usedBy") || s.toMs(inv, "expiresAt") < s.nowMs()) {
      throw s.badRequest("This invite code has expired or was already used. Ask your clinician for a new one.");
    }
    const users = tx.findCollectionByNameOrId("users");
    user = new Record(users);
    user.setEmail(email);
    user.setPassword(password);
    user.setVerified(false);
    user.set("name", name);
    user.set("role", "patient");
    user.set("clinician", invite.getString("clinician"));
    user.set("clinicianLabel", invite.getString("label"));
    user.set("active", true);
    user.set("consentAt", new DateTime());
    user.set("consentVersion", require(`${__hooks}/lib/brand.js`).consent().version);
    // "my practice may contact me about what I share in Steady" (an app before 1.3.0 doesn't ask:
    // left empty, and asked when the patient next opens a newer app)
    if (typeof b.contact === "boolean") {
      user.set("contactConsent", b.contact ? "yes" : "no");
      user.set("contactConsentAt", new DateTime());
    }
    const tz = Number(b.tzOffset);
    user.set("tzOffset", isFinite(tz) ? Math.max(-720, Math.min(840, Math.round(tz))) : 120);
    tx.save(user);
    inv.set("usedBy", user.id);
    inv.set("usedAt", new DateTime());
    tx.save(inv);
  });

  s.audit($app, e, "patient.join", "invite:" + invite.id, user.id);
  if (typeof b.contact === "boolean") s.audit($app, e, "consent.contact" + (b.contact ? "" : ".no"), "version:" + s.CONTACT_VERSION, user.id);
  // the "New invite: <name>" notice a colleague's invite left: now it's about this patient, so
  // it goes with the account if that is ever deleted
  try {
    $app.findRecordsByFilter("notifications", "recipient = {:c} && patient = '' && title = {:t}", "", 20, 0,
      { c: invite.getString("clinician"), t: "New invite: " + (invite.getString("label") || "a new patient") })
      .forEach((n) => { n.set("patient", user.id); $app.save(n); });
  } catch (_) { /* nothing to link */ }
  s.notify($app, {
    recipient: invite.getString("clinician"),
    kind: "system",
    patient: user.id,
    title: (invite.getString("label") || name) + " joined",
    body: (invite.getString("label") && invite.getString("label") !== name ? "They call themselves " + name + ". " : "") +
      "They used invite code " + core.formatCode(code) + ".",
    severity: "info"
  });
  return $apis.recordAuthResponse(e, user, "password");
});

/* =====================================================================
 * Clinician
 * ===================================================================== */

routerAdd("POST", "/api/steady/invites", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  return e.json(200, s.createInvite($app, e, e.auth.id, s.body(e).label));
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/overview", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const tz = e.auth.getInt("tzOffset");
  // psychiatrists may have thousands; s.patientSummaries keeps it to a few queries per 400
  // archived patients (no longer being seen) aren't on the list at all
  const patients = $app.findRecordsByFilter("users", "role = 'patient' && clinician = {:c} && active = true && careStatus != 'archived'", "name", 20000, 0, { c: e.auth.id });
  const out = s.patientSummaries($app, patients, tz);
  // colleagues' patients shared with this clinician (read only)
  const names = {};
  const shared = $app.findRecordsByFilter("users", "role = 'patient' && active = true && careStatus != 'archived' && sharedWith.id ?= {:c}", "name", 20000, 0, { c: e.auth.id });
  s.patientSummaries($app, shared, tz).forEach((row, i) => {
    row.shared = true;
    row.owner = s.clinicianName($app, shared[i].getString("clinician"), names);
    out.push(row);
  });
  // most in need of attention first: the most serious unreviewed flag or the RADR level, then
  // the most recent, then the name; patients marked stable at the bottom (core.attention)
  // who else sees each one (clinicians at other practices the patient said yes to), and who is
  // primary when that's one of them
  require(`${__hooks}/lib/links.js`).decorate($app, out, patients.concat(shared));
  s.core.sortByAttention(out);
  // a look at every patient on it (once a day each), written before the answer goes out
  s.auditOverview($app, e, out.map((row) => row.id));
  return e.json(200, { patients: out, generatedAt: s.nowMs() });
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/patients/{id}/summary", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const v = s.viewablePatient($app, e.auth.id, e.request.pathValue("id"));
  const p = v.patient;
  s.audit($app, e, "patient.summary", "user:" + p.id + (v.own ? "" : " shared"), p.id, true);
  const out = s.patientSummary($app, p, e.auth.getInt("tzOffset"));
  if (!v.own) { out.shared = true; out.owner = s.clinicianName($app, p.getString("clinician"), {}); }
  return e.json(200, out);
}, $apis.requireAuth());

// The clinician renames a patient on their own screens (the patient's own name is unchanged).
routerAdd("POST", "/api/steady/patients/{id}/label", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  p.set("clinicianLabel", s.core.str(s.body(e).label, 80));
  $app.save(p);
  s.audit($app, e, "patient.label", "user:" + p.id, p.id);
  return e.json(200, { id: p.id, name: s.displayName(p), selfName: p.getString("name") });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/patients/{id}/deactivate", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const p = s.ownPatient($app, e.auth.id, e.request.pathValue("id"));
  p.set("active", false);
  $app.save(p);
  const pending = $app.findRecordsByFilter("assignments", "patient = {:p} && status = 'pending'", "", 1000, 0, { p: p.id });
  pending.forEach((a) => { a.set("status", "cancelled"); $app.save(a); });
  s.audit($app, e, "patient.deactivate", "user:" + p.id, p.id);
  return e.json(200, { id: p.id, active: false });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/assignments/{id}/cancel", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  let a = null;
  try { a = $app.findRecordById("assignments", e.request.pathValue("id")); } catch (_) { a = null; }
  if (!a) throw new NotFoundError("Not found.");
  require(`${__hooks}/lib/links.js`).requireLocalPrimary($app, s.ownPatient($app, e.auth.id, a.getString("patient")));
  if (a.getString("status") !== "pending") throw s.badRequest("Only waiting activities can be cancelled.");
  a.set("status", "cancelled");
  $app.save(a);
  s.audit($app, e, "assignment.cancel", "assignment:" + a.id, a.getString("patient"));
  return e.json(200, { id: a.id, status: "cancelled" });
}, $apis.requireAuth());

// When a waiting questionnaire or exercise reaches the patient (and how often it repeats): a
// schedule (lib/schedule.js), or null for "now, and as before" with an optional preset repeat.
routerAdd("POST", "/api/steady/assignments/{id}/schedule", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  let a = null;
  try { a = $app.findRecordById("assignments", e.request.pathValue("id")); } catch (_) { a = null; }
  if (!a) throw new NotFoundError("Not found.");
  const p = s.ownPatient($app, e.auth.id, a.getString("patient"));
  require(`${__hooks}/lib/links.js`).requireLocalPrimary($app, p);
  if (a.getString("status") !== "pending") throw s.badRequest("Only waiting activities can be changed.");
  const b = s.body(e);
  const M = require(`${__hooks}/lib/meds.js`);
  M.applySchedule($app, a, p, b.schedule || null, { keepRepeat: !b.schedule });
  // without a time: how often it repeats, as before 1.5
  if (!b.schedule && s.core.REPEATS.indexOf(String(b.repeat || "")) >= 0) a.set("repeat", String(b.repeat));
  $app.save(a);
  s.audit($app, e, "assignment.schedule", "assignment:" + a.id + " " + M.scheduleWords(a), a.getString("patient"));
  return e.json(200, { id: a.id, repeat: a.getString("repeat"), availableFrom: s.toMs(a, "availableFrom") || null, schedule: s.readJson(a, "schedule") });
}, $apis.requireAuth());

/* ---------- instruments ---------- */

routerAdd("POST", "/api/steady/instruments", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const b = s.body(e);
  const v = s.core.validateInstrument(b.definition);
  if (!v.ok) throw s.badRequest("The questionnaire has problems that need fixing.", v.errors);
  try {
    $app.findFirstRecordByFilter("instruments", "key = {:k}", { k: v.def.key });
    throw s.badRequest("An instrument with the key '" + v.def.key + "' already exists. Choose another key.");
  } catch (err) {
    if (String(err).indexOf("already exists") >= 0) throw err;
  }
  v.def.licence.status = "custom";
  v.def.licence.name = v.def.licence.name || "Created by the practice";
  v.def.source = { name: "Created in Steady" };
  const rec = new Record($app.findCollectionByNameOrId("instruments"));
  rec.set("key", v.def.key);
  rec.set("name", v.def.name);
  rec.set("kind", v.def.kind);
  rec.set("definition", v.def);
  rec.set("licenceStatus", "custom");
  rec.set("builtin", false);
  rec.set("active", true);
  rec.set("createdBy", e.auth.id);
  $app.save(rec);
  s.audit($app, e, "instrument.create", "instrument:" + rec.id, "");
  return e.json(200, { id: rec.id, key: v.def.key });
}, $apis.requireAuth());

routerAdd("PUT", "/api/steady/instruments/{id}", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  let rec = null;
  try { rec = $app.findRecordById("instruments", e.request.pathValue("id")); } catch (_) { rec = null; }
  if (!rec || rec.getBool("builtin") || rec.getString("createdBy") !== e.auth.id) throw new NotFoundError("You can only edit questionnaires you created or imported.");
  const v = s.core.validateInstrument(s.body(e).definition);
  if (!v.ok) throw s.badRequest("The questionnaire has problems that need fixing.", v.errors);
  const old = s.readJson(rec, "definition") || {};
  v.def.key = rec.getString("key");
  v.def.licence = old.licence || v.def.licence;
  v.def.source = old.source || v.def.source;
  rec.set("name", v.def.name);
  rec.set("kind", v.def.kind);
  rec.set("definition", v.def);
  $app.save(rec);
  s.audit($app, e, "instrument.update", "instrument:" + rec.id, "");
  return e.json(200, { id: rec.id });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/instruments/{id}/archive", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  let rec = null;
  try { rec = $app.findRecordById("instruments", e.request.pathValue("id")); } catch (_) { rec = null; }
  if (!rec || rec.getBool("builtin") || rec.getString("createdBy") !== e.auth.id) throw new NotFoundError("You can only archive questionnaires you created or imported.");
  rec.set("active", false);
  $app.save(rec);
  s.audit($app, e, "instrument.archive", "instrument:" + rec.id, "");
  return e.json(200, { id: rec.id, active: false });
}, $apis.requireAuth());

// The practice confirms it may use an instrument whose licence needed checking.
routerAdd("POST", "/api/steady/instruments/{id}/licence", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const b = s.body(e);
  let rec = null;
  try { rec = $app.findRecordById("instruments", e.request.pathValue("id")); } catch (_) { rec = null; }
  if (!rec) throw new NotFoundError("Not found.");
  if (rec.getString("licenceStatus") === "blocked") throw s.badRequest("This instrument is marked as copyright protected and can't be cleared here.");
  if (b.confirm !== true) throw s.badRequest("Tick the confirmation to clear this instrument for use.");
  rec.set("licenceStatus", "cleared");
  rec.set("licenceConfirmedBy", e.auth.id);
  rec.set("licenceConfirmedAt", new DateTime());
  $app.save(rec);
  s.audit($app, e, "instrument.licence.confirm", "instrument:" + rec.id, "");
  return e.json(200, { id: rec.id, licenceStatus: "cleared" });
}, $apis.requireAuth());

routerAdd("GET", "/api/steady/reproschema/catalog", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const { REPROSCHEMA_CATALOG } = require(`${__hooks}/lib/instruments.js`);
  const out = REPROSCHEMA_CATALOG.map((c) => {
    let imported = false;
    try { $app.findFirstRecordByFilter("instruments", "key = {:k}", { k: "rs-" + c.activity.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "") }); imported = true; } catch (_) { imported = false; }
    return { activity: c.activity, label: c.label, status: c.status, imported: imported };
  });
  return e.json(200, { source: "https://github.com/ReproNim/reproschema-library", items: out });
}, $apis.requireAuth());

// Import from a Steady JSON file, a FHIR Questionnaire, or the ReproSchema library.
routerAdd("POST", "/api/steady/instruments/import", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const core = s.core;
  s.requireRole(e, "clinician");
  const b = s.body(e);
  let raw;
  let status = "review";

  if (b.format === "steady") {
    raw = b.data;
    if (b.ownWork === true) status = "custom";
  } else if (b.format === "fhir") {
    try { raw = core.fromFhirQuestionnaire(b.data); } catch (err) { throw s.badRequest(String(err.message || err)); }
  } else if (b.format === "reproschema") {
    const activity = core.str(b.activity, 80);
    if (!/^[A-Za-z0-9_.-]+$/.test(activity)) throw s.badRequest("Unknown activity name.");
    const { REPROSCHEMA_CATALOG } = require(`${__hooks}/lib/instruments.js`);
    const known = REPROSCHEMA_CATALOG.filter((c) => c.activity === activity)[0];
    if (known && known.status === "blocked") throw s.badRequest("This instrument is marked as copyright protected in the library and can't be imported.");

    const repo = s.env("STEADY_REPROSCHEMA_REPO", "ReproNim/reproschema-library");
    const branch = s.env("STEADY_REPROSCHEMA_BRANCH", "main");
    const listing = $http.send({
      url: "https://api.github.com/repos/" + repo + "/contents/activities/" + activity + "?ref=" + branch,
      headers: { "Accept": "application/vnd.github+json", "User-Agent": "steady-server" },
      timeout: 20
    });
    let files = null;
    try { files = JSON.parse(toString(listing.body)); } catch (_) { files = null; }
    if (listing.statusCode !== 200 || !Array.isArray(files)) throw s.badRequest("Couldn't find '" + activity + "' in the ReproSchema library.");
    const schemaFile = files.filter((f) => f.type === "file" && /_schema$/i.test(f.name))[0];
    if (!schemaFile) throw s.badRequest("'" + activity + "' has no activity schema file.");

    const base = "https://raw.githubusercontent.com/" + repo + "/" + branch + "/activities/" + activity + "/";
    let loads = 0;
    const load = (rel) => {
      if (++loads > 300) throw new Error("Too many files in this activity.");
      if (rel.indexOf("..") === 0 || /^[a-z]+:/i.test(rel)) throw new Error("Unexpected path " + rel);
      const res = $http.send({ url: base + rel.split("/").map(encodeURIComponent).join("/"), headers: { "User-Agent": "steady-server" }, timeout: 20 });
      if (res.statusCode !== 200) throw new Error("Couldn't load " + rel + " (" + res.statusCode + ")");
      return JSON.parse(toString(res.body));
    };
    try {
      raw = core.fromReproSchema(activity, load(schemaFile.name), load, core.str(b.language, 10) || "en");
    } catch (err) {
      throw s.badRequest("Import failed: " + String(err.message || err));
    }
    if (known && known.status === "public") raw.licence.name = "Listed as free to use. Confirm before sending.";
  } else {
    throw s.badRequest("format must be 'steady', 'fhir' or 'reproschema'.");
  }

  const v = core.validateInstrument(raw);
  if (!v.ok) throw s.badRequest("The imported questionnaire has problems.", v.errors);
  if (b.key) v.def.key = core.str(b.key, 60).toLowerCase();
  try {
    $app.findFirstRecordByFilter("instruments", "key = {:k}", { k: v.def.key });
    throw s.badRequest("'" + v.def.name + "' is already in your library (key " + v.def.key + ").");
  } catch (err) {
    if (String(err).indexOf("already in your library") >= 0) throw err;
  }
  v.def.licence.status = status;
  const rec = new Record($app.findCollectionByNameOrId("instruments"));
  rec.set("key", v.def.key);
  rec.set("name", v.def.name);
  rec.set("kind", v.def.kind);
  rec.set("definition", v.def);
  rec.set("licenceStatus", status);
  rec.set("builtin", false);
  rec.set("active", true);
  rec.set("createdBy", e.auth.id);
  $app.save(rec);
  s.audit($app, e, "instrument.import", b.format + ":" + v.def.key, "");
  return e.json(200, { id: rec.id, key: v.def.key, name: v.def.name, items: v.def.items.length, licenceStatus: status });
}, $apis.requireAuth(), $apis.bodyLimit(1024 * 1024)); // a FHIR or Steady file

/* =====================================================================
 * Patient
 * ===================================================================== */

routerAdd("POST", "/api/steady/assignments/{id}/complete", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const core = s.core;
  s.requireRole(e, "patient");
  let a = null;
  try { a = $app.findRecordById("assignments", e.request.pathValue("id")); } catch (_) { a = null; }
  if (!a || a.getString("patient") !== e.auth.id) throw new NotFoundError("Not found.");
  const b0 = s.body(e);
  const cid = s.clientId(b0.clientId);
  // sent again from the app's outbox: it's here already
  if (cid && a.getString("status") === "done" && a.getString("completionId") === cid) return e.json(200, { id: a.id, status: "done", duplicate: true });
  if (a.getString("status") === "cancelled") throw s.badRequest("Your clinician withdrew this one, so your answers weren't sent.");
  if (a.getString("status") !== "pending") throw s.badRequest("This one is already done.");
  const now = s.nowMs();
  // when the patient finished it, if it waited on the phone
  const wait = s.waited(b0.waited);
  if (wait < 0) throw s.badRequest("These answers waited on the phone for more than " + s.MAX_WAIT_DAYS + " days, so they weren't sent.");
  const answered = now - wait;
  const avail = s.toMs(a, "availableFrom");
  if (avail && avail > now) throw s.badRequest("This isn't available yet.");

  const inst = s.instrumentDef($app, a.getString("instrument"));
  const def = inst.def;
  const b = s.body(e);
  let result;
  let score = null;
  if (def.kind === "questionnaire") {
    const v = core.validateAnswers(def, b.answers);
    if (!v.ok) throw s.badRequest("Some answers are missing or invalid.", v.errors);
    result = { answers: v.answers, version: def.version };
    score = core.scoreAnswers(def, v.answers);
  } else {
    result = core.validateExerciseResult(def, b.result);
  }

  a.set("status", "done");
  a.set("completedAt", s.dateValue(answered));
  a.set("completionId", cid);
  a.set("result", result);
  if (score) a.set("score", score);
  $app.save(a);

  // the next one: at the schedule's next time (1.5), or the start of the next day, week or month
  const sch = s.readJson(a, "schedule");
  const next = sch && sch.times ? require(`${__hooks}/lib/schedule.js`).nextSlot(sch, answered, e.auth.getInt("tzOffset") || 120)
    : core.nextAvailable(a.getString("repeat"), answered, e.auth.getInt("tzOffset"));
  if (next) {
    const n = new Record($app.findCollectionByNameOrId("assignments"));
    n.set("patient", a.getString("patient"));
    n.set("clinician", a.getString("clinician"));
    n.set("instrument", a.getString("instrument"));
    n.set("status", "pending");
    n.set("note", a.getString("note"));
    n.set("repeat", a.getString("repeat"));
    n.set("byName", a.getString("byName"));
    n.set("availableFrom", s.dateValue(next));
    if (sch && sch.times) n.set("schedule", sch);
    $app.save(n);
  }

  let detail = "Exercise finished";
  if (score) {
    detail = "Score " + score.total + "/" + score.max + (score.band ? " · " + score.band : "");
    if (score.flags.length) detail += " · " + score.flags.map((f) => f.label).join(", ");
  } else if (result && result.seconds) {
    detail = "Exercise finished in " + Math.round(result.seconds / 60) + " min";
  }
  s.notify($app, {
    recipient: e.auth.getString("clinician") || a.getString("clinician"),
    kind: "completed",
    patient: e.auth.id,
    assignment: a.id,
    title: s.displayName(e.auth) + " completed " + def.name,
    body: detail + s.lateNote(answered, now),
    severity: score ? score.severity : "none"
  });
  return e.json(200, { id: a.id, status: "done" });
}, $apis.requireAuth());

// A patient starts an exercise on their own (questionnaires are only sent by clinicians).
routerAdd("POST", "/api/steady/self-start", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  const b = s.body(e);
  const cid = s.clientId(b.clientId);
  if (cid) {
    const dup = $app.findRecordsByFilter("assignments", "patient = {:p} && completionId = {:c}", "", 1, 0, { p: e.auth.id, c: cid });
    if (dup.length) return e.json(200, { id: dup[0].id, duplicate: true });
  }
  const now = s.nowMs();
  const wait = s.waited(b.waited);
  if (wait < 0) throw s.badRequest("This waited on the phone for more than " + s.MAX_WAIT_DAYS + " days, so it wasn't sent.");
  const answered = now - wait;
  const inst = s.instrumentDef($app, s.core.str(b.instrument, 30));
  if (inst.def.kind !== "exercise" || !s.sendable(inst.rec)) throw s.badRequest("Only exercises can be started from the app.");
  // a clinician's own exercise only once it has been sent to this patient (it may be
  // written for one person); the built-in ones for everyone
  if (!inst.rec.getBool("builtin")) {
    let sent = [];
    try { sent = $app.findRecordsByFilter("assignments", "patient = {:p} && instrument = {:i}", "", 1, 0, { p: e.auth.id, i: inst.rec.id }); } catch (_) { sent = []; }
    if (!sent.length) throw new NotFoundError("Not found.");
  }
  const clinician = e.auth.getString("clinician");
  const rec = new Record($app.findCollectionByNameOrId("assignments"));
  rec.set("patient", e.auth.id);
  rec.set("clinician", clinician);
  rec.set("instrument", inst.rec.id);
  rec.set("status", "done");
  rec.set("selfStarted", true);
  rec.set("repeat", "once");
  rec.set("completedAt", s.dateValue(answered));
  rec.set("completionId", cid);
  rec.set("result", s.core.validateExerciseResult(inst.def, b.result));
  $app.save(rec);
  if (clinician) {
    s.notify($app, {
      recipient: clinician,
      kind: "completed",
      patient: e.auth.id,
      assignment: rec.id,
      title: s.displayName(e.auth) + " did " + inst.def.name,
      body: "Started by the patient" + s.lateNote(answered, now),
      severity: "none",
      push: false
    });
  }
  return e.json(200, { id: rec.id });
}, $apis.requireAuth());

/* =====================================================================
 * Consent and acknowledgements
 * ===================================================================== */

// kind "privacy": anyone acknowledges the privacy notice shown on first launch.
// kind "wearable": a patient agrees (or stops agreeing) to share watch data.
// kind "consent": a patient agrees to the practice's consent statement as it stands now (the
// practice changed it after they joined); only the current version can be agreed to.
routerAdd("POST", "/api/steady/consent", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  if (!e.auth) throw new UnauthorizedError("Please sign in.");
  if (!e.auth.getBool("active")) throw new ForbiddenError("This account has been stopped. Please contact the practice.");
  if (e.auth.getBool("mustChangePassword")) throw new ForbiddenError("Please choose a new password first.");
  const b = s.body(e);
  const version = s.core.str(b.version, 40);
  if (!version) throw s.badRequest("version is required.");
  const user = $app.findRecordById("users", e.auth.id);
  if (b.kind === "privacy") {
    user.set("privacyNoticeAt", new DateTime());
    user.set("privacyNoticeVersion", version);
  } else if (b.kind === "wearable") {
    if (user.getString("role") !== "patient") throw s.badRequest("Only patients connect a watch.");
    if (b.accepted === true) {
      user.set("wearableConsentAt", new DateTime());
      user.set("wearableConsentVersion", version);
    } else {
      user.set("wearableConsentAt", "");
      user.set("wearableConsentVersion", "");
    }
  } else if (b.kind === "consent") {
    if (user.getString("role") !== "patient") throw s.badRequest("Only patients agree to the practice's consent statement.");
    if (version !== require(`${__hooks}/lib/brand.js`).consent().version) {
      throw s.badRequest("The consent statement has changed again. Close Steady, open it again and read the new one.");
    }
    user.set("consentAt", new DateTime());
    user.set("consentVersion", version);
  } else if (b.kind === "contact") {
    // "my practice may contact me about what I share in Steady": yes or no, changeable in Settings
    if (user.getString("role") !== "patient") throw s.badRequest("Only patients are asked this.");
    if (typeof b.accepted !== "boolean") throw s.badRequest("accepted must be true or false.");
  } else {
    throw s.badRequest("kind must be 'privacy', 'wearable', 'consent' or 'contact'.");
  }
  // the contact question goes with the consent statement (or on its own)
  const contact = (b.kind === "consent" && typeof b.contact === "boolean") ? b.contact : (b.kind === "contact" ? b.accepted : null);
  if (contact !== null) {
    user.set("contactConsent", contact ? "yes" : "no");
    user.set("contactConsentAt", new DateTime());
  }
  $app.save(user);
  if (b.kind !== "contact") {
    const what = b.kind === "consent" ? "statement" : b.kind + (b.kind === "wearable" && b.accepted !== true ? ".withdrawn" : "");
    s.audit($app, e, "consent." + what, "version:" + version, user.getString("role") === "patient" ? user.id : "");
  }
  if (contact !== null) s.audit($app, e, "consent.contact" + (contact ? "" : ".no"), "version:" + s.CONTACT_VERSION, user.id);
  return e.json(200, { kind: b.kind, version: version, accepted: b.kind === "contact" ? b.accepted === true : (b.kind !== "wearable" || b.accepted === true) });
}, $apis.requireAuth());

/* =====================================================================
 * Wearable data
 * ===================================================================== */

// The patient's phone uploads one summary per day. Values are merged into that day's record.
routerAdd("POST", "/api/steady/biometrics", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const w = require(`${__hooks}/lib/wearable.js`);
  s.requireRole(e, "patient");
  if (s.toMs(e.auth, "wearableConsentAt") === 0) throw new ForbiddenError("Watch data sharing isn't switched on for this account.");
  const b = s.body(e);
  const days = Array.isArray(b.days) ? b.days : [];
  if (!days.length) throw s.badRequest("No days to save.");
  if (days.length > 120) throw s.badRequest("Send at most 120 days at a time.");
  const platform = b.platform === "ios" ? "ios" : "android";
  const today = w.localDay(s.nowMs(), e.auth.getInt("tzOffset"));
  const col = $app.findCollectionByNameOrId("biometrics");
  let saved = 0;
  const errors = [];
  const dropped = {};
  days.forEach((d) => {
    const c = w.cleanDay(d, today, 400);
    if (!c.ok) { errors.push(c.error); return; }
    c.dropped.forEach((k) => { dropped[k] = (dropped[k] || 0) + 1; });
    if (!Object.keys(c.values).length) return;
    let rec = null;
    try { rec = $app.findFirstRecordByFilter("biometrics", "patient = {:p} && day = {:d}", { p: e.auth.id, d: c.day }); } catch (_) { rec = null; }
    let merged = c.values;
    if (rec) {
      const old = s.readJson(rec, "values") || {};
      merged = Object.assign({}, old, c.values);
    } else {
      rec = new Record(col);
      rec.set("patient", e.auth.id);
      rec.set("day", c.day);
    }
    rec.set("values", merged);
    rec.set("platform", platform);
    rec.set("source", s.core.str(b.source, 80));
    rec.set("algorithm", s.core.str(b.algorithm, 20));
    $app.save(rec);
    saved++;
  });
  // the patient's latest RADR day, for the order of their clinician's list
  if (saved) {
    try { require(`${__hooks}/lib/radr_data.js`).refreshLatest($app, $app.findRecordById("users", e.auth.id)); } catch (err) {
      $app.logger().warn("steady: radr refresh failed", "error", String(err));
    }
  }
  return e.json(200, { saved: saved, errors: errors.slice(0, 10), dropped: dropped });
}, $apis.requireAuth());

// Clinician view: daily values plus the patient's own normal range for each day.
routerAdd("GET", "/api/steady/patients/{id}/biometrics", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const w = require(`${__hooks}/lib/wearable.js`);
  s.requireRole(e, "clinician");
  const p = s.viewablePatient($app, e.auth.id, e.request.pathValue("id")).patient;
  const out = w.view($app, s, p, e.requestInfo().query || {});
  s.audit($app, e, "patient.biometrics", "user:" + p.id + " " + out.from + ".." + out.to, p.id, true);
  return e.json(200, out);
}, $apis.requireAuth());

// The patient's own watch data (1.2.4): the daily summaries they shared, as their clinician
// sees them. Only their own; what was shared stays theirs to see after they stop sharing.
routerAdd("GET", "/api/steady/me/biometrics", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const w = require(`${__hooks}/lib/wearable.js`);
  s.requireRole(e, "patient");
  const p = $app.findRecordById("users", e.auth.id);
  return e.json(200, w.view($app, s, p, e.requestInfo().query || {}));
}, $apis.requireAuth());

/* =====================================================================
 * Record hooks
 * ===================================================================== */

onRecordCreateRequest((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "clinician");
  const r = e.record;
  const p = s.ownPatient(e.app, e.auth.id, r.getString("patient"));
  // while a clinician at another practice is primary, only they send things (lib/links.js)
  require(`${__hooks}/lib/links.js`).requireLocalPrimary(e.app, p);
  let inst = null;
  try { inst = e.app.findRecordById("instruments", r.getString("instrument")); } catch (_) { inst = null; }
  if (!inst) throw s.badRequest("Choose something to send.");
  if (!s.sendable(inst)) throw s.badRequest("This instrument isn't cleared for use yet. Confirm its licence in the library first.");
  r.set("clinician", e.auth.id);
  r.set("status", "pending");
  r.set("result", null);
  r.set("score", null);
  r.set("completionId", "");
  r.set("completedAt", "");
  r.set("selfStarted", false);
  r.set("byName", "");
  if (!r.getString("repeat")) r.set("repeat", "once");
  r.set("note", s.core.str(r.getString("note"), 280));
  // when it reaches them: a time of day or a custom frequency (1.5), or as soon as it's sent
  require(`${__hooks}/lib/meds.js`).applySchedule(e.app, r, p, s.readJson(r, "schedule"));
  e.next();
  s.audit(e.app, e, "assignment.create", "assignment:" + r.id, r.getString("patient"));
}, "assignments");

onRecordAfterCreateSuccess((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const r = e.record;
  if (r.getString("status") === "pending") {
    const avail = s.toMs(r, "availableFrom");
    if (!avail || avail <= s.nowMs()) {
      let name = "something new";
      try { name = e.app.findRecordById("instruments", r.getString("instrument")).getString("name"); } catch (_) { /* keep generic */ }
      s.notify(e.app, {
        recipient: r.getString("patient"),
        kind: "assigned",
        assignment: r.id,
        title: "From your clinician",
        body: name + (r.getString("note") ? ": " + r.getString("note") : ""),
        severity: "none"
      });
    }
  }
  e.next();
}, "assignments");

onRecordCreateRequest((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  s.requireRole(e, "patient");
  const r = e.record;
  const v = s.core.validateCheckin({
    mood: r.getInt("mood"), anxiety: r.getInt("anxiety"), sleep: r.getInt("sleep"), energy: r.getInt("energy"), note: r.getString("note")
  });
  if (!v.ok) throw s.badRequest("Please answer all four questions.", v.errors);
  if (!e.auth.getString("clinician")) throw s.badRequest("Your account isn't linked to a clinician yet.");
  // from the app's outbox: the phone's own id (sent twice, stored once) and how long it waited
  const cid = s.clientId(r.getString("clientId"));
  if (r.getString("clientId") && !cid) throw s.badRequest("That check-in's id isn't one the app makes.");
  if (cid) {
    const dup = e.app.findRecordsByFilter("checkins", "patient = {:p} && clientId = {:c}", "", 1, 0, { p: e.auth.id, c: cid });
    if (dup.length) return e.json(200, { id: dup[0].id, duplicate: true });
  }
  const wait = s.waited((e.requestInfo().body || {}).waited);
  if (wait < 0) throw s.badRequest("This check-in waited on the phone for more than " + s.MAX_WAIT_DAYS + " days, so it wasn't saved.");
  r.set("clientId", cid);
  r.set("answeredAt", wait ? s.dateValue(s.nowMs() - wait) : "");
  r.set("patient", e.auth.id);
  r.set("note", v.value.note);
  e.next();
}, "checkins");

onRecordAfterCreateSuccess((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const r = e.record;
  let patient = null;
  try { patient = e.app.findRecordById("users", r.getString("patient")); } catch (_) { patient = null; }
  if (patient && patient.getString("clinician")) {
    const recent = e.app.findRecordsByFilter("checkins", "patient = {:p}", "-created", 3, 0, { p: patient.id });
    const lowRun = recent.length === 3 && recent.every((c) => c.getInt("mood") <= 2);
    // archived patients (no longer being seen) don't buzz their clinician's phone
    const archived = patient.getString("careStatus") === "archived";
    s.notify(e.app, {
      push: !archived,
      recipient: patient.getString("clinician"),
      kind: "checkin",
      patient: patient.id,
      title: s.displayName(patient) + " checked in",
      body: "Mood " + r.getInt("mood") + "/5 · Anxiety " + r.getInt("anxiety") + "/5" + (lowRun ? " · low mood in the last 3 check-ins" : "") +
        s.lateNote(s.toMs(r, "answeredAt"), s.toMs(r, "created") || s.nowMs()),
      severity: lowRun ? "warn" : (r.getInt("mood") <= 1 ? "info" : "none")
    });
  }
  e.next();
}, "checkins");

// Access logging: record each time a clinician reads patient data. Written from the records
// actually returned (one row, with each patient in it), before the answer goes out, and if a row can't be
// written the read is refused: the filter's text is never trusted to say whose data it was.
// Notifications count: a clinician's carry the patient's name and mood and anxiety ratings.
onRecordsListRequest((e) => {
  if (e.auth && e.auth.getString("role") === "clinician") {
    const s = require(`${__hooks}/lib/server.js`);
    const info = e.requestInfo();
    const filter = (info.query && info.query.filter) || "";
    // which fields were filtered on, not the values (the audit report is read by the practice admin)
    const fields = {};
    String(filter).replace(/([A-Za-z_][A-Za-z0-9_.]*)\s*(\?)?(=|!=|>=|<=|>|<|~|!~)/g, (x, f) => { fields[f] = true; return x; });
    const target = Object.keys(fields).length ? "filter: " + Object.keys(fields).sort().join(",") : "";
    const seen = {};
    (e.records || []).forEach((r) => { const p = r ? r.getString("patient") : ""; if (p) seen[p] = (seen[p] || 0) + 1; });
    const ids = Object.keys(seen);
    const rows = ids.reduce((n, p) => n + seen[p], 0);
    // one row for the list, with the patients in it
    s.auditMany(e.app, e, "list." + e.collection.name, ids.length ? (target ? target + " " : "") + "rows:" + rows : target, ids, true);
  }
  e.next();
}, "checkins", "assignments", "biometrics", "notifications");

onRecordViewRequest((e) => {
  if (e.auth && e.auth.getString("role") === "clinician") {
    const s = require(`${__hooks}/lib/server.js`);
    s.audit(e.app, e, "view." + e.collection.name, e.collection.name + ":" + e.record.id, e.record.getString("patient"), true);
  }
  e.next();
}, "checkins", "assignments", "biometrics", "notifications");

// Live updates carry the same records: each one a clinician receives is logged too.
onRecordEnrich((e) => {
  const info = e.requestInfo;
  const auth = info ? info.auth : null;
  if (info && info.context === "realtime" && auth && !auth.isSuperuser() && auth.getString("role") === "clinician") {
    const s = require(`${__hooks}/lib/server.js`);
    s.audit(e.app, { auth: auth }, "live." + e.record.collection().name, e.record.collection().name + ":" + e.record.id, e.record.getString("patient"), true);
  }
  e.next();
}, "checkins", "assignments", "biometrics", "notifications");

/* ---------- accounts and devices ---------- */

// Stopping an account (by a clinician or in the dashboard) signs it out everywhere:
// a new token key makes every token issued before it invalid.
onRecordUpdate((e) => {
  const r = e.record;
  const before = r.original();
  if (before && before.getBool("active") && !r.getBool("active")) r.refreshTokenKey();
  e.next();
}, "users");

// Push registrations: check the shape (an APNs or a Firebase token) and hand over a phone's
// token to whoever signed in on it last.
onRecordCreateRequest((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  if (!e.auth || !e.auth.getBool("active")) throw new ForbiddenError("Please sign in.");
  const r = e.record;
  const err = s.core.validateDeviceToken(r.getString("provider"), r.getString("token"));
  if (err) throw s.badRequest(err);
  r.set("user", e.auth.id);
  const others = e.app.findRecordsByFilter("devices", "token = {:t}", "", 10, 0, { t: r.getString("token") });
  others.forEach((d) => { try { e.app.delete(d); } catch (_) { /* gone */ } });
  e.next();
}, "devices");

onRecordUpdateRequest((e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const r = e.record;
  const err = s.core.validateDeviceToken(r.getString("provider"), r.getString("token"));
  if (err) throw s.badRequest(err);
  e.next();
}, "devices");

// A name someone types for themselves: no control or invisible characters (they can make it
// read as someone else's, or break the clinician's exports), at most 80 characters.
onRecordUpdateRequest((e) => {
  const core = require(`${__hooks}/lib/core.js`);
  const name = e.record.getString("name");
  const clean = core.str(name, 80);
  if (clean !== name) e.record.set("name", clean);
  if (!clean && e.record.getString("role") === "patient") throw new BadRequestError("Please enter a name.");
  e.next();
}, "users");

/* =====================================================================
 * Server updates (for clinicians marked serverAdmin; the work is done on the
 * server by deploy/ctl/steady-ctl.sh, which this only leaves a request for)
 * ===================================================================== */

routerAdd("GET", "/api/steady/system", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const d = require(`${__hooks}/lib/dist.js`);
  s.requireServerAdmin(e);
  const status = d.ctlStatus(s.ctlDir());
  return e.json(200, { managed: !!status, pending: d.ctlPending(s.ctlDir()), status: status, app: d.appInfo(s.publicDir()) });
}, $apis.requireAuth());

routerAdd("POST", "/api/steady/system/request", (e) => {
  const s = require(`${__hooks}/lib/server.js`);
  const d = require(`${__hooks}/lib/dist.js`);
  s.requireServerAdmin(e);
  const action = s.body(e).action;
  if (action !== "check" && action !== "update") throw s.badRequest("action must be 'check' or 'update'.");
  if (!d.ctlStatus(s.ctlDir())) throw s.badRequest("Updates from the app aren't set up on this server yet (deploy/ctl/install.sh).");
  try {
    d.ctlRequest(s.ctlDir(), action);
  } catch (err) {
    throw s.badRequest("Steady can't leave the request for the server. Run deploy/ctl/install.sh again.");
  }
  s.audit($app, e, "system." + action, "", "");
  return e.json(200, { pending: action });
}, $apis.requireAuth());

/* =====================================================================
 * Start-up
 * ===================================================================== */

// The header that carries the visitor's address depends on where this server runs (Caddy:
// X-Forwarded-For; a Cloudflare tunnel: Cf-Connecting-Ip). Data moved from one setup to
// another keeps the old setting, so line it up with this deployment on every start.
onBootstrap((e) => {
  e.next();
  const header = $os.getenv("STEADY_TRUSTED_PROXY_HEADER");
  if (!header) return;
  const settings = e.app.settings();
  const current = settings.trustedProxy.headers || [];
  if (current.length === 1 && current[0] === header) return;
  settings.trustedProxy.headers = [header];
  settings.trustedProxy.useLeftmostIP = false;
  e.app.save(settings);
  e.app.logger().info("steady: trusted proxy header set to " + header);
});

/* =====================================================================
 * Scheduled jobs (cron runs in UTC)
 * ===================================================================== */

// 05:00 UTC (07:00 SAST): nudge patients whose repeating activities became available.
cronAdd("steady_due_today", "0 5 * * *", () => {
  const s = require(`${__hooks}/lib/server.js`);
  const now = s.nowMs();
  const due = $app.findRecordsByFilter(
    "assignments",
    "status = 'pending' && availableFrom != '' && availableFrom <= {:now} && availableFrom > {:since}",
    "", 5000, 0,
    { now: s.dateValue(now).string(), since: s.dateValue(now - s.core.DAY).string() }
  );
  const seen = {};
  due.forEach((a) => {
    const p = a.getString("patient");
    // those with a time of their own are told at that time (steady_reminders)
    if (s.readJson(a, "schedule")) return;
    if (seen[p]) return;
    seen[p] = true;
    s.notify($app, { recipient: p, kind: "assigned", assignment: a.id, title: "Ready for today", body: "You have something to do today.", severity: "none" });
  });
});

// Every minute: daily check-in reminders that are due, in each patient's own time zone.
cronAdd("steady_reminders", "* * * * *", () => {
  const s = require(`${__hooks}/lib/server.js`);
  try {
    require(`${__hooks}/lib/reminders.js`).run($app, s.nowMs());
  } catch (err) {
    $app.logger().warn("steady: reminders failed", "error", String(err));
  }
  // questionnaires and exercises sent for a time of day, and medication reminders (1.5)
  try {
    const M = require(`${__hooks}/lib/meds.js`);
    M.deliverScheduled($app, s.nowMs());
    M.run($app, s.nowMs());
  } catch (err) {
    $app.logger().warn("steady: scheduled reminders failed", "error", String(err));
  }
});

// 02:30 UTC daily: tidy up old notifications and stale devices. Audit log is kept.
cronAdd("steady_cleanup", "30 2 * * *", () => {
  const s = require(`${__hooks}/lib/server.js`);
  const now = s.nowMs();
  const days = Number(s.env("STEADY_NOTIFICATION_RETENTION_DAYS", "90"));
  const old = $app.findRecordsByFilter("notifications", "created < {:t}", "", 5000, 0, { t: s.dateValue(now - days * s.core.DAY).string() });
  old.forEach((n) => { try { $app.delete(n); } catch (_) { /* ignore */ } });
  const stale = $app.findRecordsByFilter("devices", "updated < {:t}", "", 5000, 0, { t: s.dateValue(now - 120 * s.core.DAY).string() });
  stale.forEach((d) => { try { $app.delete(d); } catch (_) { /* ignore */ } });
  // device links nobody finished, and old wrong-try counts
  try {
    $app.findRecordsByFilter("devicelinks", "expiresAt < {:t}", "", 5000, 0, { t: s.dateValue(now - s.core.DAY).string() })
      .forEach((d) => { try { $app.delete(d); } catch (_) { /* ignore */ } });
  } catch (_) { /* no device links on this server */ }
  try { require(`${__hooks}/lib/signin.js`).prune($app); } catch (_) { /* ignore */ }
});

// A patient's request to delete their account: the practice has 30 days. Its clinician is
// reminded after 7 and 21 days, and the master clinicians from day 25, so it isn't forgotten.
cronAdd("steady_deletion_reminders", "40 6 * * *", () => {
  const s = require(`${__hooks}/lib/server.js`);
  const D = require(`${__hooks}/lib/deletion.js`);
  const now = s.nowMs();
  let waiting = [];
  try { waiting = $app.findRecordsByFilter("users", "role = 'patient' && deletionRequestedAt != ''", "", 2000, 0); } catch (_) { return; }
  waiting.forEach((p) => {
    const day = Math.floor((now - s.toMs(p, "deletionRequestedAt")) / s.core.DAY);
    const left = D.DAYS - day;
    let to = [];
    if (day === 7 || day === 21) to = D.practiceContacts($app, p);
    if (day >= 25) to = $app.findRecordsByFilter("users", "role = 'clinician' && master = true && active = true", "", 20, 0).map((m) => m.id);
    to.forEach((id) => s.notify($app, {
      recipient: id, kind: "system", patient: p.id, severity: "warn",
      title: left > 0 ? "Account deletion due in " + left + " day" + (left === 1 ? "" : "s") : "Account deletion overdue",
      body: s.displayName(p) + " asked to delete their Steady account " + day + " days ago. Export what belongs in your clinical records, then delete the account on their page."
    }));
  });
});
