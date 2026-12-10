// SPDX-License-Identifier: AGPL-3.0-or-later
// When something reaches a patient: a questionnaire or exercise that repeats, or a medication
// reminder. The same shape as the server's (server/pb_hooks/lib/schedule.js), in the patient's
// own time: one or more times of day, every N days, weeks (on chosen weekdays) or months, from a
// first day to an optional last one.

class Schedule {
  /// Times of day, "HH:MM", sorted.
  final List<String> times;
  final int every;

  /// once | day | week | month
  final String unit;

  /// For weeks: ISO weekdays (1 Monday ... 7 Sunday), as DateTime.weekday.
  final List<int> days;

  /// The first day, and the last ('' for none), as YYYY-MM-DD.
  final String start, end;

  const Schedule({required this.times, this.every = 1, this.unit = 'day', this.days = const [], required this.start, this.end = ''});

  factory Schedule.fromJson(Map<String, dynamic> j) => Schedule(
        times: (j['times'] is List ? (j['times'] as List) : const []).map((t) => '$t').toList(),
        every: (j['every'] is num ? (j['every'] as num).toInt() : int.tryParse('${j['every']}')) ?? 1,
        unit: '${j['unit'] ?? 'day'}',
        days: (j['days'] is List ? (j['days'] as List) : const []).map((d) => d is num ? d.toInt() : int.tryParse('$d') ?? 0).where((d) => d >= 1 && d <= 7).toList(),
        start: '${j['start'] ?? ''}',
        end: '${j['end'] ?? ''}',
      );

  /// null for anything that isn't a schedule (no times).
  static Schedule? tryParse(Object? j) {
    if (j is! Map) return null;
    final s = Schedule.fromJson(Map<String, dynamic>.from(j));
    return s.times.isEmpty ? null : s;
  }

  Map<String, dynamic> toJson() => {'times': times, 'every': every, 'unit': unit, 'days': days, 'start': start, 'end': end};

  Schedule copyWith({List<String>? times, int? every, String? unit, List<int>? days, String? start, String? end}) => Schedule(
        times: times ?? this.times,
        every: every ?? this.every,
        unit: unit ?? this.unit,
        days: days ?? this.days,
        start: start ?? this.start,
        end: end ?? this.end,
      );

  static String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String hm(int hour, int minute) => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  static DateTime? parseDay(String s) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
    return m == null ? null : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  /// The presets a clinician picks from, as (every, unit).
  static const presets = <String, (int, String)>{
    'once': (1, 'once'),
    'daily': (1, 'day'),
    'weekly': (1, 'week'),
    'fortnightly': (2, 'week'),
    'monthly': (1, 'month'),
    'quarterly': (3, 'month'),
  };

  /// A preset at a time of day, starting [today] (weeks on today's weekday).
  factory Schedule.preset(String repeat, String at, DateTime today) {
    final p = presets[repeat] ?? presets['once']!;
    return Schedule(times: [at], every: p.$1, unit: p.$2, days: p.$2 == 'week' ? [today.weekday] : const [], start: ymd(today));
  }

  /// The preset this is (one time, weeks on the start's weekday, no last day), or 'custom'.
  String get repeatName {
    for (final e in presets.entries) {
      if (e.value.$1 != every || e.value.$2 != unit || times.length != 1 || end.isNotEmpty) continue;
      if (unit == 'week' && (days.length != 1 || days.first != parseDay(start)?.weekday)) continue;
      return e.key;
    }
    return 'custom';
  }

  static const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  static String _join(List<String> l) => l.length <= 1 ? l.join() : '${l.sublist(0, l.length - 1).join(', ')} and ${l.last}';

  /// In words, as the server says it: "every 2 weeks on Monday and Thursday at 08:00".
  String describe() {
    final at = ' at ${_join(times)}';
    final until = end.isEmpty ? '' : ', until $end';
    switch (unit) {
      case 'once':
        return 'once, on $start$at';
      case 'day':
        return '${every == 1 ? 'every day' : 'every $every days'}$at$until';
      case 'week':
        return '${every == 1 ? 'every week' : 'every $every weeks'} on ${_join([for (final d in days) weekdays[d - 1]])}$at$until';
      default:
        return '${every == 1 ? 'every month' : 'every $every months'} on day ${int.tryParse(start.length >= 10 ? start.substring(8, 10) : '') ?? 1}$at$until';
    }
  }

  /// What's wrong with it, for the clinician, or null.
  String? get problem {
    if (times.isEmpty) return 'Choose at least one time of day.';
    if (times.length > 8) return 'Up to 8 times a day.';
    final max = unit == 'day' ? 365 : unit == 'week' ? 52 : 12;
    if (unit != 'once' && (every < 1 || every > max)) return 'Every 1 to $max ${unit}s.';
    if (unit == 'week' && days.isEmpty) return 'Choose at least one day of the week.';
    final s = parseDay(start), e = parseDay(end);
    if (s == null) return 'Choose the first day.';
    if (end.isNotEmpty && (e == null || e.isBefore(s))) return 'The last day comes before the first.';
    return null;
  }
}
