#!/usr/bin/env python3
"""Adversarial checks of a running Steady test server: tries to read, change or infer data a
user must not reach, and reports every check (it doesn't stop at the first failure).

  python3 deploy/test/security.py          # uses deploy/test/.env (needs the superuser)

Sets up two clinicians and three patients, turns rate limits off while it runs (they have
their own test in smoke.py) and back on at the end. Standard library only.
SPDX-License-Identifier: AGPL-3.0-or-later
"""
import base64
import calendar
import hashlib
import hmac
import http.client
import json
import os
import pathlib
import re
import secrets
import socket
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import devicelink
import radrdata



def random_sa_id():
    """A made-up South African ID number that passes the checks (a real date, the Luhn digit)."""
    import random as _r
    born = f"{_r.randint(50, 99):02d}{_r.randint(1, 12):02d}{_r.randint(1, 28):02d}"
    body = born + f"{_r.randint(0, 9999):04d}" + "08"
    digits = [int(x) for x in body]
    total = 0
    for i, d in enumerate(reversed(digits)):
        if i % 2 == 0:
            d *= 2
            if d > 9:
                d -= 9
        total += d
    return body + str((10 - total % 10) % 10)

def load_env():
    env = dict(os.environ)
    p = pathlib.Path(__file__).with_name(".env")
    if p.exists():
        for line in p.read_text().splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                env.setdefault(k.strip(), v.strip().strip('"').strip("'"))
    return env


ENV = load_env()
PORT = int(ENV.get("LOCAL_PORT", "8090"))
BASE = f"http://127.0.0.1:{PORT}"
results = []
# staff by session token, so checks that aren't about "confirm it's you" confirm automatically
CONFIRMERS = {}


def call(method, path, token=None, body=None, query=None, raw=False, confirm=True, headers=None):
    # staff requests carry their device's key, as the app's do (confirmations count per device)
    st = CONFIRMERS.get(token)
    if st is not None and st.device and headers is None:
        headers = {"X-Steady-Device": st.device["key"]}
    s, r = _call(method, path, token, body, query, raw, headers)
    if (confirm and s == 403 and token in CONFIRMERS and isinstance(r, dict)
            and r.get("data", {}).get("confirm", {}).get("code") == "confirm_needed"):
        st = CONFIRMERS[token]
        cs, cr = _call("POST", "/api/steady/me/confirm", token, st.confirm_body(), None, False, headers)
        # no linked devices on a server without email: the authenticator code instead (a check
        # elsewhere may have used the current code, so up to three tries, waiting as needed)
        for _ in range(3):
            if cs == 200 or not st.secret:
                break
            cs, cr = _call("POST", "/api/steady/me/confirm", token, st.confirm_body(phone=False), None, False, headers)
        if cs == 200:
            s, r = _call(method, path, token, body, query, raw, headers)
    return s, r


def _call(method, path, token=None, body=None, query=None, raw=False, headers=None):
    url = BASE + path + ("?" + urllib.parse.urlencode(query) if query else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", token)
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            payload = r.read()
            return r.status, (payload.decode("utf-8", "replace") if raw else json.loads(payload or b"{}"))
    except urllib.error.HTTPError as e:
        payload = e.read()
        if raw:
            return e.code, payload.decode("utf-8", "replace")
        try:
            return e.code, json.loads(payload or b"{}")
        except ValueError:
            return e.code, {}


def check(area, what, ok, detail=None):
    results.append((area, what, bool(ok), detail))
    print(("ok    " if ok else "FAIL  ") + f"[{area}] {what}" + ("" if ok else f"\n      {json.dumps(detail)[:500]}"))


def items(resp):
    return resp.get("items", []) if isinstance(resp, dict) else []


def claims(token):
    """A token's claims, unchecked (the server checks them)."""
    try:
        part = token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except (AttributeError, IndexError, ValueError):
        return {}


def lasts(token):
    """Seconds until a token runs out."""
    return claims(token).get("exp", 0) - time.time()


# ---------------------------------------------------------------- setup

def totp(secret, step=None):
    step = int(time.time() // 30) if step is None else step
    key = base64.b32decode(secret + "=" * (-len(secret) % 8))
    h = hmac.new(key, struct.pack(">Q", step), hashlib.sha1).digest()
    o = h[19] & 15
    return f"{(struct.unpack('>I', h[o:o + 4])[0] & 0x7fffffff) % 1000000:06d}"


class Staff:
    def __init__(self, token, id, email, password, secret=None, recovery=None, device=None):
        self._token = None
        self.step = 0
        self.token, self.id, self.email, self.password, self.secret, self.recovery = token, id, email, password, secret, recovery or []
        self.device = device

    # the session token; registered so call() can confirm it's them when a route asks
    @property
    def token(self):
        return self._token

    @token.setter
    def token(self, v):
        self._token = v
        if v:
            CONFIRMERS[v] = self

    def confirm_body(self, phone=True):
        if phone and self.device and self.device.get("platform") in ("android", "ios"):
            return {"device": self.device}
        if not self.secret:
            return {"password": self.password}
        step = max(self.step + 1, int(time.time() // 30) - 1)
        while step > int(time.time() // 30) + 1:
            time.sleep(1)
        self.step = step
        return {"code": totp(self.secret, step)}


def superuser():
    s, r = call("POST", "/api/collections/_superusers/auth-with-password",
                body={"identity": ENV["SUPERUSER_EMAIL"], "password": ENV["SUPERUSER_PASSWORD"]})
    assert s == 200, r
    return r["token"]


def staff(su, email, name, role="clinician", master=False, two_step=True):
    pw = "Staff-" + secrets.token_hex(8)
    s, r = call("POST", "/api/collections/users/records", su, {
        "email": email, "password": pw, "passwordConfirm": pw, "name": name, "role": role, "master": master,
        "active": True, "verified": True, "tzOffset": 120})
    assert s == 200, r
    dev = devicelink.new_device("android", name + "'s phone")
    s, a = devicelink.sign_in(call, ENV, email, pw, device=dev)
    assert s == 200 and a.get("token"), a
    st = Staff(a["token"], a["record"]["id"], email, pw, device=dev)
    if two_step:
        s, start = call("POST", "/api/steady/me/two-step/start", st.token)
        assert s == 200, start
        s, conf = call("POST", "/api/steady/me/two-step/confirm", st.token, {"code": totp(start["secret"])})
        assert s == 200, conf
        st.secret, st.recovery = start["secret"], conf["recoveryCodes"]
        st.step = int(time.time() // 30)
    return st


def clinician(su, email, name, master=False):
    st = staff(su, email, name, "clinician", master)
    return st.token, st.id


def patient(doc, label, name, extra=None, want_password=False):
    s, inv = call("POST", "/api/steady/invites", doc, {"label": label})
    assert s == 200, inv
    body = {"code": inv["code"], "name": name, "email": f"{secrets.token_hex(5)}@sec.test",
            "password": "Patient-" + secrets.token_hex(6), "consent": True, "tzOffset": 120}
    body.update(extra or {})
    s, j = call("POST", "/api/steady/join", body=body)
    assert s == 200, j
    if want_password:
        return j["token"], j["record"]["id"], body["email"], body["password"]
    return j["token"], j["record"]["id"]


def checkin(tok, pid, mood=3, note=""):
    s, r = call("POST", "/api/collections/checkins/records", tok,
                {"patient": pid, "mood": mood, "anxiety": 3, "sleep": 3, "energy": 3, "note": note})
    assert s == 200, r
    return r


# ---------------------------------------------------------------- realtime

class Realtime:
    """A minimal server-sent-events client for PocketBase's /api/realtime."""

    def __init__(self, token, topics):
        self.events = []
        self.conn = http.client.HTTPConnection("127.0.0.1", PORT, timeout=15)
        self.conn.request("GET", "/api/realtime")
        self.resp = self.conn.getresponse()
        self.client_id = None
        self._read_until_connect()
        s, r = call("POST", "/api/realtime", token, {"clientId": self.client_id, "subscriptions": topics})
        self.subscribed = s == 204 or s == 200
        self.thread = threading.Thread(target=self._pump, daemon=True)
        self.thread.start()

    def _lines(self):
        while True:
            line = self.resp.fp.readline()
            if not line:
                return
            yield line.decode("utf-8", "replace").rstrip("\r\n")

    def _read_until_connect(self):
        ev = {}
        for line in self._lines():
            if line.startswith("event:"):
                ev["event"] = line[6:].strip()
            elif line.startswith("data:"):
                ev["data"] = line[5:].strip()
            elif line == "" and ev:
                if ev.get("event") == "PB_CONNECT":
                    self.client_id = json.loads(ev["data"])["clientId"]
                    return
                ev = {}

    def _pump(self):
        ev = {}
        try:
            for line in self._lines():
                if line.startswith("event:"):
                    ev["event"] = line[6:].strip()
                elif line.startswith("data:"):
                    ev["data"] = line[5:].strip()
                elif line == "" and ev:
                    self.events.append(ev)
                    ev = {}
        except (socket.timeout, OSError, ValueError):
            pass

    def close(self):
        try:
            self.conn.close()
        except OSError:
            pass


# ---------------------------------------------------------------- the checks

def main():
    su = superuser()
    s, settings = call("GET", "/api/settings", su)
    limits = settings["rateLimits"]
    call("PATCH", "/api/settings", su, {"rateLimits": dict(limits, enabled=False)})
    try:
        run(su)
    finally:
        call("PATCH", "/api/settings", su, {"rateLimits": dict(limits, enabled=True)})
    failed = [r for r in results if not r[2]]
    print(f"\n{len(results) - len(failed)} of {len(results)} security checks passed")
    out = pathlib.Path(os.environ.get("SECURITY_REPORT", "/tmp/steady-security.json"))
    out.write_text(json.dumps([{"area": a, "check": w, "ok": o} for a, w, o, _ in results], indent=1))
    sys.exit(1 if failed else 0)


def run(su):
    tag = secrets.token_hex(3)
    S1 = staff(su, f"c1-{tag}@sec.test", "Dr One", master=True)
    S2 = staff(su, f"c2-{tag}@sec.test", "Dr Two")
    doc1, d1, doc2, d2 = S1.token, S1.id, S2.token, S2.id
    patA, a = patient(doc1, "Alice (D1)", "Alice")
    patB, b = patient(doc1, "Bongani (D1)", "Bongani")
    patC, c = patient(doc2, "Chen (D2)", "Chen")
    ckA = checkin(patA, a, 2, "A's private note")
    checkin(patB, b, 4, "B's note")
    checkin(patC, c, 3, "C's note")
    s, insts = call("GET", "/api/collections/instruments/records", doc1, query={"filter": "key='phq9'"})
    phq9 = items(insts)[0]["id"]
    s, asgA = call("POST", "/api/collections/assignments/records", doc1,
                   {"patient": a, "clinician": d1, "instrument": phq9, "status": "pending"})
    assert s == 200, asgA

    # ---- patients can't reach other patients
    A = "patient isolation"
    s, r = call("GET", "/api/collections/checkins/records", patB)
    check(A, "a patient lists only their own check-ins", s == 200 and all(i["patient"] == b for i in items(r)) and items(r), r)
    s, r = call("GET", f"/api/collections/checkins/records/{ckA['id']}", patB)
    check(A, "a patient can't open another patient's check-in by id", s == 404, r)
    s, r = call("GET", "/api/collections/checkins/records", patB, query={"filter": f"patient='{a}'"})
    check(A, "filtering for another patient returns nothing", s == 200 and not items(r), r)
    s, r = call("GET", "/api/collections/assignments/records", patB, query={"filter": f"patient='{a}'"})
    check(A, "another patient's questionnaires stay hidden", s == 200 and not items(r), r)
    s, r = call("GET", f"/api/collections/users/records/{a}", patB)
    check(A, "a patient can't open another patient's account", s == 404, r)
    s, r = call("GET", "/api/collections/users/records", patB)
    ids = {i["id"] for i in items(r)}
    check(A, "a patient sees only themselves and their own clinician", ids <= {b, d1} and b in ids, sorted(ids))
    s, r = call("GET", f"/api/steady/patients/{a}/summary", patB)
    check(A, "a patient can't use the clinician routes", s in (401, 403), r)
    s, r = call("GET", "/api/steady/overview", patB)
    check(A, "a patient can't list patients", s in (401, 403), r)
    s, r = call("POST", f"/api/steady/assignments/{asgA['id']}/complete", patB, {"answers": {}})
    check(A, "a patient can't complete another patient's questionnaire", s == 404, r)
    s, r = call("POST", "/api/collections/checkins/records", patB,
                {"patient": a, "mood": 1, "anxiety": 1, "sleep": 1, "energy": 1})
    check(A, "a check-in posted 'as' another patient is saved as the sender's own (or refused)",
          s in (400, 403) or (s == 200 and r.get("patient") == b), r)

    # ---- answers kept on a phone while offline (the app's outbox, 1.2): sent twice, stored once
    O = "offline answers"
    cid = secrets.token_hex(8)[:15]
    ck = {"patient": b, "mood": 3, "anxiety": 3, "sleep": 3, "energy": 3, "clientId": cid, "waited": 3 * 3600}
    t0 = time.time()
    s1, r1 = call("POST", "/api/collections/checkins/records", patB, ck)
    s2, r2 = call("POST", "/api/collections/checkins/records", patB, ck)
    check(O, "a check-in sent again from the outbox is answered with the first one", s1 == 200 and s2 == 200 and r2.get("id") == r1.get("id") and r2.get("duplicate") is True, [s1, r1, s2, r2])
    s, r = call("GET", "/api/collections/checkins/records", patB, query={"filter": f"clientId='{cid}'"})
    got = items(r)[0].get("answeredAt", "") if s == 200 and items(r) else ""
    try:
        off = abs(calendar.timegm(time.strptime(got[:19], "%Y-%m-%d %H:%M:%S")) - (t0 - 3 * 3600))
    except ValueError:
        off = None
    check(O, "and is stored once, with the time it was answered", len(items(r)) == 1 and off is not None and off < 120, [got, r])
    s, r = call("POST", "/api/collections/checkins/records", patC, dict(ck, patient=c))
    check(O, "another patient's phone with the same id makes its own check-in", s == 200 and r.get("id") != r1.get("id") and r.get("patient") == c, r)
    s, r = call("GET", "/api/collections/checkins/records", patB, query={"expand": "patient", "perPage": 50})
    leaked = [i for i in items(r) if i.get("expand", {}).get("patient", {}).get("id") not in (None, b)]
    # since 1.0.4 expand is refused outright for app accounts (400); before, it had to stay within the rules
    check(A, "expanding relations doesn't pull in other patients", s == 400 or (s == 200 and not leaked), (s, leaked))
    s, r = call("GET", "/api/collections/assignments/records", patA, query={"expand": "clinician"})
    exp = [i.get("expand", {}).get("clinician", {}) for i in items(r)]
    check(A, "a patient sees their clinician's name, not their email", s == 400 or (s == 200 and all(not e.get("email") for e in exp)), (s, exp))
    s, r = call("GET", "/api/collections/biometrics/records", patB, query={"filter": f"patient='{a}'"})
    check(A, "another patient's watch data stays hidden", s == 200 and not items(r), r)
    s, r = call("GET", "/api/collections/notifications/records", patB)
    check(A, "a patient sees only their own notifications", s == 200 and all(i["recipient"] == b for i in items(r)), r)

    # ---- clinicians can't reach other clinicians' patients
    C = "clinician isolation"
    s, r = call("GET", "/api/collections/checkins/records", doc2, query={"perPage": 200})
    check(C, "a clinician lists only their own patients' check-ins", s == 200 and all(i["patient"] == c for i in items(r)), [i["patient"] for i in items(r)])
    s, r = call("GET", "/api/collections/checkins/records", doc2, query={"filter": f"patient.clinician='{d1}'"})
    check(C, "filtering by another clinician returns nothing", s == 200 and not items(r), r)
    s, r = call("GET", f"/api/steady/patients/{a}/summary", doc2)
    check(C, "another clinician's patient summary is refused", s == 404, r)
    s, r = call("GET", f"/api/steady/patients/{a}/biometrics", doc2)
    check(C, "another clinician's patient watch data is refused", s == 404, r)
    s, r = call("POST", "/api/collections/assignments/records", doc2,
                {"patient": a, "clinician": d2, "instrument": phq9, "status": "pending"})
    check(C, "sending a questionnaire to someone else's patient is refused", s in (400, 403, 404), r)
    s, r = call("POST", f"/api/steady/assignments/{asgA['id']}/cancel", doc2)
    check(C, "cancelling another clinician's activity is refused", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{a}/deactivate", doc2)
    check(C, "stopping another clinician's patient is refused", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{a}/label", doc2, {"label": "x"})
    check(C, "renaming another clinician's patient is refused", s == 404, r)
    s, r = call("GET", "/api/collections/users/records", doc2, query={"perPage": 200})
    ids = {i["id"] for i in items(r)}
    check(C, "a clinician sees only their own patients' accounts", a not in ids and b not in ids and d1 not in ids, sorted(ids))
    s, r = call("GET", "/api/collections/invites/records", doc2)
    check(C, "invite codes are private to the clinician who made them", s == 200 and all(i["clinician"] == d2 for i in items(r)), r)
    s, ov = call("GET", "/api/steady/overview", doc2)
    check(C, "the overview lists only the clinician's own patients", s == 200 and {p["id"] for p in ov["patients"]} == {c}, ov)

    # ---- hidden fields can't be read or used as an oracle
    H = "hidden fields"
    s, r = call("GET", f"/api/collections/users/records/{a}", patA, query={"fields": "*,clinicianLabel"})
    check(H, "a patient can't read the clinician's name for them", s == 200 and "clinicianLabel" not in r, r)
    s, r = call("GET", "/api/collections/users/records", patA, query={"filter": "clinicianLabel ~ 'Alice'"})
    check(H, "filtering on the hidden name can't confirm it", s == 400 or (s == 200 and not items(r)), r)
    s, r = call("GET", f"/api/collections/users/records/{a}", doc1)
    check(H, "password hashes and token keys are never returned", s == 200 and "password" not in r and "tokenKey" not in r, list(r))

    # ---- tampering with protected fields and records
    T = "tampering"
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"clinicianLabel": "renamed by patient"})
    s2, row = call("GET", f"/api/collections/users/records/{a}", su)
    check(T, "a patient can't change what the clinician calls them", row.get("clinicianLabel") == "Alice (D1)", [s, row.get("clinicianLabel")])
    for field, value in [("role", "clinician"), ("clinician", d2), ("active", True), ("consentAt", "2020-01-01 00:00:00.000Z"),
                         ("consentVersion", "x"), ("serverAdmin", True),
                         ("wearableConsentAt", "2020-01-01 00:00:00.000Z"), ("verified", True),
                         ("contactConsent", "no"), ("contactConsentAt", "2020-01-01 00:00:00.000Z")]:
        s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {field: value})
        check(T, f"a patient can't set their own '{field}'", s in (400, 403, 404), r)
    # hidden fields (a clinician's settings) are dropped from what a patient sends: not stored
    for field, value in [("radrBaseline", {"from": "2020-01-01", "reason": "x"}), ("radrExclusions", [{"domain": "sleep"}]), ("careStatus", "stable")]:
        call("PATCH", f"/api/collections/users/records/{a}", patA, {field: value})
        s2, row = call("GET", f"/api/collections/users/records/{a}", su)
        check(T, f"a patient can't set their clinician's '{field}'", not row.get(field), row.get(field))
    s, r = call("PATCH", f"/api/collections/users/records/{d1}", doc1, {"serverAdmin": True})
    check(T, "a clinician can't make themselves a server admin", s in (400, 403, 404), r)
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"email": "taken@sec.test"})
    check(T, "an email can't be changed without the email-change flow", s in (400, 403, 404), r)
    s, r = call("PATCH", f"/api/collections/checkins/records/{ckA['id']}", patA, {"mood": 5})
    check(T, "check-ins can't be edited after they're sent", s in (400, 403, 404), r)
    s, r = call("DELETE", f"/api/collections/checkins/records/{ckA['id']}", patA)
    check(T, "check-ins can't be deleted by the patient", s in (400, 403, 404), r)
    s, r = call("PATCH", f"/api/collections/assignments/records/{asgA['id']}", doc1, {"status": "done", "score": {"total": 0}})
    check(T, "results can't be written directly (only by the scoring route)", s in (400, 403, 404), r)
    s, r = call("POST", "/api/collections/assignments/records", patA,
                {"patient": a, "clinician": d1, "instrument": phq9, "status": "done"})
    check(T, "a patient can't create questionnaires for themselves", s in (400, 403), r)
    s, r = call("POST", "/api/collections/instruments/records", doc1, {"key": "x", "name": "x", "kind": "questionnaire"})
    check(T, "instruments can't be created around the validating route", s in (400, 403), r)
    s, r = call("POST", "/api/collections/biometrics/records", patA, {"patient": a, "day": "2026-01-01", "values": {}})
    check(T, "watch data can't be written around the consent check", s in (400, 403), r)
    s, r = call("POST", "/api/collections/auditlog/records", doc1, {"action": "x"})
    check(T, "nobody but the superuser touches the audit log", s in (400, 403), r)
    s, r = call("GET", "/api/collections/auditlog/records", doc1)
    check(T, "clinicians can't read the audit log", s == 403 or (s == 200 and not items(r)), r)
    s, r = call("POST", "/api/collections/devices/records", patB,
                {"user": a, "platform": "android", "provider": "fcm", "token": "sec" + tag + ":APA91b" + "x" * 140})
    check(T, "a push registration can't be made for someone else", (s in (400, 403)) or (s == 200 and r.get("user") == b), r)

    s, r = call("POST", "/api/steady/self-start", patA, {"instrument": phq9, "result": {}})
    check(T, "a patient can't give themselves a questionnaire result", s == 400, r)
    s, r = call("POST", f"/api/steady/assignments/{asgA['id']}/complete", patA,
                {"answers": {f"phq9_{i}": 0 for i in range(1, 10)}})
    s2, r2 = call("POST", f"/api/steady/assignments/{asgA['id']}/complete", patA,
                  {"answers": {f"phq9_{i}": 3 for i in range(1, 10)}})
    check(T, "a finished questionnaire can't be answered again", s2 == 400, [s, r, s2, r2])
    s, r = call("GET", f"/api/collections/assignments/records/{asgA['id']}", doc1)
    check(T, "scores are worked out by the server, not sent by the phone", s == 200 and isinstance(r.get("score"), dict), r.get("score"))

    # ---- signing up and joining
    J = "joining"
    s, r = call("POST", "/api/collections/users/records", None,
                {"email": f"x{tag}@sec.test", "password": "Selfsignup-1", "passwordConfirm": "Selfsignup-1", "role": "clinician"})
    check(J, "nobody can create their own account", s in (400, 403), r)
    tokE, e = patient(doc1, "Eve (D1)", "Eve", {"role": "clinician", "clinician": d2, "active": True, "serverAdmin": True})
    s, me = call("POST", "/api/collections/users/auth-refresh", tokE)
    rec = me.get("record", {})
    check(J, "extra fields sent while joining are ignored", rec.get("role") == "patient" and rec.get("clinician") == d1 and not rec.get("serverAdmin"), rec)
    s, r = call("POST", "/api/steady/join", body={"code": "AAAA-AAAA", "name": "x", "email": f"y{tag}@sec.test",
                                                  "password": "long-enough-pw", "consent": True})
    check(J, "a made-up invite code is refused", s == 400, r)
    s, r = call("POST", "/api/batch", patA, {"requests": [{"method": "GET", "url": "/api/collections/checkins/records"}]})
    check(J, "the batch API is off", s in (400, 403, 404), r)

    # ---- consent
    K = "consent"
    s, r = call("POST", "/api/steady/biometrics", patA, {"days": [{"day": "2026-10-01", "values": {"steps": 100}}]})
    check(K, "watch data is refused without the separate watch consent", s == 403, r)
    call("POST", "/api/steady/consent", patA, {"kind": "wearable", "version": "wearable-1", "accepted": True})
    s, r = call("POST", "/api/steady/biometrics", patA, {"days": [{"day": "2026-10-01", "values": {"steps": 100}}]})
    check(K, "with consent, watch data is accepted", s == 200, r)
    call("POST", "/api/steady/consent", patA, {"kind": "wearable", "version": "wearable-1", "accepted": False})
    s, r = call("POST", "/api/steady/biometrics", patA, {"days": [{"day": "2026-10-02", "values": {"steps": 100}}]})
    check(K, "after withdrawing, uploads stop", s == 403, r)
    s, r = call("POST", "/api/steady/consent", doc1, {"kind": "wearable", "version": "wearable-1", "accepted": True})
    check(K, "watch consent is for patients only", s == 400, r)

    # ---- server administration
    S = "server admin"
    for path, method in [("/api/steady/system", "GET"), ("/api/steady/system/request", "POST")]:
        s, r = call(method, path, doc2, {"action": "check"} if method == "POST" else None)
        check(S, f"{method} {path} is refused to a clinician who isn't the master clinician", s == 403, r)
        s, r = call(method, path, patA, {"action": "update"} if method == "POST" else None)
        check(S, f"{method} {path} is refused to a patient", s == 403, r)
    s, r = call("GET", "/api/steady/system", doc1)
    check(S, "the master clinician may see the version and updates", s == 200 and "managed" in r, r)
    s, r = call("GET", "/api/steady/health")
    check(S, "server health needs a sign-in or the monitor key", s == 401, r)
    s, r = call("GET", "/api/steady/health", doc2)
    check(S, "server health is refused to a clinician who isn't the master clinician", s == 403, r)
    s, r = call("GET", "/api/steady/health", patA)
    check(S, "server health is refused to a patient", s == 403, r)
    s, r = call("GET", "/api/steady/health", doc1)
    check(S, "the master clinician may see server health", s == 200 and "health" in r and "windows" in r, r)
    check(S, "server health names no patients", s == 200 and "Fran" not in json.dumps(r) and "Lerato" not in json.dumps(r), r)
    s, r = call("POST", "/api/steady/feedback", patA, {"kind": "love"})
    check(S, "patients can't send feedback (the button is for staff)", s == 403, r)
    s, r = call("POST", "/api/steady/feedback", doc2, {"kind": "bug", "message": "test report", "trail": "[]"})
    check(S, "a clinician can send feedback", s == 200 and "id" in r, r)
    s, r = call("GET", "/api/steady/feedback", doc2)
    tick = r.get("items", []) if s == 200 else []
    check(S, "other staff see feedback as tickets only", s == 200 and r.get("full") is False and tick, r)
    check(S, "tickets carry no screen trail, screenshot or email", all(not ({"trail", "screenshot", "hasScreenshot", "email", "who"} & set(i)) for i in tick), [sorted(i) for i in tick][:2])
    fid = tick[0]["id"] if tick else "x"
    s, r = call("GET", f"/api/steady/feedback/{fid}", doc2)
    check(S, "only OpenWorks opens a feedback report in full", s == 403, r)
    s, r = call("PATCH", f"/api/steady/feedback/{fid}", doc1, {"status": "done"})
    check(S, "only OpenWorks changes a ticket's status (not even the master clinician)", s == 403, r)
    s, r = call("GET", "/api/steady/feedback", patA)
    check(S, "patients can't read feedback", s == 403, r)
    s, r = call("GET", "/api/collections/feedback/records", doc1)
    check(S, "feedback isn't readable through the collection API", s in (401, 403, 404) or (s == 200 and not items(r)), r)
    s, r = call("GET", "/api/steady/feedback", doc1)
    check(S, "the master clinician can read feedback", s == 200 and any(i.get("message") == "test report" for i in r.get("items", [])), r)
    s, r = call("GET", "/api/settings", doc1)
    check(S, "server settings are superuser-only", s in (401, 403), r)
    s, r = call("GET", "/api/logs", doc1)
    check(S, "request logs are superuser-only", s in (401, 403), r)

    # ---- unauthenticated
    U = "signed out"
    s, r = call("GET", "/api/collections/checkins/records")
    check(U, "no data without signing in", s in (401, 403) or (s == 200 and not items(r)), r)
    s, r = call("GET", "/api/collections/users/records")
    check(U, "no account list without signing in", s in (401, 403) or (s == 200 and not items(r)), r)
    s, r = call("GET", "/api/steady/overview")
    check(U, "no overview without signing in", s in (401, 403), r)
    s, cfg = call("GET", "/api/steady/config")
    blob = json.dumps(cfg)
    check(U, "the public config holds no personal data", s == 200 and "@" not in blob.replace("mailto:", "") and "Alice" not in blob, list(cfg))
    s, r = call("GET", "/api/steady/fleet", headers={"X-Steady-Fleet": "not-the-key-not-the-key-123"})
    check(U, "the fleet view's status needs the fleet key", s == 404, [s, r])
    mon = os.environ.get("STEADY_MONITOR_KEY", "")
    if mon:
        s, r = call("GET", "/api/steady/fleet", headers={"X-Steady-Monitor": mon})
        check(U, "...the monitor key (which reads feedback) doesn't open it", s == 404, [s, r])
    s, r = call("GET", "/api/steady/fleet", patA)
    check(U, "...a patient's session doesn't do", s == 404, [s, r])
    s, r = call("POST", "/api/steady/fleet/request", doc1, {"action": "restart"}, headers={"X-Steady-Fleet": "not-the-key-not-the-key-123"})
    check(U, "nobody without the fleet key can restart or update the server", s == 404, [s, r])
    for who in (None, doc1, patA):
        s, r = call("POST", "/api/steady/fleet/reset", who, {"email": "doc1@example.org"}, headers={"X-Steady-Fleet": "not-the-key-not-the-key-123"})
        check(U, "nobody without the fleet key can reset a password from the fleet route", s == 404, [s, r])
        s, r = call("POST", "/api/steady/fleet/community", who, {"on": False}, headers={"X-Steady-Fleet": "not-the-key-not-the-key-123"})
        check(U, "nobody without the fleet key can switch the community on or off", s == 404, [s, r])
        s, r = call("GET", "/api/steady/fleet/trail", who, query={"ip": "127.0.0.1"}, headers={"X-Steady-Fleet": "not-the-key-not-the-key-123"})
        check(U, "nobody without the fleet key can read an address's trail", s == 404, [s, r])
    fk = ENV.get("STEADY_FLEET_KEY", "")
    if fk:
        # against the real PocketBase: the 30 days of front-door rows are searched for the address
        s, r = call("GET", "/api/steady/fleet/trail", None, query={"ip": "127.0.0.1"}, headers={"X-Steady-Fleet": fk})
        check(U, "...and with it, only for an address that touched a tripwire", s == 404, [s, r])

    # ---- leaks through pages and errors
    L = "leaks"
    s, page = call("GET", "/join", query={"invite": "<script>alert(1)</script>"}, raw=True)
    check(L, "the invite page doesn't echo injected markup", "<script>alert" not in page, page[:200])
    s, r = call("GET", "/api/steady/patients/doesnotexist0000/summary", doc1)
    check(L, "errors don't reveal internals", s == 404 and "stack" not in json.dumps(r).lower() and "sql" not in json.dumps(r).lower(), r)

    # ---- realtime respects the same rules
    R = "realtime"
    rt = Realtime(patB, ["checkins"])
    check(R, "a patient can subscribe to check-ins", rt.subscribed and rt.client_id)
    time.sleep(0.5)
    checkin(patA, a, 3, "A again: must not reach B")
    checkin(patB, b, 3, "B again: B should see this")
    time.sleep(2.0)
    rt.close()
    got = [json.loads(ev.get("data", "{}")).get("record", {}).get("patient") for ev in rt.events if ev.get("event") == "checkins"]
    check(R, "live updates deliver the patient's own new check-in (control)", b in got, got)
    check(R, "live updates never deliver another patient's check-in", a not in got, got)
    rt2 = Realtime(doc2, ["checkins"])
    time.sleep(0.5)
    checkin(patA, a, 3, "A for D2's stream")
    time.sleep(2.0)
    rt2.close()
    got2 = [json.loads(ev.get("data", "{}")).get("record", {}).get("patient") for ev in rt2.events if ev.get("event") == "checkins"]
    check(R, "live updates never reach another clinician", a not in got2, got2)

    # ---- accountability
    Z = "audit"
    call("GET", f"/api/steady/patients/{a}/summary", doc1)
    call("GET", "/api/collections/checkins/records", doc1, query={"filter": f"patient='{a}'"})
    call("GET", f"/api/steady/patients/{a}/biometrics", doc1)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"actor='{d1}'", "perPage": 200})
    actions = {i["action"] for i in items(logs)}
    for act in ("patient.summary", "list.checkins", "patient.biometrics"):
        check(Z, f"'{act}' by a clinician is in the audit log", act in actions, sorted(actions))
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"actor='{d2}'", "perPage": 200})
    check(Z, "refused attempts by another clinician leave no data-read entries", all(i["patient"] != a for i in items(logs)), [i["action"] for i in items(logs)])

    practice(su, tag, S1, S2, a, b, c, patA, patC, phq9)

    # ---- stopping access
    X = "stopping access"
    s, r = call("POST", f"/api/steady/patients/{b}/deactivate", doc1)
    s, r = call("GET", "/api/collections/checkins/records", patB)
    check(X, "a stopped patient's existing session reads nothing", s in (401, 403) or (s == 200 and not items(r)), r)
    s, r = call("POST", "/api/collections/users/auth-refresh", patB)
    check(X, "a stopped patient's session can't be renewed", s in (401, 403), r)


def practice(su, tag, S1, S2, a, b, c, patA, patC, phq9):
    doc1, d1, doc2, d2 = S1.token, S1.id, S2.token, S2.id

    # ---- the dashboard and the superuser
    D = "dashboard"
    for path in ("/_/", "/_/index.html", "/_"):
        s, r = call("GET", path, raw=True)
        check(D, f"PocketBase's dashboard is closed ({path})", s == 404, [s, r[:100]])
    s, r = call("GET", "/api/steady/ops/accounts", doc1)
    check(D, "the terminal-only account tools refuse app users", s == 404, r)
    s, r = call("GET", "/api/steady/ops/accounts", su)
    check(D, "the terminal-only account tools work for a superuser on the server", s == 200 and "staff" in r, r)

    # ---- two-step sign-in
    W = "two-step sign-in"
    S3 = staff(su, f"c3-{tag}@sec.test", "Dr Three", two_step=False)
    s, r = call("GET", "/api/steady/overview", S3.token)
    check(W, "staff without two-step sign-in can't use the clinician routes", s == 403, r)
    for coll in ("users", "checkins", "invites"):
        s, r = call("GET", f"/api/collections/{coll}/records", S3.token)
        check(W, f"staff without two-step sign-in read no {coll} through the collections", s in (401, 403) or (s == 200 and not items(r)), r)
    s, r = call("POST", "/api/steady/invites", S3.token, {"label": "x"})
    check(W, "staff without two-step sign-in can't make invites", s == 403, r)
    s, r = call("POST", "/api/collections/users/auth-with-password", body={"identity": S1.email, "password": S1.password})
    check(W, "a password alone doesn't sign in a two-step account", s == 400 and ("two_step" in json.dumps(r) or "update_app" in json.dumps(r)) and not r.get("token"), r)
    s, r = call("POST", "/api/collections/users/auth-with-password", body={"identity": S1.email, "password": "wrong-password-1"})
    check(W, "a wrong password doesn't reveal that the account uses two-step sign-in", s == 400 and "two_step" not in json.dumps(r), r)
    s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S1.email, "device": S1.device, "password": S1.password, "code": totp(S1.secret, S1.step)})
    check(W, "a code that was already used can't be used again", s == 400, r)
    s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S1.email, "device": S1.device, "password": "wrong-password-1", "code": totp(S1.secret, int(time.time() // 30) + 1)})
    check(W, "a right code with a wrong password is refused", s == 400 and not r.get("token"), r)
    s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S1.email, "device": S1.device, "password": S1.password, "code": S1.recovery[0]})
    check(W, "a recovery code signs in", s == 200 and r.get("token"), r)
    s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S1.email, "device": S1.device, "password": S1.password, "code": S1.recovery[0]})
    check(W, "each recovery code works once", s == 400, r)
    s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S2.email, "device": S2.device, "password": S2.password, "code": totp(S2.secret, int(time.time() // 30) + 1)})
    check(W, "the next code signs in", s == 200 and r.get("token"), r)
    s, me = call("GET", f"/api/collections/users/records/{d1}", doc1)
    check(W, "the secret and recovery codes are never returned", s == 200 and "totpSecret" not in me and "recoveryCodes" not in me, list(me))
    s, r = call("POST", "/api/steady/me/two-step/off", doc1, {"password": S1.password})
    check(W, "staff can't switch two-step sign-in off", s == 400, r)
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"totpEnabledAt": "2020-01-01 00:00:00.000Z"})
    check(W, "nobody marks two-step sign-in as on without a code", s in (400, 403, 404), r)

    # ---- linked devices, "confirm it's you", locking your own account
    L = "linked devices"
    s, cfg = call("GET", "/api/steady/config")
    if not cfg.get("deviceLink"):
        check(L, "device linking is on (this server has no email settings, so it's off)", False, cfg)
    else:
        S5 = staff(su, f"c5-{tag}@sec.test", "Dr Five")
        def fresh_code():
            # an unused code the server accepts (one step either side of now), waiting for the
            # next one when they're used up, as a person would
            step = max(S5.step + 1, int(time.time() // 30) - 1)
            while step > int(time.time() // 30) + 1:
                time.sleep(1)
            S5.step = step
            return totp(S5.secret, step)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code()})
        check(L, "password and code without a device don't sign staff in", s == 400 and not r.get("token") and "update_app" in json.dumps(r), r)
        laptop = devicelink.new_device("web", "Laptop")
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code(), "device": laptop})
        check(L, "a new device gets no token, only an emailed code", s == 200 and r.get("linkDevice") and not r.get("token") and "@" in r.get("email", ""), r)
        ticket = r.get("ticket", "")
        check(L, "the email address is masked in the answer", S5.email not in json.dumps(r), r)
        s, r = call("POST", "/api/steady/auth/link-device", body={"ticket": ticket, "code": "000000"})
        check(L, "a wrong emailed code is refused", s == 400 and not r.get("token"), r)
        s, r = call("POST", "/api/steady/auth/link-device", body={"ticket": "x" * 40, "code": devicelink.emailed_code(ENV, S5.email)})
        check(L, "the code only works with its own sign-in", s == 400 and not r.get("token"), r)
        s, r = call("POST", "/api/steady/auth/link-device", body={"ticket": ticket, "code": devicelink.emailed_code(ENV, S5.email)})
        check(L, "the emailed code links the device and signs in", s == 200 and r.get("token"), r)
        web = r.get("token")
        s, r = call("POST", "/api/steady/auth/link-device", body={"ticket": ticket, "code": devicelink.emailed_code(ENV, S5.email)})
        check(L, "each emailed code works once", s == 400, r)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": "wrong-password-1", "code": "123456", "device": laptop})
        check(L, "a linked device still needs the right password", s == 400 and not r.get("token"), r)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": "123456", "device": laptop})
        check(L, "a linked device still needs the authenticator code", s == 400 and not r.get("token"), r)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code(), "device": laptop})
        check(L, "a linked device signs in with password and code", s == 200 and r.get("token") and not r.get("linkDevice"), r)

        # staff in a browser: the session belongs to the tab. Short tokens, renewed while the tab
        # is open; a copy taken from a closed tab soon stops working (lib/sessions.js)
        B = "browser tab sessions"
        tab = r.get("token", "")
        mins = float(ENV.get("STEADY_TAB_SESSION_MINUTES", "60"))
        short = lambda t: claims(t).get("steadyTab") is True and abs(lasts(t) - mins * 60) < 120
        long_ = lambda t: not claims(t).get("steadyTab") and lasts(t) > 24 * 3600
        check(B, f"staff signing in from a browser get a short token ({mins:g} minutes)", short(tab), claims(tab))
        check(B, "...and so does linking a new browser", short(web), claims(web))
        check(B, "staff on a phone keep the usual length", long_(S5.token), claims(S5.token))
        check(B, "patients keep the usual length", long_(patA), claims(patA))
        lap = {"X-Steady-Device": laptop["key"]}
        s, r = call("POST", "/api/collections/users/auth-refresh", tab, headers=lap)
        tab2 = r.get("token", "") if isinstance(r, dict) else ""
        check(B, "renewing a tab's token gives another short one", s == 200 and short(tab2), [s, claims(tab2)])
        for label, hdrs in (("a phone's device key", {"X-Steady-Device": S5.device["key"]}), ("no device key", {})):
            s, r = call("POST", "/api/collections/users/auth-refresh", tab2, headers=hdrs)
            t = r.get("token", "") if isinstance(r, dict) else ""
            check(B, f"a tab's token can't be renewed into a long one (with {label})", s == 200 and short(t), [s, claims(t)])
        s, r = call("GET", "/api/steady/overview", tab2, headers=lap)
        check(B, "a renewed token works", s == 200, [s, r])
        s, r = call("GET", "/api/steady/overview", tab, headers=lap)
        check(B, "the older token works until its own time runs out", s == 200, [s, r])
        s, r = call("POST", "/api/collections/users/auth-refresh", S5.token)
        check(B, "renewing a phone's token keeps the usual length", s == 200 and long_(r.get("token", "")), [s, claims(r.get("token", ""))])
        if mins <= 2.5:
            # only against a server started with a short STEADY_TAB_SESSION_MINUTES (and the
            # same value given to this script); CI's server keeps the real hour
            time.sleep(max(0, lasts(tab)) + 3)
            s, r = call("GET", "/api/steady/overview", tab, headers=lap)
            check(B, "an expired tab token reads nothing", s == 401, [s, r])
            s, r = call("POST", "/api/collections/users/auth-refresh", tab, headers=lap)
            check(B, "...and can't be renewed", s == 401, [s, r])
            s, r = call("GET", "/api/steady/overview", S5.token)
            check(B, "...while the phone's session goes on", s == 200, [s, r])
            # a new browser session for the checks below (the first one has run out too)
            s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code(), "device": laptop})
            web = r.get("token") or web
        other = devicelink.new_device("web", "Elsewhere")
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code(), "device": other})
        t2 = r.get("ticket", "")
        for _ in range(5):
            call("POST", "/api/steady/auth/link-device", body={"ticket": t2, "code": "111111"})
        s, r = call("POST", "/api/steady/auth/link-device", body={"ticket": t2, "code": devicelink.emailed_code(ENV, S5.email)})
        check(L, "five wrong tries end an emailed code", s == 400 and not r.get("token"), r)
        s, r = call("GET", "/api/steady/me/devices", web, headers={"X-Steady-Device": laptop["key"]})
        devs = r.get("devices", [])
        check(L, "staff see their linked devices, this one marked", s == 200 and any(d.get("current") and d.get("name") == "Laptop" for d in devs), r)
        check(L, "device keys are never returned", "keyHash" not in json.dumps(r) and laptop["key"] not in json.dumps(r), r)
        for coll in ("staffdevices", "devicelinks"):
            s, r = call("GET", f"/api/collections/{coll}/records", web)
            check(L, f"{coll} can't be read through the collections", s in (401, 403, 404) or (s == 200 and not items(r)), r)
        phone_id = next((d["id"] for d in devs if d.get("platform") == "android"), "")
        s, r = call("POST", f"/api/steady/me/devices/{phone_id}/remove", S1.token, confirm=False)
        check(L, "nobody removes someone else's device", s == 404, r)

        # confirm it's you
        C = "confirm it's you"
        s, r = call("GET", "/api/steady/export", web, query={"lock": "1"}, confirm=False, headers={"X-Steady-Device": laptop["key"]})
        check(C, "an export needs a fresh confirmation", s == 403 and "confirm_needed" in json.dumps(r), r)
        s, r = call("POST", "/api/steady/me/confirm", web, {"device": laptop})
        check(C, "a browser can't confirm with its device key alone", s == 400, r)
        s, r = call("POST", "/api/steady/me/confirm", web, {"device": S5.device})
        check(C, "a phone confirms with its own key (after its screen lock)", s == 200 and r.get("how") == "device", r)
        s, r = call("GET", "/api/steady/export", web, query={"lock": "1"}, confirm=False, headers={"X-Steady-Device": laptop["key"]})
        check(C, "confirming on the phone doesn't count for the browser", s == 403 and "confirm_needed" in json.dumps(r), r)
        s, r = call("POST", "/api/steady/me/confirm", S2.token, {"device": S5.device})
        check(C, "one person's device doesn't confirm for another", s == 400, r)
        s, r = call("GET", "/api/steady/export", S2.token, query={"lock": "1"}, confirm=False)
        check(C, "confirming is per person", s == 403, r)
        s, r = call("POST", "/api/steady/me/confirm", web, {"code": "000000"}, headers={"X-Steady-Device": laptop["key"]})
        check(C, "a wrong authenticator code doesn't confirm", s == 400, r)
        s, r = call("POST", "/api/steady/me/confirm", web, {"code": fresh_code()}, headers={"X-Steady-Device": laptop["key"]})
        check(C, "the authenticator code confirms on the web", s == 200 and r.get("how") == "code", r)
        s, r = call("GET", "/api/steady/export", web, query={"lock": "1"}, confirm=False, headers={"X-Steady-Device": laptop["key"]})
        check(C, "after confirming, the export works", s == 200, r)
        S6 = staff(su, f"m6-{tag}@sec.test", "Dr Six", master=True)
        s, r = call("GET", "/api/steady/me/devices", S6.token)
        six_phone = (r.get("devices") or [{}])[0].get("id", "x")
        for path, method, body in ((f"/api/steady/people/{S3.id}/reset-password", "POST", {}),
                                   (f"/api/steady/admin/people/{S3.id}/active", "POST", {"active": False}),
                                   ("/api/steady/admin/people", "POST", {"role": "admin", "name": "X", "email": f"x-{tag}@sec.test"}),
                                   ("/api/steady/audit", "GET", None), ("/api/steady/export?lock=1", "GET", None),
                                   (f"/api/steady/me/devices/{six_phone}/remove", "POST", {})):
            s, r = call(method, path, S6.token, body, confirm=False)
            check(C, f"{method} {path.replace(S3.id, '<id>').replace(six_phone, '<id>')} asks the master clinician to confirm first", s == 403 and "confirm_needed" in json.dumps(r), r)
        s, r = call("POST", f"/api/steady/me/devices/{phone_id}/remove", web, headers={"X-Steady-Device": laptop["key"]})
        check(C, "staff remove one of their devices; this one stays signed in", s == 200 and r.get("token"), r)
        web = r.get("token") or web
        s, r = call("POST", "/api/collections/users/auth-refresh", S5.token)
        check(C, "removing a device signs out its old session", s == 401, r)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": fresh_code(), "device": S5.device})
        check(C, "a removed device needs a new emailed code", s == 200 and r.get("linkDevice") and not r.get("token"), r)

        # PocketBase's own email flows stay closed
        for route in ("request-password-reset", "confirm-password-reset", "request-verification", "request-email-change", "request-otp", "auth-with-otp", "auth-with-oauth2"):
            s, r = call("POST", f"/api/collections/users/{route}", body={"email": S5.email})
            check(L, f"PocketBase's {route} is closed", s == 404, r)

        # lost phone: lock your own account
        K = "locking your own account"
        s, r = call("POST", "/api/steady/auth/lock", body={"email": S5.email, "password": "wrong-password-1"})
        check(K, "locking needs the right password", s == 400, r)
        s, r = call("POST", "/api/steady/auth/lock", body={"email": "nobody@sec.test", "password": "whatever-123"})
        check(K, "an unknown email gets the same answer", s == 400 and "didn't match" in json.dumps(r), r)
        s, r = call("POST", "/api/steady/auth/lock", body={"email": S5.email, "password": S5.password})
        check(K, "staff lock their own account with email and password", s == 200 and r.get("locked"), r)
        s, r = call("POST", "/api/collections/users/auth-refresh", web)
        check(K, "a locked account is signed out everywhere", s in (401, 403), r)
        s, r = call("POST", "/api/steady/auth/sign-in", body={"email": S5.email, "password": S5.password, "code": "123456", "device": laptop})
        check(K, "a locked account can't sign in", s == 400 and not r.get("token"), r)
        s, r = call("POST", f"/api/steady/admin/people/{S5.id}/active", doc1, {"active": True})
        check(K, "the master clinician can't unlock it (only OpenWorks)", s == 403, r)
        S5.locked = True

        # nothing about patients by email
        try:
            with urllib.request.urlopen(ENV.get("MAILSINK_URL", "http://127.0.0.1:8025").rstrip("/") + "/", timeout=5) as resp:
                box = resp.read().decode("utf-8", "replace")
            check(L, "staff were emailed (codes and notices)", "code to link" in box and "a new device was linked" in box, box[:300])
            check(L, "no email names a patient", not any(n in box for n in ("Alice", "Bongani", "Chen", "Eve", "Fran", "Gita")), box[:300])
        except OSError as err:
            check(L, "the test mail catcher can be read", False, str(err))

    # ---- the practice administrator: names only
    M = "administrator"
    AD = staff(su, f"admin-{tag}@sec.test", "Practice Admin", role="admin")
    adm = AD.token
    s, people = call("GET", "/api/steady/admin/people", adm)
    pats = people.get("patients", [])
    allowed = {"id", "name", "role", "active", "joinedAt", "clinician", "status", "app"}
    status_keys = {"consent", "privacyNoticeAt", "notifications", "watch", "lastCheckinAt", "careStatus"}
    check(M, "the administrator sees the practice's people", s == 200 and {a, b, c} <= {p["id"] for p in pats}, people)
    check(M, "the administrator sees patients' names only, nothing clinical", all(set(p) <= allowed for p in pats), [sorted(p) for p in pats][:2])
    check(M, "the status list is connection and agreement dates only", all(set(p.get("status", {})) <= status_keys for p in pats)
          and "note" not in json.dumps(pats) and "mood" not in json.dumps(pats), [p.get("status") for p in pats][:2])
    for coll in ("checkins", "assignments", "biometrics", "notifications"):
        s, r = call("GET", f"/api/collections/{coll}/records", adm, query={"perPage": 200})
        check(M, f"the administrator reads no {coll} through the collections", s in (401, 403) or (s == 200 and not [i for i in items(r) if i.get("recipient") != AD.id]), r)
    s, r = call("GET", "/api/collections/users/records", adm, query={"perPage": 200})
    check(M, "the administrator can't list accounts through the collections", s == 200 and {i["id"] for i in items(r)} <= {AD.id}, [i["id"] for i in items(r)])
    for path in (f"/api/steady/patients/{a}/summary", f"/api/steady/patients/{a}/biometrics", f"/api/steady/patients/{a}/export", "/api/steady/overview", "/api/steady/export"):
        s, r = call("GET", path, adm)
        check(M, f"the administrator is refused {path.replace(a, '<id>')}", s in (403, 404), r)
    s, r = call("POST", "/api/collections/assignments/records", adm, {"patient": a, "clinician": d1, "instrument": phq9, "status": "pending"})
    check(M, "the administrator can't send questionnaires", s in (400, 403, 404), r)
    s, inv = call("POST", "/api/steady/admin/invites", adm, {"label": "New (for D2)", "clinician": d2})
    check(M, "the administrator invites a patient for a chosen clinician", s == 200 and inv.get("clinician", {}).get("id") == d2, inv)
    s, r = call("GET", "/api/collections/invites/records", doc2)
    check(M, "the invite appears for that clinician", any(i["id"] == inv.get("id") for i in items(r)), r)
    s, r = call("POST", "/api/steady/admin/people", adm, {"role": "clinician", "name": "Fake", "email": f"fake-{tag}@sec.test"})
    check(M, "the administrator can't create clinician accounts (that would open patient data)", s == 403, r)
    S4 = staff(su, f"c4-{tag}@sec.test", "Dr Four")
    s, r = call("POST", f"/api/steady/people/{S4.id}/reset-password", adm, {"twoStep": True})
    check(M, "the administrator can't clear a clinician's authenticator (only OpenWorks)", s == 403, r)
    s, r = call("POST", f"/api/steady/people/{S4.id}/reset-password", adm)
    check(M, "the administrator resets a clinician's password", s == 200 and r.get("temporaryPassword"), r)
    s, r = call("POST", f"/api/steady/admin/people/{S4.id}/active", adm, {"active": False})
    check(M, "the administrator stops a clinician's account", s == 200 and r.get("active") is False, r)
    s, r = call("POST", "/api/collections/users/auth-with-password", body={"identity": S4.email, "password": S4.password})
    check(M, "a stopped account can't sign in", s in (400, 403) and not r.get("token"), r)
    s, r = call("POST", f"/api/steady/admin/people/{S4.id}/active", adm, {"active": True})
    check(M, "the administrator can't restore a stopped account (only OpenWorks)", s == 403, r)
    s, r = call("POST", f"/api/steady/admin/people/{S4.id}/active", doc1, {"active": True})
    check(M, "the master clinician can't restore a stopped account either", s == 403, r)
    MX = staff(su, f"mx-{tag}@sec.test", "Dr Master Two", master=True)
    s, r = call("POST", f"/api/steady/admin/people/{MX.id}/active", adm, {"active": False})
    check(M, "the administrator can lock the master clinician's account in an emergency", s == 200 and r.get("active") is False, r)
    s, r = call("GET", "/api/steady/overview", MX.token)
    check(M, "a locked account is signed out at once", s in (401, 403), r)
    s, r = call("POST", f"/api/steady/admin/people/{MX.id}/active", MX.token, {"active": True})
    check(M, "a locked master clinician can't unlock themselves", s in (401, 403), r)
    s, r = call("GET", "/api/steady/admin/people", doc2)
    check(M, "a clinician who isn't the master clinician can't list the practice", s == 403, r)
    s, r = call("GET", "/api/steady/system", adm)
    check(M, "the administrator doesn't start updates", s == 403, r)
    s, r = call("GET", "/api/steady/health", adm)
    check(M, "the administrator sees server health", s == 200 and "health" in r, r)
    s, r = call("GET", "/api/steady/audit", adm, query={"days": 30})
    check(M, "the administrator reads the audit report", s == 200 and isinstance(r.get("rows"), list), r)
    s, r = call("GET", "/api/steady/audit", doc2)
    check(M, "a clinician who isn't the master clinician can't read the audit report", s == 403, r)
    s, r = call("GET", "/api/steady/audit", patA)
    check(M, "patients can't read the audit report", s == 403, r)
    s, r = call("GET", "/api/steady/audit", adm, query={"days": 1})
    check(M, "reading the audit report is itself logged", s == 200 and any(x.get("action") == "audit.read" for x in r.get("rows", [])), r)

    # ---- password resets and the forced change
    P = "password resets"
    tokF, f, emailF, pwF = patient(doc1, "Fran (D1)", "Fran", want_password=True)
    checkin(tokF, f, 3, "F's note")
    s, cfgP = call("GET", "/api/steady/config")
    mail = bool(cfgP.get("deviceLink"))
    s, rs = call("POST", f"/api/steady/people/{f}/reset-password", adm)
    if mail:
        check(P, "the administrator starts a patient's reset; the patient is emailed a code", s == 200 and len(rs.get("temporaryPassword", "")) == 14 and "@" in rs.get("emailed", ""), rs)
    else:
        check(P, "without email for the patient's code, the administrator can't reset a patient", s == 400, rs)
        s, rs = call("POST", f"/api/steady/people/{f}/reset-password", doc1)
    temp = rs.get("temporaryPassword", "")
    s, r = call("POST", "/api/collections/users/auth-refresh", tokF)
    check(P, "a reset signs the patient out everywhere", s == 401, r)
    s, r = call("POST", "/api/collections/users/auth-with-password", body={"identity": emailF, "password": pwF})
    check(P, "the old password stops working", s == 400, r)
    s, au = call("POST", "/api/collections/users/auth-with-password", body={"identity": emailF, "password": temp})
    tt = au.get("token")
    check(P, "the temporary password signs in", s == 200 and au.get("record", {}).get("mustChangePassword") is True, au)
    s, r = call("GET", "/api/collections/checkins/records", tt)
    check(P, "with a temporary password, no data can be read (not even by whoever reset it)", s in (401, 403) or (s == 200 and not items(r)), r)
    s, r = call("POST", "/api/collections/checkins/records", tt, {"patient": f, "mood": 3, "anxiety": 3, "sleep": 3, "energy": 3})
    check(P, "with a temporary password, nothing can be sent", s in (400, 403), r)
    s, r = call("GET", "/api/steady/me/care-team", tt)
    check(P, "with a temporary password, Steady's routes refuse too", s == 403, r)
    s, r = call("POST", "/api/steady/me/password", tt, {"password": temp, "newPassword": "short"})
    check(P, "a new password needs at least 10 characters", s == 400, r)
    code = {}
    if mail:
        s, r = call("POST", "/api/steady/me/password", tt, {"password": temp, "newPassword": "Chosen-by-admin-1"})
        check(P, "whoever reset it can't finish without the code in the patient's email", s == 400 and "emailCode" in json.dumps(r), r)
        url = ENV.get("MAILSINK_URL", "http://127.0.0.1:8025").rstrip("/")
        with urllib.request.urlopen(url + "/latest?" + urllib.parse.urlencode({"to": emailF, "subject": "finish a password reset"}), timeout=10) as resp:
            m = json.loads(resp.read())
        check(P, "the patient's email names no practice or clinician", not any(w in (m.get("text", "") + m.get("subject", "")).lower() for w in ("psycholog", "practice", "clinical", "dr one")), m)
        code = {"emailCode": re.search(r"is:\s+(\d{6})", m.get("text", "")).group(1)}
    s, ch = call("POST", "/api/steady/me/password", tt, dict({"password": temp, "newPassword": "Fran-new-password-1"}, **code))
    check(P, "the patient chooses a new password", s == 200 and ch.get("record", {}).get("mustChangePassword") is False and ch.get("token"), ch)
    s, r = call("GET", "/api/collections/checkins/records", ch.get("token"))
    check(P, "after choosing a new password the patient sees their data again", s == 200 and items(r), r)
    s, r = call("GET", "/api/collections/notifications/records", doc1, query={"perPage": 200, "sort": "-created"})
    if mail:
        check(P, "the clinician is told when someone else reset their patient's password", any("Password reset for Fran" in i["title"] for i in items(r)), [i["title"] for i in items(r)][:5])
    s, r = call("POST", f"/api/steady/people/{b}/reset-password", doc2)
    check(P, "a clinician can't reset another clinician's patient", s == 404, r)
    s, r = call("POST", f"/api/steady/people/{c}/reset-password", doc2)
    check(P, "a clinician resets their own patient's password", s == 200 and r.get("temporaryPassword"), r)
    s, r = call("POST", f"/api/steady/people/{d1}/reset-password", doc2)
    check(P, "a clinician can't reset a colleague's password", s == 403, r)
    s, r = call("POST", f"/api/steady/people/{d1}/reset-password", adm)
    check(P, "nobody in the app resets the master clinician's password", s == 403, r)
    s, r = call("POST", f"/api/steady/people/{d1}/reset-password", doc1)
    check(P, "the master clinician can't reset their own password here", s == 403, r)
    s, mk = call("POST", "/api/steady/admin/people", doc1, {"role": "admin", "name": "OpenWorks Support", "email": f"support-{tag}@sec.test"})
    check(P, "the master clinician creates a support account with a temporary password", s == 200 and mk.get("temporaryPassword"), mk)
    s, r = call("POST", f"/api/steady/people/{mk.get('id')}/reset-password", doc1)
    check(P, "the master clinician resets an administrator's password", s == 200 and r.get("temporaryPassword"), r)
    s, r = call("POST", "/api/steady/admin/people", doc1, {"role": "clinician", "name": "Dup", "email": S2.email})
    check(P, "an email can only have one account", s == 400, r)
    s, r = call("POST", f"/api/steady/people/{S3.id}/reset-password", doc1, {"twoStep": True})
    check(P, "the master clinician can't clear a clinician's authenticator (only OpenWorks)", s == 403, r)
    s, r = call("POST", f"/api/steady/people/{S3.id}/reset-password", doc1)
    check(P, "the master clinician resets a clinician's password", s == 200 and r.get("temporaryPassword"), r)
    s, r = call("POST", "/api/steady/admin/people", doc1, {"role": "support", "name": "Fake OpenWorks", "email": f"fakesup-{tag}@sec.test"})
    check(P, "nobody in the app creates an OpenWorks account", s != 200 or r.get("role") != "support", r)

    # ---- OpenWorks support: staff and the system, never patients
    O = "OpenWorks support"
    SU = staff(su, f"ow-{tag}@sec.test", "OpenWorks", role="support")
    sup = SU.token
    for path in ("/api/steady/overview", f"/api/steady/patients/{a}/summary", f"/api/steady/patients/{a}/biometrics", f"/api/steady/patients/{a}/radr",
                 f"/api/steady/patients/{a}/radr/explain", f"/api/steady/patients/{a}/notes", f"/api/steady/patients/{a}/export", "/api/steady/export",
                 "/api/steady/audit", "/api/steady/admin/people", "/api/steady/patients-archived"):
        s, r = call("GET", path, sup)
        check(O, f"OpenWorks is refused {path.replace(a, '<id>')}", s in (403, 404), r)
    s, r = call("POST", f"/api/steady/patients/{a}/radr/review", sup, {"key": "radr:sleep:2026-01-01"})
    check(O, "OpenWorks can't mark RADR as reviewed", s in (403, 404), r)
    for coll in ("checkins", "assignments", "biometrics", "notes", "flagreviews", "radrreviews", "auditlog"):
        s, r = call("GET", f"/api/collections/{coll}/records", sup, query={"perPage": 200})
        check(O, f"OpenWorks reads no {coll} through the collections", s in (401, 403, 404) or (s == 200 and not items(r)), r)
    s, r = call("GET", "/api/collections/users/records", sup, query={"perPage": 200})
    check(O, "OpenWorks can't list accounts through the collections", s in (401, 403) or {i["id"] for i in items(r)} <= {SU.id}, [i.get("id") for i in items(r)])
    s, r = call("GET", "/api/steady/support/staff", sup)
    st = r.get("staff", []) if s == 200 else []
    check(O, "OpenWorks sees the practice's staff", s == 200 and d1 in {p["id"] for p in st}, r)
    check(O, "the staff list holds no patients", all(p.get("role") != "patient" for p in st) and a not in {p["id"] for p in st}, [p.get("role") for p in st])
    s, r = call("GET", "/api/steady/support/staff", adm)
    check(O, "only OpenWorks uses the OpenWorks staff list", s == 403, r)
    s, r = call("POST", f"/api/steady/people/{a}/reset-password", sup)
    check(O, "OpenWorks can't reset a patient's password", s in (403, 404), r)
    s, r = call("POST", f"/api/steady/patients/{a}/remind-watch", sup)
    check(O, "OpenWorks can't message patients", s in (403, 404), r)
    s, r = call("POST", f"/api/steady/people/{S4.id}/reset-password", sup, {"twoStep": True})
    s2, cfg = call("GET", "/api/steady/config")
    if cfg.get("deviceLink"):
        check(O, "OpenWorks does a full reset after a lost phone", s == 200 and r.get("temporaryPassword"), r)
    else:
        check(O, "without email for device codes, a full reset is refused (it would hand over the account)", s == 400, r)
    s, r = call("POST", f"/api/steady/admin/people/{S4.id}/active", sup, {"active": True})
    check(O, "OpenWorks restores a stopped account", s == 200 and r.get("active") is True, r)
    s, r = call("POST", f"/api/steady/admin/people/{MX.id}/active", sup, {"active": True})
    check(O, "OpenWorks restores the locked master clinician", s == 200 and r.get("active") is True, r)
    s, r = call("POST", f"/api/steady/admin/people/{SU.id}/active", adm, {"active": False})
    check(O, "nobody in the app stops an OpenWorks account", s == 403, r)
    s, r = call("GET", "/api/steady/feedback", sup)
    check(O, "OpenWorks reads feedback in full", s == 200 and r.get("full") is True, r)

    # ---- sharing a patient with a colleague
    H = "sharing"
    s, r = call("POST", f"/api/steady/patients/{c}/share", doc1, {"clinician": d1, "shared": True})
    check(H, "a clinician can't share someone else's patient", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{a}/share", doc1, {"clinician": d2, "shared": True})
    check(H, "a clinician shares their patient with a colleague", s == 200 and r.get("shared") is True, r)
    s, ov = call("GET", "/api/steady/overview", doc2)
    row = [p for p in ov.get("patients", []) if p["id"] == a]
    check(H, "the colleague sees the shared patient, marked as shared", s == 200 and row and row[0].get("shared") is True and row[0].get("owner") == "Dr One", row)
    s, r = call("GET", f"/api/steady/patients/{a}/summary", doc2)
    check(H, "the colleague can open the shared patient's summary", s == 200 and r.get("shared") is True, r)
    s, r = call("GET", "/api/collections/checkins/records", doc2, query={"filter": f"patient='{a}'"})
    check(H, "the colleague can read the shared patient's check-ins", s == 200 and items(r), r)
    s, r = call("POST", "/api/collections/assignments/records", doc2, {"patient": a, "clinician": d2, "instrument": phq9, "status": "pending"})
    check(H, "sharing is read only: the colleague can't send questionnaires", s in (400, 403, 404), r)
    for path, body in ((f"/api/steady/patients/{a}/label", {"label": "x"}), (f"/api/steady/patients/{a}/deactivate", {}),
                       (f"/api/steady/people/{a}/reset-password", {}), (f"/api/steady/patients/{a}/share", {"clinician": d2, "shared": True})):
        s, r = call("POST", path, doc2, body)
        check(H, f"sharing is read only: {path.split('/')[-1]} is refused", s in (403, 404), r)
    # 1.5: anyone who can see a patient exports them; only their own clinician adds the ID number
    s, r = call("GET", f"/api/steady/patients/{a}/export", doc2, query={"lock": "1"})
    check(H, "a colleague a patient is shared with may export them, once their own clinician adds the ID number", s == 409 and "own clinician" in json.dumps(r), r)
    s, r = call("POST", f"/api/steady/patients/{a}/id-number", doc2, {"kind": "passport", "number": "X1234567"})
    check(H, "a colleague can't add or change the ID number", s == 404, r)
    s, r = call("GET", f"/api/steady/patients/{b}/summary", doc2)
    check(H, "sharing one patient shares nothing else", s == 404, r)
    s, ct = call("GET", "/api/steady/me/care-team", patA)
    check(H, "the patient can see who their data is shared with", s == 200 and ct.get("clinician", {}).get("name") == "Dr One" and any(x["name"] == "Dr Two" for x in ct.get("sharedWith", [])), ct)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"actor='{d2}' && patient='{a}'", "perPage": 50})
    check(H, "the colleague's reads are audit-logged as shared", any("shared" in i["target"] for i in items(logs)), [i["action"] + " " + i["target"] for i in items(logs)])
    s, r = call("POST", f"/api/steady/patients/{a}/share", doc1, {"clinician": d2, "shared": False})
    s, r = call("GET", f"/api/steady/patients/{a}/summary", doc2)
    check(H, "after unsharing the colleague loses access", s == 404, r)
    s, r = call("GET", "/api/collections/checkins/records", doc2, query={"filter": f"patient='{a}'"})
    check(H, "after unsharing the colleague reads no check-ins", s == 200 and not items(r), r)

    # ---- moving a patient to another clinician
    V = "reassigning"
    tokG, g = patient(doc1, "Gita (D1)", "Gita")
    checkin(tokG, g, 4, "G's note")
    s, r = call("POST", f"/api/steady/admin/patients/{g}/reassign", doc2, {"clinician": d2})
    check(V, "a clinician can't take over a colleague's patient", s == 403, r)
    s, r = call("POST", f"/api/steady/admin/patients/{g}/reassign", adm, {"clinician": d2})
    check(V, "the administrator moves a patient to another clinician", s == 200, r)
    s, r = call("GET", "/api/collections/checkins/records", doc2, query={"filter": f"patient='{g}'"})
    check(V, "the new clinician sees the history", s == 200 and items(r), r)
    s, r = call("GET", "/api/collections/checkins/records", doc1, query={"filter": f"patient='{g}'"})
    check(V, "the previous clinician no longer does", s == 200 and not items(r), r)

    # ---- stopping and restoring
    O = "stop and restore"
    s, r = call("POST", f"/api/steady/admin/people/{g}/active", adm, {"active": False})
    s2, r2 = call("GET", "/api/collections/checkins/records", tokG)
    check(O, "the administrator stops a patient's access", s == 200 and (s2 in (401, 403) or not items(r2)), [r, r2])
    s, r = call("POST", f"/api/steady/admin/people/{g}/active", adm, {"active": True})
    check(O, "and restores it", s == 200 and r.get("active") is True, r)
    s, r = call("POST", f"/api/steady/admin/people/{S3.id}/active", doc1, {"active": False})
    check(O, "the master clinician stops a staff account", s == 200, r)
    s, r = call("POST", f"/api/steady/admin/people/{d1}/active", doc1, {"active": False})
    check(O, "the master clinician can't stop their own account", s == 403, r)

    # ---- ID numbers: each export opens with one, so none without it
    E = "exports"
    s, r = call("GET", f"/api/steady/patients/{a}/export", doc1)
    check(E, "an app that can't lock the file gets no export", s == 409 and "update-app" in json.dumps(r), r)
    s, r = call("GET", "/api/steady/export", doc1)
    check(E, "nor everyone's workbook", s == 409 and "update-app" in json.dumps(r), r)
    s, r = call("GET", f"/api/steady/patients/{a}/export", doc1, query={"lock": "1"})
    check(E, "no export before the patient's ID number is on file", s == 409 and "id-number-needed" in json.dumps(r), r)
    sa_id = random_sa_id()
    s, r = call("POST", f"/api/steady/patients/{a}/id-number", doc2, {"kind": "sa", "number": sa_id})
    check(E, "another clinician can't set a patient's ID number", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{a}/id-number", patA, {"kind": "sa", "number": sa_id})
    check(E, "a patient can't set their own ID number through the app", s == 403, r)
    s, r = call("POST", f"/api/steady/patients/{a}/id-number", doc1, {"kind": "sa", "number": sa_id[:-1] + str((int(sa_id[-1]) + 1) % 10)})
    check(E, "an ID number with the wrong check digit is refused", s == 400, r)
    s, r = call("POST", f"/api/steady/patients/{a}/id-number", doc1, {"kind": "sa", "number": sa_id})
    check(E, "their clinician adds a checked ID number, shown only by its last four", s == 200 and r.get("idNumber", {}).get("ending") == sa_id[-4:] and sa_id not in json.dumps(r), r)
    # PocketBase ignores hidden fields in a patient's request (the update rule refuses them too)
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"idNumber": "8001015009087"})
    s2, held = call("GET", f"/api/collections/users/records/{a}", su)
    check(E, "a patient can't change it through the REST API", s in (200, 400, 403, 404) and s2 == 200 and held.get("idNumber") == sa_id, [s, s2])
    s, r = call("GET", f"/api/collections/users/records/{a}", patA)
    check(E, "the REST API never sends it, not even to the patient", sa_id not in json.dumps(r) and "idNumber" not in r, r)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"action='patient.id-number' && patient='{a}'", "perPage": 10})
    check(E, "the access log says it was added, never the number", items(logs) and all(sa_id not in json.dumps(i) for i in items(logs)), items(logs))
    s, ex = call("GET", f"/api/steady/patients/{a}/export", doc1, query={"lock": "1"})
    check(E, "the export carries the file's password apart from the record", s == 200 and (ex.get("lock") or {}).get("value") == sa_id
          and sa_id not in json.dumps(ex.get("patients")), ex.get("lock"))
    rec = (ex.get("patients") or [{}])[0]
    check(E, "the clinician exports a patient's record", s == 200 and len(rec.get("checkins", [])) >= 2 and rec.get("patient", {}).get("id") == a, list(ex))
    check(E, "the export carries questionnaire answers and the questions", any(x.get("answers") for x in rec.get("assessments", [])) and "phq9" in rec.get("instruments", {}), rec.get("assessments"))
    s, allx = call("GET", "/api/steady/export", doc1, query={"lock": "1"})
    ids = {p["patient"]["id"] for p in allx.get("patients", [])}
    check(E, "the full export has the clinician's own patients only", s == 200 and a in ids and c not in ids and g not in ids, sorted(ids))
    s, r = call("GET", f"/api/steady/patients/{a}/export", patA)
    check(E, "patients can't use the export route", s == 403, r)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"actor='{d1}' && action~'export'", "perPage": 50})
    check(E, "exports are audit-logged", {"patient.export", "patients.export"} <= {i["action"] for i in items(logs)}, [i["action"] for i in items(logs)])

    # ---- between practices (docs/SHARING.md): only signed calls from a known server; patients decide
    N = "between practices"
    fake = {"from": "elsewhere", "to": "here", "time": int(time.time() * 1000), "nonce": "abcdefghijklmnop1234",
            "payload": json.dumps({"kind": "sa", "number": sa_id, "requestId": "a" * 24, "clinician": {"id": "x1", "name": "Dr Nobody"}}), "sig": "0" * 64}
    for route in ("link-request", "sync", "patient", "act", "move-export", "move-done"):
        s, r = call("POST", f"/api/steady/peer/{route}", None, {})
        s2, r2 = call("POST", f"/api/steady/peer/{route}", None, fake)
        check(N, f"/api/steady/peer/{route} answers an unsigned or forged call with a plain 404", s == 404 and s2 == 404 and sa_id not in json.dumps(r2), [s, s2])
    s, net = call("GET", "/api/steady/network", doc1)
    check(N, "a clinician sees the practices in the network by name only", s == 200 and all(set(p) <= {"id", "name"} for p in net.get("practices", [])), net)
    if not net.get("on"):
        s, r = call("POST", "/api/steady/linked", doc1, {"practice": "elsewhere", "kind": "sa", "number": sa_id})
        check(N, "outside the network, nobody elsewhere can be asked for", s in (400, 502), r)
    s, r = call("GET", "/api/steady/linked", patA)
    check(N, "patients can't use the other-practice routes", s == 403, r)
    s, r = call("GET", f"/api/steady/patients/{a}/links", doc2)
    check(N, "another clinician can't see who else sees a patient", s == 404, r)
    s, r = call("GET", f"/api/steady/patients/{a}/links", doc1)
    check(N, "the patient's clinician sees where they're registered and that primary care is here", s == 200 and r.get("primary", {}).get("here") is True, r)
    s, r = call("GET", "/api/steady/me/sharing", patA)
    check(N, "a patient sees who asks to see their Steady (nobody yet)", s == 200 and r.get("asks") == [] and r.get("links") == [], r)
    s, r = call("POST", "/api/steady/me/sharing", patA, {"link": "nosuchlink00000", "answer": "yes"})
    check(N, "a patient can't answer a request that isn't theirs", s == 404, r)
    for col in ("peerlinks", "remotepatients", "peernonces"):
        s1, r1 = call("GET", f"/api/collections/{col}/records", patA)
        s2, r2 = call("GET", f"/api/collections/{col}/records", doc1)
        check(N, f"{col} isn't open through the REST API", s1 in (403, 404) and s2 in (403, 404), [s1, s2])
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"primaryPeer": "elsewhere", "primaryLink": "x"})
    s2, me = call("GET", f"/api/collections/users/records/{a}", su)
    check(N, "a patient can't set who their primary clinician is through the REST API", s in (200, 400, 403, 404) and s2 == 200 and not me.get("primaryPeer") and not me.get("primaryLink"), [s, s2])
    # 1.5: medication reminders (lib/meds.js): their own clinician sets them, the patient answers
    s, r = call("GET", "/api/collections/medications/records", doc1)
    check(N, "medication reminders aren't open through the REST API", s in (403, 404), r)
    s, r = call("GET", "/api/collections/medlog/records", patA)
    check(N, "nor the answers to them", s in (403, 404), r)
    s, r = call("POST", f"/api/steady/patients/{a}/medications", patA, {"name": "x", "schedule": {"times": ["08:00"]}})
    check(N, "a patient can't set their own medication reminders", s == 403, r)
    s, r = call("POST", f"/api/steady/patients/{a}/medications", doc2, {"name": "x", "schedule": {"times": ["08:00"]}})
    check(N, "another clinician can't set a patient's medication reminders", s in (403, 404), r)
    s, r = call("POST", "/api/steady/me/medications", patA, {"medication": "nosuchmed000000", "at": 1, "taken": True})
    check(N, "a patient can't answer a reminder that isn't theirs", s == 404, r)
    # 1.5: moving a patient's Steady (lib/moves.js): only through the practice and the patient
    s, r = call("GET", "/api/steady/me/move", patA)
    check(N, "a patient sees no move until one is asked for and their practice agrees", s == 200 and r.get("move") is None, r)
    s, r = call("POST", "/api/steady/me/move", patA, {"move": "nosuchmove00000", "answer": "yes"})
    check(N, "a patient can't answer a move that isn't waiting for them", s == 400, r)
    s, r = call("POST", f"/api/steady/patients/{a}/move", doc2, {"action": "answer", "yes": True})
    check(N, "another clinician can't answer for a patient's move", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{a}/move", doc1, {"action": "release", "name": "Dr One", "agree": True})
    check(N, "nothing is released while nothing has moved", s == 400, r)
    s, r = call("POST", "/api/steady/move/claim", None, {"code": "A" * 32, "password": "a long enough password"})
    check(N, "a made-up move code signs nobody in", s == 400 and "token" not in r, r)
    s, r = call("GET", "/api/collections/patientmoves/records", doc1)
    check(N, "patientmoves isn't open through the REST API", s in (403, 404), r)
    s, r = call("PATCH", f"/api/collections/users/records/{a}", patA, {"movedTo": "Elsewhere", "moveCode": "x"})
    s2, me = call("GET", f"/api/collections/users/records/{a}", su)
    check(N, "a patient can't mark themselves moved through the REST API", s2 == 200 and not me.get("movedTo") and not me.get("moveCode"), [s, s2])

    # ---- a patient deleting their account (asked in the app, done by the practice)
    X = "account deletion"
    patX, x, _, xpw = patient(doc1, "Xola (delete)", "Xola", want_password=True)
    checkin(patX, x, note="DELETE-ME-" + tag)
    s, r = call("POST", f"/api/steady/patients/{x}/delete-account", doc1)
    check(X, "the practice can't delete a patient who hasn't asked (while active)", s == 400, r)
    s, r = call("POST", "/api/steady/me/delete-request", patX, {"password": "wrong-password"})
    check(X, "asking needs the patient's password", s == 400, r)
    s, r = call("POST", "/api/steady/me/delete-request", doc2, {"password": "x"})
    check(X, "staff can't ask on a patient's behalf", s == 403, r)
    s, r = call("POST", "/api/steady/me/delete-request", patX, {"password": xpw})
    check(X, "the patient asks, and is told how long it takes", s == 200 and r.get("days") == 30 and r.get("requestedAt"), r)
    s, r = call("GET", f"/api/steady/patients/{x}/summary", doc1)
    check(X, "their clinician sees the request", s == 200 and r.get("deletionRequestedAt"), r.get("deletionRequestedAt"))
    s, r = call("GET", f"/api/collections/users/records/{x}", patX)
    check(X, "the patient can't clear the request themselves", s == 200, r)
    s, r = call("PATCH", f"/api/collections/users/records/{x}", patX, {"deletionRequestedAt": ""})
    s2, r2 = call("GET", f"/api/steady/patients/{x}/summary", doc1)
    check(X, "...through the records API either", r2.get("deletionRequestedAt"), [s, r])
    s, r = call("POST", f"/api/steady/patients/{x}/delete-account", doc2)
    check(X, "another clinician can't delete someone else's patient", s == 404, r)
    s, r = call("POST", f"/api/steady/patients/{x}/delete-account", doc1)
    check(X, "their clinician deletes the account", s == 200 and r.get("deleted") is True, r)
    s, r = call("GET", "/api/collections/checkins/records", su, query={"filter": f"note~'DELETE-ME-{tag}'"})
    check(X, "the patient's check-ins went with it", s == 200 and not items(r), r)
    s, r = call("GET", "/api/collections/checkins/records", patX)
    check(X, "the deleted account's session no longer works", s in (401, 403, 404) or not items(r), [s, r])
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"target='user:{x}'", "perPage": 50})
    check(X, "the access log keeps the request and the deletion", {"patient.delete_request", "patient.delete"} <= {i["action"] for i in items(logs)}, [i["action"] for i in items(logs)])

    operator_agreement(su, tag, adm, sup, doc2, patA)
    community_sign_in(su, tag, adm, sup, doc2, patA, doc1, d2, AD.id)
    community_from_fleet(doc2)

    # ---- RADR, its explanations and reviews, and the clinician's own daily words
    Q = "RADR"
    s, r = call("GET", f"/api/steady/patients/{a}/radr", doc1)
    check(Q, "the clinician opens RADR for their patient", s == 200 and "days" in r and "concordance" in r, list(r)[:6])
    s, r = call("GET", f"/api/steady/patients/{c}/radr", S2.token)
    check(Q, "and another clinician's own patient's RADR for theirs", s == 200, r)
    s, r = call("GET", f"/api/steady/patients/{a}/radr", doc2)
    check(Q, "RADR follows the same rules: someone else's patient is refused", s == 404, r)
    s, r = call("GET", f"/api/steady/patients/{a}/radr", adm)
    check(Q, "administrators can't open RADR", s in (403, 404), r)
    s, r = call("GET", f"/api/steady/patients/{a}/radr", patA)
    check(Q, "patients can't open RADR", s == 403, r)
    # a patient whose watch data is away from usual on the latest day: flags to review
    patR, rid = patient(doc1, "Rhoda (RADR)", "Rhoda")
    call("POST", "/api/steady/consent", patR, {"kind": "wearable", "version": "wearable-2", "accepted": True})
    s, r = call("POST", "/api/steady/biometrics", patR, {"platform": "android", "days": radrdata.days()})
    check(Q, "a patient shares eight weeks of watch data", s == 200 and r.get("saved") == 56, r)
    s, rr = call("GET", f"/api/steady/patients/{rid}/radr", doc1)
    flags = rr.get("flags", []) if s == 200 else []
    check(Q, "RADR lists the domains away from usual as flags, none reviewed yet", len(flags) >= 2 and all(f.get("reviewed") is None for f in flags),
          [f.get("key") for f in flags])
    key = flags[0]["key"] if flags else "radr:sleep:2026-01-01"
    s, x = call("GET", f"/api/steady/patients/{rid}/radr/explain", doc1)
    sl = (x.get("measures") or {}).get("sleep_min", {}) if s == 200 else {}
    check(Q, "the clinician reads why, in plain words, with the data behind it",
          s == 200 and "away from this person's usual" in x.get("words", "") and "Usually" in sl.get("words", "")
          and len((sl.get("baseline") or {}).get("values", [])) >= 14 and len(sl.get("window", [])) == 3, [s, x.get("words"), sl.get("words")])
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"action='patient.radr.explain' && patient='{rid}' && actor='{d1}'"})
    check(Q, "reading it is written to the access log", items(logs), logs)
    # who may read and mark it: the patient's clinician, or a colleague it's shared with
    patO, _ = patient(doc2, "Olu (D2)", "Olu")
    for who, tok in (("another clinician", doc2), ("the practice admin", adm), ("the patient", patR), ("another clinician's patient", patO)):
        s, r = call("GET", f"/api/steady/patients/{rid}/radr/explain", tok)
        check(Q, f"{who} can't read RADR's reasoning", s in (403, 404), [s, str(r)[:120]])
        s, r = call("POST", f"/api/steady/patients/{rid}/radr/review", tok, {"key": key, "note": "x"})
        check(Q, f"{who} can't mark RADR as reviewed", s in (403, 404), [s, str(r)[:120]])
    s, r = call("POST", f"/api/steady/patients/{rid}/radr/review", doc1, {"key": "radr:sleep:2020-01-01"})
    check(Q, "only a flag on the latest day can be marked", s == 400, r)
    s, r = call("POST", f"/api/steady/patients/{rid}/share", doc1, {"clinician": d2, "shared": True})
    s, r = call("GET", f"/api/steady/patients/{rid}/radr/explain", doc2)
    check(Q, "a colleague the patient is shared with reads the reasoning", s == 200 and r.get("flags"), [s, str(r)[:120]])
    s, r = call("POST", f"/api/steady/patients/{rid}/radr/review", doc2, {"key": key, "note": "Seen at supervision."})
    check(Q, "and marks a flag as reviewed: who and when", s == 200 and r.get("reviewed", {}).get("by") == "Dr Two" and r["reviewed"].get("at"), r)
    s, r = call("POST", f"/api/steady/patients/{rid}/share", doc1, {"clinician": d2, "shared": False})
    s, r = call("POST", f"/api/steady/patients/{rid}/radr/review", doc2, {"key": key})
    check(Q, "after unsharing, the colleague can't mark it", s == 404, r)
    s, r = call("GET", f"/api/steady/patients/{rid}/radr/explain", doc2)
    check(Q, "or read it", s == 404, r)
    s, rr = call("GET", f"/api/steady/patients/{rid}/radr", doc1)
    mine = [f for f in rr.get("flags", []) if f.get("key") == key]
    check(Q, "the clinician sees who reviewed it", mine and (mine[0].get("reviewed") or {}).get("by") == "Dr Two", mine)
    for who, tok in (("the patient", patR), ("the clinician", doc1), ("the practice admin", adm)):
        s, r = call("GET", "/api/collections/radrreviews/records", tok, query={"perPage": 200})
        check(Q, f"{who} reads no RADR reviews through the collections", s in (401, 403, 404) or (s == 200 and not items(r)), [s, str(r)[:120]])
    s, r = call("GET", f"/api/collections/users/records/{rid}", patR)
    check(Q, "the patient's own record shows nothing of RADR or its reviews", s == 200 and "radrLatest" not in r and "Dr Two" not in json.dumps(r), sorted(r))
    s, ov = call("GET", "/api/steady/overview", doc1)
    row = [p for p in ov.get("patients", []) if p["id"] == rid]
    check(Q, "in the list RADR is an ordering, never an alert", row and row[0].get("radr", {}).get("level") in ("away", "reviewed")
          and row[0].get("attention", {}).get("why", {}).get("kind") in ("radr", "none", "other"), row[0].get("radr") if row else row)
    Q = "daily words"
    s, qd1 = call("POST", "/api/collections/quotes/records", doc1, {"text": "One step at a time.", "createdBy": d1, "active": True})
    check(Q, "a clinician adds words for their patients' daily start", s == 200, qd1)
    s, r = call("POST", "/api/collections/quotes/records", doc2, {"text": "Not mine to add.", "createdBy": d1, "active": True})
    check(Q, "nobody adds words in someone else's name", s in (400, 403), r)
    s, r = call("POST", "/api/collections/quotes/records", patA, {"text": "Patient words", "createdBy": a, "active": True})
    check(Q, "patients can't add words", s in (400, 403), r)
    s, r = call("GET", "/api/collections/quotes/records", patA)
    check(Q, "a patient sees their own clinician's words", s == 200 and any(i["id"] == qd1.get("id") for i in items(r)), r)
    s, r = call("GET", "/api/collections/quotes/records", patC)
    check(Q, "another clinician's patient doesn't", s == 200 and not any(i["id"] == qd1.get("id") for i in items(r)), r)
    s, r = call("PATCH", f"/api/collections/quotes/records/{qd1.get('id')}", doc2, {"text": "changed"})
    check(Q, "only the author edits them", s in (403, 404), r)

    # ---- the Sorted feed
    I = "Sorted feed"
    key = ENV.get("STEADY_INTEGRATION_KEY", "")
    s, r = call("GET", "/api/steady/integration/patients", raw=True)
    if len(key) < 32:
        check(I, "without a key configured the feed doesn't exist", s == 404, r[:100])
        return
    def feed(path, k, email):
        req = urllib.request.Request(BASE + path, headers={"Authorization": "Bearer " + k, "X-Steady-Clinician": email})
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return resp.status, json.loads(resp.read())
        except urllib.error.HTTPError as err:
            return err.code, {}
    s, r = feed("/api/steady/integration/patients", "x" * 40, S1.email)
    check(I, "a wrong key is refused", s == 401, r)
    s, r = feed("/api/steady/integration/patients", key, "nobody@sec.test")
    check(I, "an unknown clinician gets nothing", s == 404, r)
    s, r = feed("/api/steady/integration/patients", key, S1.email)
    check(I, "Sorted lists the clinician's own patients", s == 200 and a in {p["id"] for p in r.get("patients", [])} and c not in {p["id"] for p in r.get("patients", [])}, r)
    s, r = feed(f"/api/steady/integration/patients/{a}/feed", key, S1.email)
    check(I, "Sorted reads a patient's feed", s == 200 and r.get("checkins") and "flags" in r, list(r))
    check(I, "the feed leaves out item-level answers", all("answers" not in x for x in r.get("assessments", [])), r.get("assessments"))
    s, r = feed(f"/api/steady/integration/patients/{c}/feed", key, S1.email)
    check(I, "Sorted can't read another clinician's patient", s == 404, r)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"action='integration.feed' && patient='{a}'"})
    check(I, "feed reads are audit-logged", items(logs), logs)

def operator_agreement(su, tag, adm, sup, doc2, patA):
    """The operator agreement with OpenWorks: any staff member reads it, only the master clinician
    signs it (after confirming it's them), and nobody changes or deletes a signed copy."""
    G = "operator agreement"
    OA = "/api/steady/operator-agreement"
    MO = staff(su, f"op-{tag}@sec.test", "Dr Operator", master=True)
    s, st = call("GET", OA, MO.token)
    brief = lambda r: {k: v for k, v in r.items() if k != "text"} if isinstance(r, dict) else r
    check(G, "the master clinician reads the agreement and may sign it",
          s == 200 and st.get("canSign") is True and "Operator agreement" in st.get("text", "") and st.get("version"), [s, brief(st)])
    for label, tok in (("another clinician", doc2), ("the practice admin", adm), ("OpenWorks support", sup)):
        s, r = call("GET", OA, tok)
        check(G, f"{label} reads it, without the practice's details or the right to sign", s == 200 and r.get("canSign") is False and "prefill" not in r, [s, brief(r)])
    s, r = call("GET", OA, patA)
    check(G, "a patient can't read it", s == 403, r)
    fields = {"practiceName": f"Security Test Practice {tag}", "registration": "PR 0000000", "address": "1 Test Street, Gqeberha",
              "email": "practice@sec.test", "phone": "041 000 0000", "informationOfficer": {"master": True}}
    body = {"version": st.get("version"), "sha256": st.get("sha256"), "authorised": True, "signature": "Dr Operator Example", "fields": fields}
    for label, tok in (("another clinician", doc2), ("the practice admin", adm), ("OpenWorks support", sup), ("a patient", patA)):
        s, r = call("POST", OA + "/sign", tok, body)
        check(G, f"{label} can't sign it", s == 403, r)
    s, r = call("POST", OA + "/sign", MO.token, body, confirm=False)
    check(G, "signing asks the master clinician to confirm it's them", s == 403 and r.get("data", {}).get("confirm", {}).get("code") == "confirm_needed", r)
    s, r = call("POST", OA + "/sign", MO.token, dict(body, version="0.0"))
    check(G, "only the version that was shown can be signed", s == 400, r)
    s, r = call("POST", OA + "/sign", MO.token, dict(body, authorised=False))
    check(G, "the signer must confirm they're authorised to sign for the practice", s == 400, r)
    s, r = call("POST", OA + "/sign", MO.token, dict(body, fields=dict(fields, address="x" * 5000)))
    check(G, "an over-long field is refused, not cut short", s == 400, r)
    s, r = call("POST", OA + "/sign", MO.token, dict(body, fields=dict(fields, informationOfficer={"master": False, "name": "Ms Officer"})))
    check(G, "naming another Information Officer needs their email and phone", s == 400, r)
    s, signed = call("POST", OA + "/sign", MO.token, body)
    check(G, "the master clinician signs", s == 200 and signed.get("version") == st.get("version") and signed.get("sha256") == st.get("sha256"), [s, brief(signed)])
    check(G, "the signed copy records who signed, when, from where and with what",
          signed.get("signerEmail") == MO.email and signed.get("signedAt") and signed.get("ip") and signed.get("userAgent"),
          {k: signed.get(k) for k in ("signerEmail", "signedAt", "ip", "userAgent")})
    check(G, "the master clinician is the Information Officer unless the practice names someone else",
          signed.get("fields", {}).get("informationOfficer", {}).get("email") == MO.email, signed.get("fields"))
    s, r = call("GET", OA, doc2)
    check(G, "every staff member sees that it's signed", s == 200 and r.get("signed") is True, brief(r))
    for label, tok in (("the master clinician", MO.token), ("the practice admin", adm), ("OpenWorks support", sup)):
        s, r = call("GET", OA + "/signed", tok)
        latest = (r.get("latest") or {}) if isinstance(r, dict) else {}
        check(G, f"{label} opens the signed copy", s == 200 and latest.get("id") == signed.get("id") and latest.get("text") == st.get("text"), [s, latest.get("id")])
    for label, tok in (("another clinician", doc2), ("a patient", patA)):
        s, r = call("GET", OA + "/signed", tok)
        check(G, f"{label} can't open the signed copy", s == 403, r)
    rid = signed.get("id", "x")
    forged = {"version": "9.9", "sha256": "0" * 64, "text": "forged", "signature": "x", "signedAt": "2026-01-01 00:00:00.000Z"}
    for label, tok in (("the master clinician", MO.token), ("OpenWorks support", sup), ("a superuser", su)):
        s, r = call("PATCH", f"/api/collections/operator_agreements/records/{rid}", tok, {"signature": "Someone else"})
        check(G, f"{label} can't change a signed copy", s in (400, 403, 404), [s, str(r)[:150]])
        s, r = call("DELETE", f"/api/collections/operator_agreements/records/{rid}", tok)
        check(G, f"{label} can't delete one", s in (400, 403, 404), [s, str(r)[:150]])
        s, r = call("POST", "/api/collections/operator_agreements/records", tok, forged)
        check(G, f"{label} can't add one around the app", s in (400, 403, 404), [s, str(r)[:150]])
    s, r = call("GET", "/api/collections/operator_agreements/records", MO.token)
    check(G, "app accounts can't list signed copies through the collections", s in (401, 403, 404) or not items(r), [s, str(r)[:150]])
    s, r = call("GET", f"/api/collections/operator_agreements/records/{rid}", su)
    check(G, "the signed copy is unchanged", s == 200 and r.get("signature") == "Dr Operator Example", r.get("signature") if isinstance(r, dict) else r)
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": f"actor='{MO.id}' && action='operator-agreement.sign'"})
    check(G, "signing is written to the audit log", s == 200 and items(logs), logs)


def community_sign_in(su, tag, adm, sup, doc2, patA, master, d2, adm_id):
    """The community, inside Steady: a short note for the sign-in bridge, signed with the
    practice's key (HMAC-SHA256), for clinicians and the practice admin (the forum shows them
    the Steady manual only) the master clinician has added, and OpenWorks support, with
    two-step sign-in on. Never for patients or staff without two-step sign-in."""
    G = "community sign-in"
    R = "/api/steady/community/sign-in"
    key = ENV.get("STEADY_COMMUNITY_KEY", "")
    bridge = ENV.get("STEADY_COMMUNITY_SIGNIN", "https://signin.steady.test").rstrip("/").lower()
    s, cfg = call("GET", "/api/steady/config")
    s, r = call("POST", R, doc2, {})
    if len(key) < 32:
        check(G, "without a key configured the route doesn't exist", s == 404, [s, r])
        check(G, "and the app gets no Community tab", cfg.get("communityUrl") == "", cfg.get("communityUrl"))
        return
    check(G, "the app gets the Community tab", cfg.get("communityUrl", "").startswith("https://"), cfg.get("communityUrl"))
    # staff accounts made after 1.2 start outside the community: the master clinician adds them
    check(G, "a clinician the practice hasn't added is refused", s == 403 and "added you" in str(r.get("message", "")), [s, r])
    s, r = call("POST", "/api/steady/practice/community", doc2, {"user": d2, "on": True})
    check(G, "only the master clinician adds people", s == 403, [s, r])
    for uid in (d2, adm_id):
        s, r = call("POST", "/api/steady/practice/community", master, {"user": uid, "on": True})
        check(G, "the master clinician adds them", s == 200 and r.get("community") is True, [s, r])
    s, r = call("POST", R, doc2, {})
    check(G, "a clinician gets a note for the bridge", s == 200 and str(r.get("url", "")).startswith(bridge + "/enter?p="), [s, r])

    def note_of(resp):
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(resp.get("url", "")).query)
        return q.get("p", [""])[0], q.get("s", [""])[0]
    p, sig = note_of(r)
    good = hmac.compare_digest(hmac.new(key.encode(), p.encode(), hashlib.sha256).hexdigest(), sig)
    check(G, "the note is signed with the practice's key", good, sig)
    try:
        note = json.loads(p)
    except ValueError:
        note = {}
    check(G, "it names the bridge, the account and its role, once, for two minutes",
          note.get("aud") == bridge and note.get("role") == "clinician" and len(note.get("jti", "")) >= 16
          and note.get("sub") and "@" in note.get("email", "") and note.get("exp", 0) - note.get("iat", 0) == 120, note)
    check(G, "and nothing else", set(note) == {"v", "aud", "jti", "sub", "email", "name", "role", "iat", "exp"}, sorted(note))
    s, r2 = call("POST", R, doc2, {})
    check(G, "each note is a new one", s == 200 and json.loads(note_of(r2)[0] or "{}").get("jti") != note.get("jti"), r2)
    s, r = call("POST", R, sup, {})
    check(G, "OpenWorks support gets one too, as support", s == 200 and json.loads(note_of(r)[0] or "{}").get("role") == "support", [s, r])
    s, r = call("POST", R, adm, {})
    check(G, "the practice admin gets one too, as admin", s == 200 and json.loads(note_of(r)[0] or "{}").get("role") == "admin", [s, r])
    N = staff(su, f"cf-n-{tag}@sec.test", "Dr NoCode", two_step=False)
    for label, tok in (("a patient", patA), ("staff without two-step sign-in", N.token), ("nobody signed in", None)):
        s, r = call("POST", R, tok, {})
        check(G, f"{label} is refused", s in (401, 403), [s, r])
    s, logs = call("GET", "/api/collections/auditlog/records", su, query={"filter": "action='account.community-sign-in'"})
    check(G, "each note is written to the access log", s == 200 and len(items(logs)) >= 3, logs)



def community_from_fleet(doc2):
    """Since 1.2 the fleet view switches the community on and off for a server, with the fleet
    key (POST /api/steady/fleet/community), and its setting wins over the .env lines. Against the
    real PocketBase: 1.2.0 read the stored setting wrongly and saw the community as off."""
    G = "community from the fleet view"
    fk = ENV.get("STEADY_FLEET_KEY", "")
    old = ENV.get("STEADY_COMMUNITY_KEY", "")
    if len(fk) < 16 or len(old) < 32:
        return
    F = {"X-Steady-Fleet": fk}
    forum = ENV.get("STEADY_COMMUNITY_URL", "https://community.steady.test").rstrip("/").lower()
    bridge = ENV.get("STEADY_COMMUNITY_SIGNIN", "https://signin.steady.test").rstrip("/").lower()
    new = secrets.token_hex(20)
    s, r = call("POST", "/api/steady/fleet/community", None, {"on": True, "forum": forum, "signin": bridge, "key": new, "openworks": True}, headers=F)
    check(G, "the fleet view switches it on with its key", s == 200, [s, r])
    s, cfg = call("GET", "/api/steady/config")
    check(G, "and the app gets the Community tab", cfg.get("communityUrl") == forum and cfg.get("communitySupport") is True, [cfg.get("communityUrl"), cfg.get("communitySupport")])
    s, r = call("POST", "/api/steady/community/sign-in", doc2, {})
    q = urllib.parse.parse_qs(urllib.parse.urlsplit(r.get("url", "") if isinstance(r, dict) else "").query)
    p, sig = q.get("p", [""])[0], q.get("s", [""])[0]
    check(G, "notes are signed with the key the fleet view sent", s == 200 and hmac.compare_digest(hmac.new(new.encode(), p.encode(), hashlib.sha256).hexdigest(), sig), [s, r])
    s, st = call("GET", "/api/steady/fleet", None, headers=F)
    c = st.get("community", {}) if isinstance(st, dict) else {}
    check(G, "the fleet view sees it on, run by the fleet view, with its members", s == 200 and c.get("on") is True and c.get("fleet") is True and len(c.get("members", [])) >= 1, [s, c])
    check(G, "and never the key", new not in json.dumps(st) and old not in json.dumps(st), "key in the fleet summary")
    s, r = call("POST", "/api/steady/fleet/community", None, {"on": False}, headers=F)
    s2, cfg = call("GET", "/api/steady/config")
    s3, r3 = call("POST", "/api/steady/community/sign-in", doc2, {})
    check(G, "switched off: no Community tab and no notes", s == 200 and cfg.get("communityUrl") == "" and s3 == 404, [s, cfg.get("communityUrl"), s3])
    # back as it was for the tests after this one (the .env key and addresses, now set by the fleet view)
    s, r = call("POST", "/api/steady/fleet/community", None, {"on": True, "forum": forum, "signin": bridge, "key": old, "openworks": True}, headers=F)
    check(G, "and on again", s == 200, [s, r])


if __name__ == "__main__":
    for k in ("SUPERUSER_EMAIL", "SUPERUSER_PASSWORD"):
        if k not in ENV:
            sys.exit(f"{k} not set (run deploy/test/start.sh first)")
    main()
