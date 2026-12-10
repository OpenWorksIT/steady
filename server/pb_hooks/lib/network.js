/*
 * Steady - the practices' servers that may talk to each other (docs/SHARING.md).
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * OpenWorks' fleet view only introduces servers: it tells each one its own id and, for every
 * other practice in the same network (live practices with live practices, test servers with test
 * servers), its address and a key the two of them share. Patient data never passes through
 * OpenWorks: a server calls the other directly, over HTTPS, and signs each request with the key
 * it shares with that server (HMAC-SHA256 over who, to whom, which route, when, a one-time nonce
 * and the payload). The receiving server checks the signature, that it's addressed to itself,
 * that it's no more than five minutes old, and that the nonce is new.
 *
 * Keep to ES2015 for goja; PocketBase globals only inside functions.
 */

var WINDOW = 5 * 60 * 1000;
var ID = /^[a-z0-9][a-z0-9-]{0,39}$/;
var HTTPS = /^https:\/\/[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(:[0-9]{1,5})?$/;

function stored(app) {
  try {
    var r = app.findFirstRecordByData("settings", "key", "network");
    var v = JSON.parse(r.getString("value") || "null");
    return v && typeof v === "object" && !Array.isArray(v) ? v : null;
  } catch (_) {
    return null;
  }
}

/** This server's place in the network: { self: {id, name, test}, peers: [{id, name, url, key}] },
 *  or null when it isn't in one. */
function config(app) {
  var v = stored(app);
  if (!v || v.on !== true || !v.self || !ID.test(String(v.self.id || ""))) return null;
  var peers = (Array.isArray(v.peers) ? v.peers : []).filter(function (p) {
    return p && ID.test(String(p.id || "")) && HTTPS.test(String(p.url || "")) && String(p.key || "").length >= 32 && p.id !== v.self.id;
  });
  return { self: { id: String(v.self.id), name: String(v.self.name || v.self.id), test: v.self.test === true }, peers: peers };
}

function peer(app, id) {
  var c = config(app);
  if (!c) return null;
  for (var i = 0; i < c.peers.length; i++) if (c.peers[i].id === id) return c.peers[i];
  return null;
}

/** Checks and saves what the fleet view sends (POST /api/steady/fleet/network). */
function setFromFleet(app, b) {
  var r;
  try {
    r = app.findFirstRecordByData("settings", "key", "network");
  } catch (_) {
    r = new Record(app.findCollectionByNameOrId("settings"));
    r.set("key", "network");
  }
  if (b.on !== true) {
    r.set("value", { on: false });
    app.save(r);
    return { on: false, peers: 0 };
  }
  var self = b.self || {};
  if (!ID.test(String(self.id || ""))) throw new BadRequestError("self.id must be a short name like vr.");
  var peers = (Array.isArray(b.peers) ? b.peers : []).map(function (p) {
    var id = String(p && p.id || ""), url = String(p && p.url || "").replace(/\/+$/, "").toLowerCase(), key = String(p && p.key || "");
    if (!ID.test(id) || !HTTPS.test(url) || key.length < 32 || key.length > 200) throw new BadRequestError("Each peer needs an id, an https:// address and a key of 32 to 200 characters.");
    return { id: id, name: String(p.name || id).slice(0, 120), url: url, key: key };
  });
  r.set("value", { on: true, self: { id: String(self.id), name: String(self.name || self.id).slice(0, 120), test: self.test === true }, peers: peers });
  app.save(r);
  return { on: true, peers: peers.length };
}

function nonce() { return $security.randomString(24); }

function signature(key, from, to, path, time, n, payload) {
  return $security.hs256([from, to, path, String(time), n, payload].join("\n"), key);
}

/**
 * Calls another practice's server: POST path with payload, signed. Returns its JSON answer, or
 * throws an ApiError a clinician can read ("Practice X's server didn't answer"). opts.timeout:
 * seconds (8; a patient's whole Steady moving takes longer).
 */
function call(app, peerId, path, payload, opts) {
  var c = config(app);
  var p = peer(app, peerId);
  if (!c || !p) throw new BadRequestError("That practice isn't in Steady's network.");
  var body = JSON.stringify(payload || {});
  var time = Date.now();
  var n = nonce();
  var req = { from: c.self.id, to: p.id, time: time, nonce: n, payload: body, sig: signature(p.key, c.self.id, p.id, path, time, n, body) };
  var res;
  try {
    res = $http.send({ url: p.url + path, method: "POST", body: JSON.stringify(req), headers: { "Content-Type": "application/json" }, timeout: (opts && opts.timeout) || 8 });
  } catch (err) {
    throw new ApiError(502, p.name + "'s Steady server didn't answer. Try again later.");
  }
  var out = {};
  try { out = JSON.parse(toString(res.body)) || {}; } catch (_) { out = {}; }
  if (res.statusCode !== 200) {
    // what the other server said, when it's something a clinician can act on; otherwise just that
    // it refused (a 401 from there must not look like this clinician's own sign-in running out)
    var plain = [400, 403, 409, 429].indexOf(res.statusCode) >= 0 && out.message;
    throw new ApiError(plain ? res.statusCode : 502, plain ? String(out.message) : p.name + "'s Steady server refused it (" + res.statusCode + "). Try again later.");
  }
  return out;
}

/**
 * The receiving side: checks a signed request to `path` and returns { peer, payload }, or throws
 * a plain 404 (nothing about why: a stranger learns nothing about the network).
 */
function verify(app, e, path) {
  var c = config(app);
  var no = function () { return new NotFoundError("Not found."); };
  if (!c) throw no();
  var b = e.requestInfo().body || {};
  var from = String(b.from || ""), to = String(b.to || ""), n = String(b.nonce || ""), payload = String(b.payload || "");
  var time = Number(b.time);
  var p = peer(app, from);
  if (!p || to !== c.self.id || !isFinite(time) || Math.abs(Date.now() - time) > WINDOW || !/^[A-Za-z0-9]{16,64}$/.test(n)) throw no();
  if (!$security.equal(String(b.sig || ""), signature(p.key, from, to, path, time, n, payload))) throw no();
  // once only: a replayed request is refused
  var key = from + ":" + n;
  var seen = true;
  try { app.findFirstRecordByData("peernonces", "nonce", key); } catch (_) { seen = false; }
  if (seen) throw no();
  try {
    var r = new Record(app.findCollectionByNameOrId("peernonces"));
    r.set("nonce", key);
    app.save(r);
  } catch (_) {
    throw no();
  }
  var data;
  try { data = JSON.parse(payload); } catch (_) { throw no(); }
  return { peer: p, payload: data && typeof data === "object" ? data : {} };
}

module.exports = { config: config, peer: peer, setFromFleet: setFromFleet, call: call, verify: verify, signature: signature, WINDOW: WINDOW };
