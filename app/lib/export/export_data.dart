// SPDX-License-Identifier: AGPL-3.0-or-later
// The export from /api/steady/patients/{id}/export and /api/steady/export, as Dart objects.
import '../models.dart' show asList, asMap;

DateTime? _date(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();
double? _num(Object? v) => v is num ? v.toDouble() : null;

class ExportCheckin {
  final DateTime at;
  final int mood, anxiety, sleep, energy;
  final String note;
  ExportCheckin(this.at, this.mood, this.anxiety, this.sleep, this.energy, this.note);
  int scale(String k) => switch (k) { 'mood' => mood, 'anxiety' => anxiety, 'sleep' => sleep, _ => energy };
}

class ExportFlag {
  final String label, severity, key;
  final DateTime? at;
  /// Marked as reviewed in Steady: who, when, and their note. Null when not (yet) marked.
  final ({String by, DateTime? at, String note})? review;
  ExportFlag(this.label, this.severity, {this.key = '', this.at, this.review});
  /// Flags a clinician can mark as reviewed (not "no check-in for 3 days" and the like).
  bool get reviewable => key.isNotEmpty;
  static ExportFlag fromJson(Object? raw) {
    final j = asMap(raw);
    final r = j['review'] is Map ? asMap(j['review']) : null;
    return ExportFlag('${j['label'] ?? ''}', '${j['severity'] ?? 'none'}',
        key: '${j['key'] ?? ''}',
        at: _date(j['at']),
        review: r == null ? null : (by: '${r['by'] ?? ''}', at: _date(r['at']), note: '${r['note'] ?? ''}'));
  }

  /// "reviewed by Dr X on 3 Oct (note)" or "not yet marked as reviewed in Steady".
  String reviewText(String Function(DateTime) date) {
    final r = review;
    if (!reviewable) return '';
    if (r == null) return 'not yet marked as reviewed in Steady';
    return 'reviewed by ${r.by.isEmpty ? 'the clinician' : r.by}${r.at == null ? '' : ' on ${date(r.at!)}'}${r.note.trim().isEmpty ? '' : ' ("${r.note.trim()}")'}';
  }
}

/// A short dated note by the clinician (never shown to the patient).
class ExportNote {
  final DateTime at;
  final String by, text;
  ExportNote(this.at, this.by, this.text);
}

/// What the last Heidi-ready export covered (for "since the last export").
class HeidiMark {
  final DateTime? at;
  final String from, to, by, radr;
  final int part;
  HeidiMark({this.at, required this.from, required this.to, required this.part, this.by = '', this.radr = ''});
  static HeidiMark? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = asMap(raw);
    final at = j['at'];
    return HeidiMark(
      at: at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : _date(at),
      from: '${j['from'] ?? ''}',
      to: '${j['to'] ?? ''}',
      part: (j['part'] as num?)?.toInt() ?? 1,
      by: '${j['by'] ?? ''}',
      radr: '${j['radr'] ?? ''}',
    );
  }
}

class ExportAssessment {
  final DateTime at;
  final String key, name, band, severity;
  final double? total, max;
  final List<ExportFlag> flags;
  final Map<String, dynamic> answers;
  ExportAssessment(this.at, this.key, this.name, this.total, this.max, this.band, this.severity, this.flags, this.answers);
}

class ExportExercise {
  final DateTime at;
  final String name;
  final bool selfStarted;
  final int? minutes;
  ExportExercise(this.at, this.name, this.selfStarted, this.minutes);
}

class ExportInstrument {
  final String name;
  final List<({String id, String text})> items;
  final Map<String, dynamic> responseSets;
  ExportInstrument(this.name, this.items, this.responseSets);
}

/// RADR for the report period (how far watch data and check-ins are from the person's own
/// normal, to improve care): see server/pb_hooks/lib/radr.js.
class ExportRadrDay {
  final DateTime day;
  final double? watch, self, combined;
  final int convergent;
  final Map<String, double?> domains;
  ExportRadrDay(this.day, this.watch, this.self, this.combined, this.convergent, this.domains);
}

class ExportRadr {
  final List<ExportRadrDay> days;
  final List<({int lag, int n, double? rho})> concordance;
  final ExportRadrDay? latest;
  final String shift;
  final int wearDays, checkinDays;
  /// e.g. radr-1, and the method's settings (baseline days, smoothing, "away" threshold...)
  String version = '';
  Map<String, dynamic> method = const {};
  /// domains switched off for this patient: [{domain, since, by, reason}]
  List<Map<String, dynamic>> exclusions = const [];
  /// the baseline started again for this patient: {from, by, at, reason}, or empty
  Map<String, dynamic> baseline = const {};

  /// "Baseline started again from 15 Nov 2026 by Dr X (reason): ..." for exports, or ''.
  String baselineText(String Function(DateTime) date) {
    final from = DateTime.tryParse('${baseline['from'] ?? ''}');
    if (from == null) return '';
    final by = '${baseline['by'] ?? ''}', why = '${baseline['reason'] ?? ''}'.trim();
    return 'Baseline started again from ${date(from)}${by.isEmpty ? '' : ' by $by'}${why.isEmpty ? '' : ' ($why)'}: '
        'from then on, each day is compared only with this person\'s data from that day on.';
  }
  /// each measure's value and usual value on the first and latest rated days
  Map<String, dynamic> startFeatures = const {}, latestFeatures = const {};
  /// the flags on the latest day (when the period reaches today): [{key, domain, since, day, score,
  /// review: {by, at, note} | null}]
  List<Map<String, dynamic>> flags = const [];
  ExportRadr(this.days, this.concordance, this.latest, this.shift, this.wearDays, this.checkinDays);

  static const domainKeys = ['sleep', 'circadian', 'activity', 'cardiac'];
  static const domainNames = {'sleep': 'Sleep', 'circadian': 'Body clock', 'activity': 'Activity', 'cardiac': 'Heart'};

  List<ExportRadrDay> get rated => days.where((d) => d.watch != null).toList();

  /// "Sleep away from usual since 28 Oct: marked as reviewed in Steady by Dr X on 2 Nov ("note")",
  /// or "...: not yet marked as reviewed in Steady".
  static String flagText(Map<String, dynamic> f, String Function(DateTime) date) {
    final name = domainNames['${f['domain']}'] ?? '${f['domain']}';
    final since = DateTime.tryParse('${f['since'] ?? ''}');
    final r = asMap(f['review']);
    final at = _date(r['at']);
    final by = '${r['by'] ?? ''}';
    final note = '${r['note'] ?? ''}'.trim();
    final review = r.isEmpty
        ? 'not yet marked as reviewed in Steady'
        : 'marked as reviewed in Steady by ${by.isEmpty ? 'the clinician' : by}${at == null ? '' : ' on ${date(at)}'}${note.isEmpty ? '' : ' ("$note")'}';
    return '$name away from usual${since == null ? '' : ' since ${date(since)}'}: $review';
  }

  static ExportRadrDay _day(Map<String, dynamic> j) {
    final dom = asMap(j['domains']);
    return ExportRadrDay(
      DateTime.tryParse('${j['day']}') ?? DateTime(1970),
      _num(j['watch']),
      _num(j['self']),
      _num(j['combined']),
      (j['convergent'] as num?)?.toInt() ?? 0,
      {for (final k in domainKeys) k: _num(dom[k])},
    );
  }

  static ExportRadr? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = asMap(raw);
    final latest = j['latest'] is Map ? _day(asMap(j['latest'])) : null;
    final r = ExportRadr(
      asList(j['days']).map((d) => _day(asMap(d))).toList(),
      asList(j['concordance']).map((c) {
        final m = asMap(c);
        return (lag: (m['lag'] as num?)?.toInt() ?? 0, n: (m['n'] as num?)?.toInt() ?? 0, rho: _num(m['rho']));
      }).toList(),
      latest,
      '${asMap(j['latest'])['shift'] ?? ''}',
      (j['wearDays'] as num?)?.toInt() ?? 0,
      (j['checkinDays'] as num?)?.toInt() ?? 0,
    );
    r.version = '${j['version'] ?? ''}';
    r.method = asMap(j['method']);
    r.exclusions = asList(j['exclusions']).map(asMap).toList();
    r.baseline = asMap(j['baseline']);
    r.startFeatures = asMap(asMap(j['start'])['features']);
    r.latestFeatures = asMap(asMap(j['latest'])['features']);
    r.flags = asList(j['flags']).map(asMap).toList();
    return r;
  }
}

/// A medication reminder in an export: what the clinician wrote, when, and each reminder (1.5).
class ExportMedication {
  final String name, dose, instructions, schedule, status, by;
  final bool confirm;
  final DateTime? started, stopped;

  /// status: reminded (no answer asked), due (no answer), taken, not-taken
  final List<({DateTime at, String status, DateTime? answeredAt})> log;
  const ExportMedication(this.name, this.dose, this.instructions, this.schedule, this.status, this.by, this.confirm, this.started, this.stopped, this.log);
  factory ExportMedication.fromJson(Map<String, dynamic> j) => ExportMedication(
        '${j['name'] ?? ''}',
        '${j['dose'] ?? ''}',
        '${j['instructions'] ?? ''}',
        '${j['schedule'] ?? ''}',
        '${j['status'] ?? ''}',
        '${j['by'] ?? ''}',
        j['confirm'] == true,
        _date(j['started']),
        _date(j['stopped']),
        [
          for (final l in asList(j['log']).map(asMap))
            (at: _date(l['at']) ?? DateTime(1970), status: '${l['status'] ?? ''}', answeredAt: _date(l['answeredAt'])),
        ],
      );

  int get taken => log.where((l) => l.status == 'taken').length;
  int get notTaken => log.where((l) => l.status == 'not-taken').length;
  int get noAnswer => log.where((l) => l.status == 'due').length;

  /// "Taken 12 of 14 times" (asked to confirm), or "14 reminders".
  String get summary => confirm
      ? 'Taken $taken of ${log.length} times${notTaken > 0 ? ', $notTaken not taken' : ''}${noAnswer > 0 ? ', $noAnswer no answer' : ''}'
      : '${log.length} reminders';
}

class ExportPatient {
  final String id, name, selfName;
  final DateTime? joinedAt, from, to;
  final bool active, wearableConnected;
  final List<ExportCheckin> checkins;
  final List<ExportAssessment> assessments;
  final List<ExportExercise> exercises;
  final List<ExportFlag> flags;
  final List<({String day, Map<String, dynamic> values})> wearableDays;
  final Map<String, ExportInstrument> instruments;
  final ExportRadr? radr;
  /// the clinician's own notes for the period
  final List<ExportNote> notes;
  /// how things were worked out: radr (version), checkins, questionnaireFlags, steadyBuild
  final Map<String, String> methods;
  /// the latest questionnaire of each kind before the period ("where things stood")
  final List<({DateTime? at, String name, double? total, double? max, String band})> before;
  final HeidiMark? lastHeidi;
  final String careStatus;

  /// Medication reminders in the period: each reminder, and the answer if one was asked for (1.5).
  final List<ExportMedication> medications;
  ExportPatient({
    required this.id,
    required this.name,
    required this.selfName,
    required this.joinedAt,
    required this.from,
    required this.to,
    required this.active,
    required this.wearableConnected,
    required this.checkins,
    required this.assessments,
    required this.exercises,
    required this.flags,
    required this.wearableDays,
    required this.instruments,
    this.radr,
    this.notes = const [],
    this.methods = const {},
    this.before = const [],
    this.lastHeidi,
    this.careStatus = '',
    this.medications = const [],
  });

  factory ExportPatient.fromJson(Map<String, dynamic> j) {
    final p = asMap(j['patient']);
    final w = asMap(j['wearable']);
    final inst = <String, ExportInstrument>{};
    asMap(j['instruments']).forEach((k, v) {
      final m = asMap(v);
      inst[k] = ExportInstrument(
        '${m['name'] ?? k}',
        asList(m['items']).map((it) => (id: '${asMap(it)['id']}', text: '${asMap(it)['text'] ?? ''}')).toList(),
        asMap(m['responseSets']),
      );
    });
    return ExportPatient(
      id: '${p['id']}',
      name: '${p['name'] ?? ''}',
      selfName: '${p['selfName'] ?? ''}',
      joinedAt: _date(p['joinedAt']),
      from: _date(j['from']),
      to: _date(j['to']),
      active: p['active'] == true,
      wearableConnected: w['connected'] == true,
      checkins: asList(j['checkins']).map((raw) {
        final c = asMap(raw);
        int n(String k) => (c[k] as num?)?.toInt() ?? 0;
        return ExportCheckin(_date(c['at']) ?? DateTime(1970), n('mood'), n('anxiety'), n('sleep'), n('energy'), '${c['note'] ?? ''}');
      }).toList(),
      assessments: asList(j['assessments']).map((raw) {
        final a = asMap(raw);
        return ExportAssessment(
          _date(a['at']) ?? DateTime(1970),
          '${a['key'] ?? ''}',
          '${a['name'] ?? ''}',
          _num(a['total']),
          _num(a['max']),
          '${a['band'] ?? ''}',
          '${a['severity'] ?? 'none'}',
          asList(a['flags']).map(ExportFlag.fromJson).toList(),
          asMap(a['answers']),
        );
      }).toList(),
      exercises: asList(j['exercises']).map((raw) {
        final e = asMap(raw);
        return ExportExercise(_date(e['at']) ?? DateTime(1970), '${e['name'] ?? ''}', e['selfStarted'] == true, (e['minutes'] as num?)?.toInt());
      }).toList(),
      flags: asList(j['flags']).map(ExportFlag.fromJson).toList(),
      wearableDays: asList(w['days']).map((raw) => (day: '${asMap(raw)['day']}', values: asMap(asMap(raw)['values']))).toList(),
      instruments: inst,
      radr: ExportRadr.fromJson(j['radr']),
      notes: asList(j['notes']).map((raw) {
        final n = asMap(raw);
        return ExportNote(_date(n['at']) ?? DateTime(1970), '${n['by'] ?? ''}', '${n['text'] ?? ''}');
      }).toList(),
      methods: asMap(j['methods']).map((k, v) => MapEntry(k, '${v ?? ''}')),
      before: asList(asMap(j['before'])['assessments']).map((raw) {
        final b = asMap(raw);
        return (at: _date(b['at']), name: '${b['name'] ?? ''}', total: _num(b['total']), max: _num(b['max']), band: '${b['band'] ?? ''}');
      }).toList(),
      lastHeidi: HeidiMark.fromJson(j['lastHeidiExport']),
      medications: asList(j['medications']).map((raw) => ExportMedication.fromJson(asMap(raw))).toList(),
      careStatus: '${j['careStatus'] ?? ''}',
    );
  }

  /// The label for an answer value, from the instrument's response set, if there is one.
  String answerLabel(String instrumentKey, String itemId, Object? value) {
    final inst = instruments[instrumentKey];
    if (inst == null || value == null) return '';
    for (final set in inst.responseSets.values) {
      for (final opt in asList(set)) {
        final o = asMap(opt);
        if ('${o['value']}' == '$value') return '${o['label'] ?? ''}';
      }
    }
    return '';
  }
}

class ExportBundle {
  final String practice, clinician;
  final DateTime generatedAt;
  final List<ExportPatient> patients;

  /// One patient's export: their ID number, the file's password (never printed in it).
  final String password;

  /// Everyone's export: the patients left out because their ID number isn't on file yet.
  final List<String> leftOut;

  /// A patient at another practice: the practice whose Steady keeps their data (the export is
  /// [practice]'s, for its own record). Empty for this practice's own patients.
  final String heldAt;
  ExportBundle(this.practice, this.clinician, this.generatedAt, this.patients, {this.password = '', this.leftOut = const [], this.heldAt = ''});
  factory ExportBundle.fromJson(Map<String, dynamic> j) => ExportBundle(
        '${j['practice'] ?? ''}',
        '${j['clinician'] ?? ''}',
        _date(j['generatedAt']) ?? DateTime.now(),
        asList(j['patients']).map((p) => ExportPatient.fromJson(asMap(p))).toList(),
        password: '${asMap(j['lock'])['value'] ?? ''}',
        leftOut: asList(j['leftOut']).map((x) => '$x').toList(),
        heldAt: '${j['heldAt'] ?? ''}',
      );

  /// Whose Steady the data comes from.
  String get source => heldAt.isEmpty ? practice : heldAt;
}

/// A file name part that doesn't give the patient away (an intercepted email shows the file's
/// name even when the file is locked): their initials.
String initials(String name) {
  final parts = name.split(RegExp(r'[^A-Za-z]+')).where((w) => w.isNotEmpty).toList();
  final i = parts.take(3).map((w) => w[0].toUpperCase()).join();
  return i.isEmpty ? 'patient' : i;
}

String two(int n) => n.toString().padLeft(2, '0');
String dayText(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';
String timeText(DateTime d) => '${dayText(d)} ${two(d.hour)}:${two(d.minute)}';

/// A safe file name part from a patient's name.
String fileSafe(String s) {
  final t = s.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return t.isEmpty ? 'patient' : t;
}

/// Watch values in exports, in this order (the server's lib/wearable.js has the full list).
const kWearableLabels = {
  'rhr': ('Resting heart rate', 'bpm'),
  'hr_avg': ('Average heart rate', 'bpm'),
  'hr_min': ('Lowest heart rate', 'bpm'),
  'hr_max': ('Highest heart rate', 'bpm'),
  'sleep_min': ('Sleep', 'min'),
  'sleep_deep': ('Deep sleep', 'min'),
  'sleep_light': ('Light sleep', 'min'),
  'sleep_rem': ('REM sleep', 'min'),
  'sleep_awake': ('Awake in bed', 'min'),
  'sleep_onset': ('Fell asleep', 'min from midnight'),
  'sleep_wake': ('Woke up', 'min from midnight'),
  'steps': ('Steps', 'steps'),
  'spo2_avg': ('Blood oxygen', '%'),
  'spo2_min': ('Lowest blood oxygen', '%'),
};
