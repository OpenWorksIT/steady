// SPDX-License-Identifier: AGPL-3.0-or-later
// A patient seen at more than one practice (docs/SHARING.md). Each clinician signs in only at
// their own practice's server; the servers talk to each other. A clinician elsewhere finds a
// patient only by their exact ID number and sees nothing until the patient says yes on their
// phone. One clinician at a time is the patient's primary clinician: only they send things.
import 'package:pocketbase/pocketbase.dart';

import '../models.dart';
import 'api.dart';

/// A clinician at a practice.
class LinkedPerson {
  final String name, practice;
  const LinkedPerson(this.name, this.practice);
  factory LinkedPerson.fromJson(Map<String, dynamic> j) => LinkedPerson('${j['name'] ?? ''}', '${j['practice'] ?? ''}');
  @override
  String toString() => practice.isEmpty ? name : '$name ($practice)';
}

/// A request about primary care: someone asked to take it over (or to have it back).
class PrimaryAsk {
  /// The asking clinician's request id at the patient's practice, or "home" for their own clinician there.
  final String requestId;
  final LinkedPerson who;
  final String message;
  final DateTime? at;
  const PrimaryAsk(this.requestId, this.who, this.message, this.at);
  factory PrimaryAsk.fromJson(Map<String, dynamic> j) =>
      PrimaryAsk('${j['requestId'] ?? ''}', LinkedPerson.fromJson(j), '${j['message'] ?? ''}', fromMs(j['at']));
}

/// The practices this server may share patients with (names only).
class NetworkPractices {
  final bool on;
  final List<({String id, String name})> practices;
  const NetworkPractices(this.on, this.practices);
}

/// What a search by ID number found at another practice.
class AskResult {
  final bool found;

  /// "asked" or "granted" when this clinician had already asked; null for a new request.
  final String? already;

  /// The patient's id on this clinician's screens ("peer:..."), when found.
  final String? id;
  final String practice;
  const AskResult(this.found, this.already, this.id, this.practice);
}

/// A patient at another practice whom this clinician asked to see.
class LinkedPatient {
  /// "peer:<request>": the id the patient screens use, read through this practice's server.
  final String id;

  /// asked, granted, declined, withdrawn or left.
  final String status;
  final String practice, name, idKind, ending;
  final DateTime? askedAt;

  /// Why the practice couldn't be reached just now, or null.
  final String? unreachable;
  final PatientSummary? summary;
  final LinkedPerson? home;

  /// The primary clinician: [primaryYou] when it's this clinician.
  final LinkedPerson? primary;
  final bool primaryYou;
  final List<LinkedPerson> others;

  /// This clinician asked to become primary, and that's waiting.
  final bool askedPrimary;

  /// While this clinician is primary: requests waiting for their answer.
  final List<PrimaryAsk> waitingForYou;

  /// This clinician asked to move the patient's Steady here: asked, agreed, ready, copied,
  /// declined or moved; and what's holding it up, if anything.
  final String? moveStatus, moveError;
  const LinkedPatient({
    required this.id,
    required this.status,
    required this.practice,
    required this.name,
    required this.idKind,
    required this.ending,
    this.askedAt,
    this.unreachable,
    this.summary,
    this.home,
    this.primary,
    this.primaryYou = false,
    this.others = const [],
    this.askedPrimary = false,
    this.waitingForYou = const [],
    this.moveStatus,
    this.moveError,
  });

  factory LinkedPatient.fromJson(Map<String, dynamic> j) {
    final p = asMap(j['primary']);
    return LinkedPatient(
      id: '${j['id'] ?? ''}',
      status: '${j['status'] ?? ''}',
      practice: '${j['practice'] ?? ''}',
      name: '${j['name'] ?? ''}',
      idKind: '${j['idKind'] ?? ''}',
      ending: '${j['ending'] ?? ''}',
      askedAt: fromMs(j['askedAt']),
      unreachable: j['unreachable'] == null ? null : '${j['unreachable']}',
      summary: j['summary'] is Map ? PatientSummary.fromJson(asMap(j['summary'])) : null,
      home: j['home'] is Map ? LinkedPerson('${asMap(j['home'])['clinician'] ?? ''}', '${asMap(j['home'])['practice'] ?? ''}') : null,
      primary: p.isEmpty ? null : LinkedPerson.fromJson(p),
      primaryYou: p['you'] == true,
      others: asList(j['others']).map((x) => LinkedPerson.fromJson(asMap(x))).toList(),
      askedPrimary: j['asksPrimary'] is Map,
      waitingForYou: asList(j['waitingForYou']).map((x) => PrimaryAsk.fromJson(asMap(x))).toList(),
      moveStatus: j['move'] is Map ? '${asMap(j['move'])['status'] ?? ''}' : null,
      moveError: j['move'] is Map && asMap(j['move'])['error'] != null ? '${asMap(j['move'])['error']}' : null,
    );
  }

  bool get granted => status == 'granted';

  /// What the list shows before they've said yes.
  String get shownName => name.isNotEmpty ? name : '${idKind == 'passport' ? 'Passport or ID' : 'ID'} ending $ending';
}

/// For the patient's own clinician: where they're registered, who is primary, who else sees them.
class HomeLinks {
  final String registeredAt;
  final bool primaryHere;
  final LinkedPerson primary;
  final List<HomeLink> links;

  /// A move to another practice, asked for or under way, or null.
  final HomeMove? move;
  const HomeLinks(this.registeredAt, this.primaryHere, this.primary, this.links, {this.move});
  factory HomeLinks.fromJson(Map<String, dynamic> j) {
    final p = asMap(j['primary']);
    return HomeLinks('${asMap(j['registeredAt'])['practice'] ?? ''}', p['here'] == true, LinkedPerson.fromJson(p),
        asList(j['links']).map((x) => HomeLink.fromJson(asMap(x))).toList(),
        move: j['move'] is Map ? HomeMove.fromJson(asMap(j['move'])) : null);
  }
}

/// Moving the patient's Steady to another practice, as their practice here sees it.
class HomeMove {
  final String id;

  /// asked (for this practice to answer), agreed (the patient is asked), ready (copying),
  /// copied (moved: export, then sign to remove it here).
  final String status;
  final String to, by, message;
  final String? practiceBy;
  final DateTime? askedAt, copiedAt;

  /// Once copied: the statement the releasing clinician signs.
  final String? release;
  const HomeMove(this.id, this.status, this.to, this.by, this.message, this.practiceBy, this.askedAt, this.copiedAt, this.release);
  factory HomeMove.fromJson(Map<String, dynamic> j) => HomeMove(
        '${j['id'] ?? ''}',
        '${j['status'] ?? ''}',
        '${j['to'] ?? ''}',
        '${j['by'] ?? ''}',
        '${j['message'] ?? ''}',
        j['practiceBy'] == null ? null : '${j['practiceBy']}',
        fromMs(j['askedAt']),
        fromMs(j['copiedAt']),
        j['release'] == null ? null : '${j['release']}',
      );
}

/// Moving their Steady, as the patient sees it: a question (asked), under way (moving), or
/// done (moved: the new practice's address, and the one-time code their app signs in with).
class PatientMove {
  final String id, status, to, clinician, message, url, code;
  const PatientMove(this.id, this.status, this.to, this.clinician, this.message, this.url, this.code);
  factory PatientMove.fromJson(Map<String, dynamic> j) => PatientMove('${j['id'] ?? ''}', '${j['status'] ?? ''}', '${j['to'] ?? ''}',
      '${j['clinician'] ?? ''}', '${j['message'] ?? ''}', '${j['url'] ?? ''}', '${j['code'] ?? ''}');
}

/// A patient whose Steady moved away: the statement the practice signed before it was removed.
class ReleasedMove {
  final String patient, to, askedBy, agreedBy, signedBy, statement;
  final DateTime? at;
  const ReleasedMove(this.patient, this.to, this.askedBy, this.agreedBy, this.signedBy, this.statement, this.at);
  factory ReleasedMove.fromJson(Map<String, dynamic> j) => ReleasedMove('${j['patient'] ?? ''}', '${j['to'] ?? ''}', '${j['askedBy'] ?? ''}',
      '${j['agreedBy'] ?? ''}', '${j['signedBy'] ?? ''}', '${j['statement'] ?? ''}', fromMs(j['at']));
}

class HomeLink {
  final String id, status;
  final LinkedPerson who;
  final DateTime? askedAt, decidedAt;
  final bool primary;

  /// They ask to take over primary care (message), or null.
  final String? asksPrimary;

  /// The clinician here asked them to hand primary care back, and that's waiting.
  final bool askedBack;
  const HomeLink(this.id, this.status, this.who, this.askedAt, this.decidedAt, this.primary, this.asksPrimary, this.askedBack);
  factory HomeLink.fromJson(Map<String, dynamic> j) => HomeLink(
        '${j['id'] ?? ''}',
        '${j['status'] ?? ''}',
        LinkedPerson.fromJson(j),
        fromMs(j['askedAt']),
        fromMs(j['decidedAt']),
        j['primary'] == true,
        j['asksPrimary'] is Map ? '${asMap(j['asksPrimary'])['message'] ?? ''}' : null,
        j['askedBack'] is Map,
      );
}

/// For the patient: who asks to see their Steady, and who does.
class MySharing {
  final List<({String id, LinkedPerson who, DateTime? at, bool primary})> asks, links;
  final String registeredAt;
  final LinkedPerson primary;

  /// Whether the patient's practice is in Steady's network (none is until OpenWorks connects it).
  final bool network;
  /// Moving their Steady to another practice: a question for them, under way, or done.
  final PatientMove? move;
  const MySharing(this.asks, this.links, this.registeredAt, this.primary, {this.network = false, this.move});

  /// Settings offers the page only where it means something: a server in the network, or
  /// anyone still asked or seen from elsewhere (say, after their practice left the network).
  bool get worthShowing => network || asks.isNotEmpty || links.isNotEmpty || move != null;
  factory MySharing.fromJson(Map<String, dynamic> j) {
    ({String id, LinkedPerson who, DateTime? at, bool primary}) one(Object? raw) {
      final x = asMap(raw);
      return (
        id: '${x['id'] ?? ''}',
        who: LinkedPerson('${x['clinician'] ?? ''}', '${x['practice'] ?? ''}'),
        at: fromMs(x['since']) ?? fromMs(x['askedAt']),
        primary: x['primary'] == true,
      );
    }

    return MySharing(asList(j['asks']).map(one).toList(), asList(j['links']).map(one).toList(), '${j['registeredAt'] ?? ''}',
        LinkedPerson.fromJson(asMap(j['primary'])),
        network: j['network'] == true,
        move: j['move'] is Map ? PatientMove.fromJson(asMap(j['move'])) : null);
  }
}

extension SharingApi on Api {
  String _linked(String patientId) => patientId.startsWith('peer:') ? patientId.substring(5) : patientId;

  Future<NetworkPractices> network() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/network');
    return NetworkPractices(res['on'] == true,
        asList(res['practices']).map((x) => (id: '${asMap(x)['id']}', name: '${asMap(x)['name'] ?? ''}')).toList());
  }

  /// Asks [practice] to see the patient with this exact ID number ([kind]: "sa" or "passport").
  Future<AskResult> askLinked({required String practice, required String kind, required String number}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/linked',
        method: 'POST', body: {'practice': practice, 'kind': kind, 'number': number});
    return AskResult(res['found'] == true, res['already'] == null ? null : '${res['already']}',
        res['id'] == null ? null : 'peer:${res['id']}', '${res['practice'] ?? ''}');
  }

  /// This clinician's patients at other practices, as they stand.
  Future<({bool on, List<LinkedPatient> patients})> linkedPatients() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/linked');
    return (on: res['network'] == true, patients: asList(res['patients']).map((x) => LinkedPatient.fromJson(asMap(x))).toList());
  }

  /// A patient at another practice: their summary, and where things stand (primary care, who
  /// else sees them, requests waiting).
  Future<({PatientSummary summary, LinkedPatient link})> linkedSummary(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>(patientRoute(patientId, 'summary'));
    final net = asMap(res['network']);
    return (
      summary: PatientSummary.fromJson(res),
      link: LinkedPatient.fromJson({
        ...net,
        'id': patientId,
        'status': net['status'] ?? 'granted',
        'name': res['name'],
        'practice': asMap(net['home'])['practice'] ?? '',
      }),
    );
  }

  /// What was sent and answered, and 14 days of check-ins, for a patient at another practice.
  Future<({List<Assignment> assignments, List<Checkin> checkins})> linkedActivity(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/linked/${_linked(patientId)}/activity');
    final asg = asList(res['assignments']).map((x) => Assignment.fromRecord(RecordModel.fromJson(asMap(x)))).toList();
    final cks = asList(res['checkins']).map((x) => Checkin.fromRecord(RecordModel.fromJson(asMap(x)))).toList()
      ..sort((a, b) => b.created.compareTo(a.created));
    return (assignments: asg, checkins: cks);
  }

  /// What the patient's practice can send (for their primary clinician).
  Future<List<({String id, String name, String kind})>> linkedInstruments(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/linked/${_linked(patientId)}/instruments');
    return asList(res['instruments'])
        .map((x) => (id: '${asMap(x)['id']}', name: '${asMap(x)['name'] ?? ''}', kind: '${asMap(x)['kind'] ?? ''}'))
        .toList();
  }

  /// [action]: assign, cancel, reminder, remind-watch, primary-request, primary-answer or leave.
  Future<Map<String, dynamic>> linkedAct(String patientId, String action, [Map<String, dynamic> body = const {}]) =>
      pb.send<Map<String, dynamic>>('/api/steady/linked/${_linked(patientId)}/act', method: 'POST', body: {...body, 'action': action});

  Future<HomeLinks> patientLinks(String patientId) async =>
      HomeLinks.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/links'));

  /// The patient's own clinician answers a clinician elsewhere who asked to take over primary care.
  Future<HomeLinks> answerPrimary(String patientId, String linkId, bool yes) async => HomeLinks.fromJson(await pb.send<Map<String, dynamic>>(
      '/api/steady/patients/$patientId/primary',
      method: 'POST',
      body: {'action': 'answer', 'link': linkId, 'yes': yes}));

  Future<HomeLinks> askPrimaryBack(String patientId, String message) async => HomeLinks.fromJson(await pb.send<Map<String, dynamic>>(
      '/api/steady/patients/$patientId/primary',
      method: 'POST',
      body: {'action': 'ask-back', 'message': message}));

  /// A master clinician, when the other practice has left Steady's network.
  Future<HomeLinks> takePrimaryBack(String patientId) async => HomeLinks.fromJson(
      await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/primary', method: 'POST', body: {'action': 'take-back'}));

  Future<MySharing> mySharing() async => MySharing.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/me/sharing'));

  /// [answer]: yes, no or stop.
  Future<MySharing> answerSharing(String linkId, String answer) async => MySharing.fromJson(
      await pb.send<Map<String, dynamic>>('/api/steady/me/sharing', method: 'POST', body: {'link': linkId, 'answer': answer}));

  /* ---------- moving a patient's Steady to another practice ---------- */

  /// A clinician here asks to move a patient they see at another practice to this one.
  Future<void> askMove(String patientId, String message) => linkedAct(patientId, 'move-request', {'message': message});

  /// The patient's own clinician (or a master clinician) answers a move another practice asked for.
  Future<HomeMove?> answerMove(String patientId, bool yes) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/move', method: 'POST', body: {'action': 'answer', 'yes': yes});
    return res['move'] is Map ? HomeMove.fromJson(asMap(res['move'])) : null;
  }

  /// After the move: signs that the practice exported what it must keep; the patient's Steady is
  /// then removed from this server. Asks the clinician to confirm it's them first.
  Future<void> releaseMove(String patientId, String fullName) => confirmed(() =>
      pb.send('/api/steady/patients/$patientId/move', method: 'POST', body: {'action': 'release', 'name': fullName, 'agree': true}));

  /// The signed statements of patients whose Steady moved away (master clinicians, the practice admin).
  Future<List<ReleasedMove>> releasedMoves() async =>
      asList((await pb.send<Map<String, dynamic>>('/api/steady/moves/released'))['moves']).map((x) => ReleasedMove.fromJson(asMap(x))).toList();

  /// The patient: a move to answer, under way, or where their Steady went.
  Future<PatientMove?> myMove() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/move');
    return res['move'] is Map ? PatientMove.fromJson(asMap(res['move'])) : null;
  }

  Future<PatientMove?> answerMyMove(String moveId, bool yes) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/move', method: 'POST', body: {'move': moveId, 'answer': yes ? 'yes' : 'no'});
    return res['move'] is Map && asMap(res['move']).isNotEmpty ? PatientMove.fromJson(asMap(res['move'])) : null;
  }

  /// On the new practice's server: signs in with the one-time code from the old one, and a
  /// password the patient chooses there.
  Future<void> claimMove(String code, String password) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/move/claim', method: 'POST', body: {'code': code, 'password': password});
    pb.authStore.save('${res['token']}', RecordModel.fromJson(asMap(res['record'])));
  }
}
