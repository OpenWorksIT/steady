// SPDX-License-Identifier: AGPL-3.0-or-later
// Medication reminders (docs/MEDICATION.md): what the patient's clinician writes, when the
// patient is reminded, and (only if the clinician asks) whether they took it.
import '../models.dart';
import '../schedule.dart';
import 'api.dart';

/// A medicine the patient is reminded about, as the clinician sees it.
class Medication {
  final String id, name, dose, instructions, words, status, byName, source;
  final Schedule? schedule;
  final bool confirm;
  final DateTime? created, stoppedAt, next;
  final String? stoppedBy;

  /// Asked to confirm: of the reminders in the last [adherenceDays] days, how many were taken.
  final int adherenceDays, reminded, taken, notTaken, noAnswer;
  const Medication({
    required this.id,
    required this.name,
    this.dose = '',
    this.instructions = '',
    this.words = '',
    this.status = 'active',
    this.byName = '',
    this.source = 'steady',
    this.schedule,
    this.confirm = false,
    this.created,
    this.stoppedAt,
    this.next,
    this.stoppedBy,
    this.adherenceDays = 0,
    this.reminded = 0,
    this.taken = 0,
    this.notTaken = 0,
    this.noAnswer = 0,
  });

  factory Medication.fromJson(Map<String, dynamic> j) {
    final a = asMap(j['adherence']);
    int n(Object? v) => v is num ? v.toInt() : 0;
    return Medication(
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? ''}',
      dose: '${j['dose'] ?? ''}',
      instructions: '${j['instructions'] ?? ''}',
      words: '${j['words'] ?? ''}',
      status: '${j['status'] ?? 'active'}',
      byName: '${j['byName'] ?? ''}',
      source: '${j['source'] ?? 'steady'}',
      schedule: Schedule.tryParse(j['schedule']),
      confirm: j['confirm'] == true,
      created: fromMs(j['created']),
      stoppedAt: fromMs(j['stoppedAt']),
      next: fromMs(j['next']),
      stoppedBy: j['stoppedBy'] == null ? null : '${j['stoppedBy']}',
      adherenceDays: n(a['days']),
      reminded: n(a['reminded']),
      taken: n(a['taken']),
      notTaken: n(a['notTaken']),
      noAnswer: n(a['noAnswer']),
    );
  }

  bool get active => status == 'active';

  /// "Taken 12 of 14 times in 14 days · 1 not taken · 1 no answer"
  String get adherenceLine {
    if (!confirm) return '';
    if (reminded == 0) return 'No reminders yet';
    return [
      'Taken $taken of $reminded times in $adherenceDays days',
      if (notTaken > 0) '$notTaken not taken',
      if (noAnswer > 0) '$noAnswer no answer',
    ].join(' · ');
  }
}

/// One time today for one medicine, as the patient sees it.
class MedTime {
  final String medication, name, dose, instructions;
  final DateTime at;

  /// later, reminded, due, taken, not-taken, missed
  final String status;
  final bool confirm, canAnswer;
  const MedTime(this.medication, this.name, this.dose, this.instructions, this.at, this.status, this.confirm, this.canAnswer);
  factory MedTime.fromJson(Map<String, dynamic> j) => MedTime('${j['medication'] ?? ''}', '${j['name'] ?? ''}', '${j['dose'] ?? ''}',
      '${j['instructions'] ?? ''}', fromMs(j['at']) ?? DateTime.now(), '${j['status'] ?? ''}', j['confirm'] == true, j['canAnswer'] == true);
}

/// The patient's medication today, and the medicines they're reminded about.
class MedDay {
  final List<MedTime> items;
  final List<({String name, String dose, String instructions, String words, bool confirm})> medicines;
  const MedDay(this.items, this.medicines);
  factory MedDay.fromJson(Map<String, dynamic> j) => MedDay(
        asList(j['items']).map((x) => MedTime.fromJson(asMap(x))).toList(),
        [
          for (final x in asList(j['medicines']).map(asMap))
            (name: '${x['name'] ?? ''}', dose: '${x['dose'] ?? ''}', instructions: '${x['instructions'] ?? ''}', words: '${x['words'] ?? ''}', confirm: x['confirm'] == true),
        ],
      );
}

extension MedsApi on Api {
  /// The patient's medication reminders (their own clinician, or a colleague it's shared with).
  Future<List<Medication>> medications(String patientId) async =>
      asList((await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/medications'))['medications'])
          .map((x) => Medication.fromJson(asMap(x)))
          .toList();

  Future<Medication> addMedication(String patientId,
          {required String name, String dose = '', String instructions = '', required Schedule schedule, bool confirm = false}) async =>
      Medication.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/medications', method: 'POST', body: {
        'name': name,
        'dose': dose,
        'instructions': instructions,
        'schedule': schedule.toJson(),
        'confirm': confirm,
      }));

  Future<Medication> updateMedication(String patientId, String id,
          {required String name, String dose = '', String instructions = '', required Schedule schedule, bool confirm = false}) async =>
      Medication.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/medications/$id', method: 'POST', body: {
        'action': 'update',
        'name': name,
        'dose': dose,
        'instructions': instructions,
        'schedule': schedule.toJson(),
        'confirm': confirm,
      }));

  Future<void> stopMedication(String patientId, String id) =>
      pb.send('/api/steady/patients/$patientId/medications/$id', method: 'POST', body: {'action': 'stop'});

  /// The patient: today's medication.
  Future<MedDay> myMedications() async => MedDay.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/me/medications'));

  /// The patient: whether they took it, for one time of one medicine.
  Future<MedDay> answerMedication(MedTime t, bool taken) async => MedDay.fromJson(await pb.send<Map<String, dynamic>>(
      '/api/steady/me/medications',
      method: 'POST',
      body: {'medication': t.medication, 'at': t.at.millisecondsSinceEpoch, 'taken': taken}));
}
