/*
 * Steady - a patient's ID number: a South African ID number (checked: 13 digits, a real date of
 * birth, the citizenship digit and the check digit) or, for someone without one, a passport or
 * other national ID number. The clinician adds it; exports need it (each PDF and workbook opens
 * with it), and it's how another practice finds the patient to ask to see them.
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

var KINDS = { sa: "South African ID", passport: "Passport or other ID" };

/** The check digit of a South African ID number (Luhn). */
function luhnOk(digits) {
  var sum = 0;
  for (var i = 0; i < digits.length; i++) {
    var d = digits.charCodeAt(digits.length - 1 - i) - 48;
    if (i % 2 === 1) { d *= 2; if (d > 9) d -= 9; }
    sum += d;
  }
  return sum % 10 === 0;
}

function realDay(yy, mm, dd) {
  if (mm < 1 || mm > 12 || dd < 1) return false;
  // either century will do (the number doesn't say which)
  return [1900, 2000].some(function (c) {
    var t = new Date(Date.UTC(c + yy, mm - 1, dd));
    return t.getUTCFullYear() === c + yy && t.getUTCMonth() === mm - 1 && t.getUTCDate() === dd;
  });
}

/**
 * Checks and tidies an ID number: { ok: true, kind, value } or { ok: false, error } (in words a
 * clinician can act on). kind: "sa" or "passport".
 */
function check(kind, raw) {
  kind = String(kind || "");
  if (!KINDS[kind]) return { ok: false, error: "Choose South African ID, or passport or other ID." };
  if (kind === "sa") {
    var v = String(raw || "").replace(/[\s-]/g, "");
    if (!/^\d{13}$/.test(v)) return { ok: false, error: "A South African ID number has 13 digits." };
    if (!realDay(Number(v.slice(0, 2)), Number(v.slice(2, 4)), Number(v.slice(4, 6)))) {
      return { ok: false, error: "The first six digits of an ID number are a date of birth (YYMMDD). Check them." };
    }
    if ("012".indexOf(v.charAt(10)) < 0) return { ok: false, error: "The 11th digit of an ID number is 0, 1 or 2. Check the number." };
    if (!luhnOk(v)) return { ok: false, error: "That isn't a valid ID number: its last digit doesn't match. Check for a typing mistake." };
    return { ok: true, kind: kind, value: v };
  }
  var p = String(raw || "").replace(/[\s-]/g, "").toUpperCase();
  if (!/^[A-Z0-9]{6,20}$/.test(p)) return { ok: false, error: "A passport or other ID number is 6 to 20 letters and digits." };
  return { ok: true, kind: kind, value: p };
}

/** What a screen may show of it: the kind and the last four characters. */
function brief(user) {
  var v = user.getString("idNumber");
  if (!v) return null;
  var kind = user.getString("idKind") || "sa";
  return { kind: kind, label: KINDS[kind] || kind, ending: v.slice(-4) };
}

module.exports = { KINDS: KINDS, check: check, brief: brief, luhnOk: luhnOk };
