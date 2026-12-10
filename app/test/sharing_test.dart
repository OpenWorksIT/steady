// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A patient seen at more than one practice (docs/SHARING.md): what the server says, as the
// screens read it, and the routes a patient at another practice is read through.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:steady/models.dart';
import 'package:steady/services/api.dart';
import 'package:steady/services/sharing.dart';
import 'package:steady/ui/clinician/linked_patients.dart';
import 'package:steady/ui/theme.dart';

void main() {
  test('a patient at another practice is read through this practice\'s server', () {
    expect(isLinkedPatient('peer:abc123'), isTrue);
    expect(isLinkedPatient('r00000000000001'), isFalse);
    expect(patientRoute('r1', 'summary'), '/api/steady/patients/r1/summary');
    expect(patientRoute('peer:abc', 'summary'), '/api/steady/linked/abc/summary');
    expect(patientRoute('peer:abc', 'radr/explain', linked: 'radr-explain'), '/api/steady/linked/abc/radr-explain');
    expect(patientRoute('r1', 'radr/explain', linked: 'radr-explain'), '/api/steady/patients/r1/radr/explain');
  });

  test('the list: before they say yes, and once they have', () {
    final asked = LinkedPatient.fromJson({'id': 'peer:q1', 'status': 'asked', 'practice': 'Practice B', 'name': '', 'idKind': 'sa', 'ending': '9087'});
    expect(asked.granted, isFalse);
    expect(asked.shownName, 'ID ending 9087');
    expect(asked.summary, isNull);

    final granted = LinkedPatient.fromJson({
      'id': 'peer:q1',
      'status': 'granted',
      'practice': 'Practice B',
      'name': 'Pat Patient',
      'summary': {'id': 'peer:q1', 'name': 'Pat Patient', 'active': true, 'mood': [3, null, 4], 'anxiety': [], 'flags': [], 'pending': 1, 'wearable': {}},
      'home': {'practice': 'Practice B', 'clinician': 'Dr B'},
      'primary': {'you': true, 'name': 'Dr X', 'practice': 'Practice A', 'here': false},
      'others': [
        {'name': 'Dr Y', 'practice': 'Practice C'}
      ],
      'waitingForYou': [
        {'requestId': 'home', 'name': 'Dr B', 'practice': 'Practice B', 'message': 'She\'s back with us', 'at': 1765000000000}
      ],
    });
    expect(granted.shownName, 'Pat Patient');
    expect(granted.summary!.pending, 1);
    expect(granted.home.toString(), 'Dr B (Practice B)');
    expect(granted.primaryYou, isTrue);
    expect(granted.others.single.toString(), 'Dr Y (Practice C)');
    expect(granted.waitingForYou.single.requestId, 'home');
    expect(granted.waitingForYou.single.message, 'She\'s back with us');
  });

  test('at the patient\'s own practice: who else sees them, and primary care', () {
    final h = HomeLinks.fromJson({
      'registeredAt': {'practice': 'Practice B', 'server': 'b'},
      'primary': {'here': false, 'linkId': 'l1', 'name': 'Dr X', 'practice': 'Practice A'},
      'links': [
        {'id': 'l1', 'name': 'Dr X', 'practice': 'Practice A', 'status': 'granted', 'primary': true, 'askedBack': {'message': '', 'at': 1}},
        {'id': 'l2', 'name': 'Dr Y', 'practice': 'Practice C', 'status': 'granted', 'asksPrimary': {'message': 'Weekly now', 'at': 1}},
      ],
    });
    expect(h.registeredAt, 'Practice B');
    expect(h.primaryHere, isFalse);
    expect(h.primary.toString(), 'Dr X (Practice A)');
    expect(h.links.first.askedBack, isTrue);
    expect(h.links.last.asksPrimary, 'Weekly now');
  });

  test('the patient\'s own say', () {
    final s = MySharing.fromJson({
      'asks': [
        {'id': 'l3', 'clinician': 'Dr Z', 'practice': 'Practice D', 'askedAt': 1765000000000}
      ],
      'links': [
        {'id': 'l1', 'clinician': 'Dr X', 'practice': 'Practice A', 'since': 1765000000000, 'primary': true}
      ],
      'registeredAt': 'Practice B',
      'primary': {'name': 'Dr X', 'practice': 'Practice A'},
    });
    expect(s.asks.single.who.toString(), 'Dr Z (Practice D)');
    expect(s.links.single.primary, isTrue);
    expect(s.primary.name, 'Dr X');
    expect(s.network, isFalse);
    expect(s.worthShowing, isTrue, reason: 'someone asks, so the page is offered');
  });

  test('Settings offers the page only in the network, or while someone asks or sees', () {
    final none = MySharing.fromJson({'asks': [], 'links': [], 'registeredAt': 'Practice B', 'primary': {}});
    expect(none.worthShowing, isFalse);
    final on = MySharing.fromJson({'asks': [], 'links': [], 'registeredAt': 'Practice B', 'primary': {}, 'network': true});
    expect(on.network, isTrue);
    expect(on.worthShowing, isTrue);
  });

  test('moving a patient\'s Steady: each side reads where it stands', () {
    final mine = MySharing.fromJson({
      'asks': [],
      'links': [],
      'registeredAt': 'Practice B',
      'primary': {},
      'move': {'id': 'm1', 'status': 'asked', 'to': 'Practice A', 'clinician': 'Dr X', 'message': 'Moving to Cape Town'},
    });
    expect(mine.move!.status, 'asked');
    expect(mine.move!.clinician, 'Dr X');
    expect(mine.worthShowing, isTrue, reason: 'a move to answer');
    final home = HomeLinks.fromJson({
      'registeredAt': {'practice': 'Practice B'},
      'primary': {'here': true, 'name': 'Dr B', 'practice': 'Practice B'},
      'links': [],
      'move': {'id': 'm1', 'status': 'copied', 'to': 'Practice A', 'by': 'Dr X (Practice A)', 'copiedAt': 1765000000000, 'release': 'I confirm'},
    });
    expect(home.move!.status, 'copied');
    expect(home.move!.release, 'I confirm');
    final there = LinkedPatient.fromJson({'id': 'peer:r1', 'status': 'granted', 'move': {'status': 'agreed', 'error': null}});
    expect(there.moveStatus, 'agreed');
    expect(there.moveError, isNull);
    final p = PatientSummary.fromJson({'id': 'r2', 'name': 'Pat', 'active': true, 'mood': [], 'anxiety': [], 'flags': [], 'wearable': {}, 'movedTo': 'Practice A'});
    expect(p.movedTo, 'Practice A');
    expect(p.movedFrom, '');
    // exports and AI note-taking marks for a patient elsewhere go through this practice's server
    expect(patientRoute('peer:r1', 'export'), '/api/steady/linked/r1/export');
    expect(patientRoute('peer:r1', 'heidi-export'), '/api/steady/linked/r1/heidi-export');
    expect(patientRoute('r2', 'export'), '/api/steady/patients/r2/export');
  });

  test('a home row says who else sees the patient', () {
    final p = PatientSummary.fromJson({
      'id': 'r1',
      'name': 'Pat',
      'active': true,
      'mood': [],
      'anxiety': [],
      'flags': [],
      'wearable': {},
      'linked': [
        {'name': 'Dr X', 'practice': 'Practice A'}
      ],
      'primaryElsewhere': {'name': 'Dr X', 'practice': 'Practice A'},
    });
    expect(p.linked.single.practice, 'Practice A');
    expect(p.primaryElsewhere!.name, 'Dr X');
    expect(PatientSummary.fromJson({'id': 'r2', 'name': 'Sam', 'active': true, 'wearable': {}}).primaryElsewhere, isNull);
  });

  testWidgets('a row before they say yes can\'t be opened', (tester) async {
    var opened = 0;
    final asked = LinkedPatient.fromJson({'id': 'peer:q1', 'status': 'asked', 'practice': 'Practice B', 'idKind': 'sa', 'ending': '9087'});
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light), home: Scaffold(body: LinkedPatientRow(asked, onTap: () => opened++))));
    expect(find.text('ID ending 9087'), findsOneWidget);
    expect(find.textContaining('waiting for them to say yes'), findsOneWidget);
    await tester.tap(find.text('ID ending 9087'));
    expect(opened, 0);
  });
}
