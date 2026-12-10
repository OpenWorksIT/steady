// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_test/flutter_test.dart';
import 'package:steady/schedule.dart';
import 'package:steady/services/meds.dart';

void main() {
  test('a schedule says itself in the server\'s words', () {
    final today = DateTime(2026, 12, 10); // a Thursday
    expect(Schedule.preset('weekly', '19:30', today).toJson(),
        {'times': ['19:30'], 'every': 1, 'unit': 'week', 'days': [4], 'start': '2026-12-10', 'end': ''});
    expect(const Schedule(times: ['08:00', '21:00'], start: '2026-12-10').describe(), 'every day at 08:00 and 21:00');
    expect(const Schedule(times: ['19:00'], every: 2, unit: 'week', days: [1, 4], start: '2026-12-10').describe(),
        'every 2 weeks on Monday and Thursday at 19:00');
    expect(const Schedule(times: ['09:30'], every: 3, unit: 'month', start: '2026-12-10', end: '2027-12-31').describe(),
        'every 3 months on day 10 at 09:30, until 2027-12-31');
    expect(const Schedule(times: ['15:00'], unit: 'once', start: '2026-12-10').describe(), 'once, on 2026-12-10 at 15:00');
  });

  test('presets come back as their names; anything else is custom', () {
    final today = DateTime(2026, 12, 10);
    for (final r in Schedule.presets.keys) {
      expect(Schedule.preset(r, '08:00', today).repeatName, r);
    }
    expect(const Schedule(times: ['08:00', '20:00'], start: '2026-12-10').repeatName, 'custom');
    expect(const Schedule(times: ['08:00'], unit: 'week', days: [1, 3], start: '2026-12-10').repeatName, 'custom');
    expect(Schedule.tryParse({'times': []}), isNull);
    expect(Schedule.tryParse(Schedule.preset('daily', '07:00', today).toJson())!.times, ['07:00']);
  });

  test('what a clinician gets wrong is said plainly', () {
    expect(const Schedule(times: [], start: '2026-12-10').problem, contains('at least one time'));
    expect(const Schedule(times: ['08:00'], every: 60, unit: 'week', days: [1], start: '2026-12-10').problem, contains('1 to 52'));
    expect(const Schedule(times: ['08:00'], unit: 'week', start: '2026-12-10').problem, contains('day of the week'));
    expect(const Schedule(times: ['08:00'], start: '2026-12-10', end: '2026-12-01').problem, contains('before the first'));
    expect(const Schedule(times: ['08:00'], start: '2026-12-10').problem, isNull);
  });

  test('medication reminders read as the server sends them', () {
    final m = Medication.fromJson({
      'id': 'm1',
      'name': 'Epilim',
      'dose': '500 mg',
      'schedule': {'times': ['08:00', '21:00'], 'every': 1, 'unit': 'day', 'days': [], 'start': '2026-12-10', 'end': ''},
      'words': 'every day at 08:00 and 21:00',
      'confirm': true,
      'status': 'active',
      'adherence': {'days': 14, 'reminded': 14, 'taken': 12, 'notTaken': 1, 'noAnswer': 1},
    });
    expect(m.schedule!.times, ['08:00', '21:00']);
    expect(m.adherenceLine, 'Taken 12 of 14 times in 14 days · 1 not taken · 1 no answer');
    final day = MedDay.fromJson({
      'items': [
        {'medication': 'm1', 'name': 'Epilim', 'dose': '500 mg', 'at': 1765346400000, 'status': 'due', 'confirm': true, 'canAnswer': true},
      ],
      'medicines': [
        {'name': 'Epilim', 'dose': '500 mg', 'instructions': 'With food', 'words': 'every day at 08:00', 'confirm': true},
      ],
    });
    expect(day.items.single.canAnswer, isTrue);
    expect(day.medicines.single.instructions, 'With food');
  });
}
