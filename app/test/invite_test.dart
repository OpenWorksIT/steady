// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:steady/export/invite_sheet_pdf.dart';
import 'package:steady/models.dart';
import 'package:steady/services/api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('invite links round-trip', () {
    final link = inviteLink('https://steady.example.co.za/', 'abcd-2345');
    expect(link, 'https://steady.example.co.za/join?invite=ABCD2345');
    final inv = parseInviteLink(link)!;
    expect(inv.server, 'https://steady.example.co.za');
    expect(inv.code, 'ABCD2345');
  });

  test('keeps a port and a path', () {
    final inv = parseInviteLink('https://example.org:8443/steady/?invite=WXYZ-7890')!;
    expect(inv.server, 'https://example.org:8443/steady');
    expect(inv.code, 'WXYZ7890');
  });

  test('older links without /join still work', () {
    final inv = parseInviteLink('https://steady.example.co.za/?invite=ABCD2345')!;
    expect(inv.server, 'https://steady.example.co.za');
  });

  test('rejects things that are not invites', () {
    expect(parseInviteLink('hello'), isNull);
    expect(parseInviteLink('https://example.org/'), isNull);
    expect(parseInviteLink('https://example.org/?invite=ABC'), isNull);
    expect(parseInviteLink('ftp://example.org/?invite=ABCD2345'), isNull);
    expect(parseInviteLink('javascript:alert(1)//?invite=ABCD2345'), isNull);
  });

  group('the invite page to print or email', () {
    final expires = DateTime(2026, 12, 24, 22, 30);

    test('dates and the address as people read them', () {
      expect(longDay(expires), 'Thursday 24 December 2026');
      final s = InviteSheet(practice: '  ', serverUrl: 'https://vr.steadyapp.co.za/', code: 'ABCD-2345', expires: expires);
      expect(s.address, 'vr.steadyapp.co.za');
      expect(s.practiceName, 'your practice');
      expect(InviteSheet(practice: 'P', serverUrl: 'http://example.org:8443/steady//', code: 'A', expires: expires).address,
          'example.org:8443/steady');
    });

    test('stays on one page, even with long names and every crisis line', () async {
      final sheet = InviteSheet(
        practice: 'The Very Long Name of a Clinical Psychology and Counselling Practice (Pty) Ltd',
        serverUrl: 'https://a-rather-long-practice-server-name.steadyapp.co.za',
        code: 'ABCD-2345',
        expires: expires,
        clinician: 'Dr Anna-Marie van der Westhuizen-Oberholzer',
        crisisNotice: 'This app isn\'t monitored around the clock. If you need help now, call one of these numbers.',
        crisisLines: [
          CrisisLine('SADAG Suicide Crisis Line', '0800 567 567', '24 hours, free'),
          CrisisLine('Emergency services from a mobile', '112', '24 hours'),
          for (var i = 0; i < 5; i++) CrisisLine('The practice\'s own after-hours line $i', '041 000 000$i', 'weekdays 17:00 to 22:00'),
        ],
      );
      final doc = await inviteSheetDocument(sheet);
      final bytes = await doc.save();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(doc.document.pdfPageList.pages, hasLength(1));
    });

    test('a practice without a logo or clinician name', () async {
      final sheet = InviteSheet(practice: 'VR Clinical Psychology', serverUrl: 'https://vr.steadyapp.co.za', code: 'WXYZ-7890', expires: expires);
      final doc = await inviteSheetDocument(sheet);
      final bytes = await doc.save();
      expect(doc.document.pdfPageList.pages, hasLength(1));
      // CI reads a sample (STEADY_HANDOUT_SAMPLE) to check its text and that it stays one page
      final out = Platform.environment['STEADY_HANDOUT_SAMPLE'];
      if (out != null && out.isNotEmpty) {
        File(out)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
      }
    });
  });
}
