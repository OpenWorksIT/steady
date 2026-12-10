// SPDX-License-Identifier: AGPL-3.0-or-later
// Run with: node --test server/tests
const test = require("node:test");
const assert = require("node:assert/strict");

const S = require("../pb_hooks/lib/schedule.js");

const SAST = 120; // minutes
// a local time in Johannesburg, as UTC ms
const at = (day, hm) => Date.parse(day + "T" + hm + ":00+02:00");

test("schedules: checked and tidied, in words a clinician can read", () => {
  const v = S.validate({ times: ["21:00", "08:00", "08:00", "nope"], every: 1, unit: "day" }, "2026-12-10");
  assert.equal(v.ok, true);
  assert.deepEqual(v.schedule, { times: ["08:00", "21:00"], every: 1, unit: "day", days: [], start: "2026-12-10", end: "" });
  assert.match(S.validate({ times: [] }, "2026-12-10").error, /at least one time/);
  assert.match(S.validate({ times: ["08:00"], unit: "week", every: 60 }, "2026-12-10").error, /1 to 52/);
  assert.match(S.validate({ times: ["08:00"], start: "2026-12-10", end: "2026-12-01" }, "2026-12-10").error, /before the first/);
  assert.match(S.validate({ times: ["08:00"], start: "2026-02-30" }, "2026-12-10").error, /date like/);
  // a week without days repeats on the start's weekday (10 Dec 2026 is a Thursday)
  assert.deepEqual(S.validate({ times: ["08:00"], unit: "week" }, "2026-12-10").schedule.days, [4]);
  assert.equal(S.describe(S.validate({ times: ["08:00", "21:00"], unit: "day" }, "2026-12-10").schedule), "every day at 08:00 and 21:00");
  assert.equal(S.describe(S.validate({ times: ["19:00"], unit: "week", every: 2, days: [4, 1] }, "2026-12-10").schedule),
    "every 2 weeks on Monday and Thursday at 19:00");
  assert.equal(S.describe(S.validate({ times: ["09:30"], unit: "month", every: 3, end: "2027-12-31" }, "2026-12-10").schedule),
    "every 3 months on day 10 at 09:30, until 2027-12-31");
  assert.equal(S.describe(S.validate({ times: ["15:00"], unit: "once" }, "2026-12-10").schedule), "once, on 2026-12-10 at 15:00");
});

test("schedules: the next time it reaches the patient, where they are", () => {
  const daily = S.validate({ times: ["08:00", "21:00"], unit: "day" }, "2026-12-10").schedule;
  assert.equal(S.nextSlot(daily, at("2026-12-10", "07:00"), SAST), at("2026-12-10", "08:00"));
  assert.equal(S.nextSlot(daily, at("2026-12-10", "08:00"), SAST), at("2026-12-10", "21:00"), "strictly after");
  assert.equal(S.nextSlot(daily, at("2026-12-10", "22:00"), SAST), at("2026-12-11", "08:00"));
  // before the first day: the first day's first time
  assert.equal(S.nextSlot(daily, at("2026-12-01", "12:00"), SAST), at("2026-12-10", "08:00"));
  // every 3 days
  const third = S.validate({ times: ["20:00"], unit: "day", every: 3 }, "2026-12-10").schedule;
  assert.equal(S.nextSlot(third, at("2026-12-10", "20:30"), SAST), at("2026-12-13", "20:00"));
  // every 2 weeks on Monday and Thursday (starting Thursday 10 Dec: that week, then two weeks on)
  const fortnight = S.validate({ times: ["19:00"], unit: "week", every: 2, days: [1, 4] }, "2026-12-10").schedule;
  assert.equal(S.nextSlot(fortnight, at("2026-12-10", "12:00"), SAST), at("2026-12-10", "19:00"));
  assert.equal(S.nextSlot(fortnight, at("2026-12-10", "20:00"), SAST), at("2026-12-21", "19:00"), "Monday 14 Dec is the week off");
  assert.equal(S.nextSlot(fortnight, at("2026-12-21", "20:00"), SAST), at("2026-12-24", "19:00"));
  // monthly on the 31st falls back to the month's last day
  const monthly = S.validate({ times: ["09:00"], unit: "month" }, "2027-01-31").schedule;
  assert.equal(S.nextSlot(monthly, at("2027-02-01", "00:00"), SAST), at("2027-02-28", "09:00"));
  assert.equal(S.nextSlot(monthly, at("2027-02-28", "10:00"), SAST), at("2027-03-31", "09:00"));
  // once, and an end
  const once = S.validate({ times: ["15:00"], unit: "once" }, "2026-12-10").schedule;
  assert.equal(S.nextSlot(once, at("2026-12-10", "10:00"), SAST), at("2026-12-10", "15:00"));
  assert.equal(S.nextSlot(once, at("2026-12-10", "15:00"), SAST), null);
  const ends = S.validate({ times: ["08:00"], unit: "day", end: "2026-12-11" }, "2026-12-10").schedule;
  assert.equal(S.nextSlot(ends, at("2026-12-11", "09:00"), SAST), null);
  // another time zone: 08:00 in London is 10:00 in Johannesburg
  assert.equal(S.nextSlot(daily, at("2026-12-10", "09:00"), 0), at("2026-12-10", "10:00"));
  // every slot in a window
  assert.deepEqual(S.slotsBetween(daily, at("2026-12-10", "00:00"), at("2026-12-11", "12:00"), SAST),
    [at("2026-12-10", "08:00"), at("2026-12-10", "21:00"), at("2026-12-11", "08:00")]);
});

test("schedules: the presets, at a time, and back again", () => {
  const w = S.fromRepeat("weekly", "19:30", "2026-12-10");
  assert.deepEqual(w, { times: ["19:30"], every: 1, unit: "week", days: [4], start: "2026-12-10", end: "" });
  assert.equal(S.repeatName(w), "weekly");
  assert.equal(S.repeatName(S.fromRepeat("quarterly", "08:00", "2026-12-10")), "quarterly");
  assert.equal(S.repeatName(S.fromRepeat("once", "08:00", "2026-12-10")), "once");
  assert.equal(S.repeatName(S.validate({ times: ["08:00", "20:00"], unit: "day" }, "2026-12-10").schedule), "custom");
  assert.equal(S.repeatName(S.validate({ times: ["08:00"], unit: "week", days: [1, 3] }, "2026-12-10").schedule), "custom");
  assert.equal(S.fromRepeat("hourly", "08:00", "2026-12-10"), null);
});
