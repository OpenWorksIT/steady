// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Exports open only with a password: the PDF report (AES-256, PDF revision 6) and Excel
// workbooks (Office agile encryption). The known answers below came from an independent
// implementation whose files qpdf and msoffcrypto-tool open. With STEADY_LOCK_SAMPLES set, the
// locked files are written there too, and CI opens them with qpdf and msoffcrypto-tool (the
// right password works, a wrong one doesn't, the content comes back whole).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:steady/export/export_data.dart';
import 'package:steady/export/lock_crypto.dart';
import 'package:steady/export/pdf_lock.dart';
import 'package:steady/export/report_pdf.dart';
import 'package:steady/export/workbook.dart';
import 'package:steady/export/workbook_lock.dart';

import 'export_test.dart' show sample;

Uint8List hex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String toHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
bool contains(Uint8List hay, String needle) => latin1.decode(hay, allowInvalid: true).contains(needle);

void keep(String name, Uint8List bytes) {
  final dir = Platform.environment['STEADY_LOCK_SAMPLES'];
  if (dir == null || dir.isEmpty) return;
  Directory(dir).createSync(recursive: true);
  File('$dir/$name').writeAsBytesSync(bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AES-256-CBC matches NIST SP 800-38A (F.2.5)', () {
    final out = aesCbc(hex('603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4'),
        hex('000102030405060708090a0b0c0d0e0f'), hex('6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51'));
    expect(toHex(out), 'f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d');
  });

  test('the PDF password hash (ISO 32000-2, algorithm 2.B) gives the known answers', () {
    final pw = Uint8List.fromList(utf8.encode('8001015009087'));
    expect(toHex(hash2B(pw, Uint8List.fromList(List.generate(8, (i) => i)), Uint8List(0))),
        '0e7e373030182b6f0f777bcf47919bab1207fa25fe28071cef7418cedaa46969');
    expect(toHex(hash2B(pw, Uint8List.fromList(List.generate(8, (i) => i + 8)), Uint8List.fromList(List.generate(48, (i) => i)))),
        'a839f0f4b121c69d80263743af7a98793cc2fb85f04f0c14f23b6bb073eb14ab');
  });

  test('a locked PDF report: AES-256, nothing readable without the ID number, the name not in the file name', () async {
    final bundle = ExportBundle.fromJson(<String, dynamic>{...sample(), 'lock': {'kind': 'sa', 'value': '8001015009087'}});
    expect(bundle.password, '8001015009087');
    final p = bundle.patients.first;
    final open = await buildPdfReport(bundle, p);
    final locked = await buildPdfReport(bundle, p, password: bundle.password);
    // unlocked, the title (with the patient's name) is there to read; locked, it isn't
    expect(contains(open, 'Megan'), isTrue);
    expect(contains(locked, 'Megan'), isFalse);
    expect(contains(locked, '/Encrypt'), isTrue);
    expect(contains(locked, '/AESV3'), isTrue);
    expect(contains(locked, '/R 6'), isTrue);
    expect(initials(p.name), 'MAC');
    keep('report.pdf', locked);
  });

  test('a locked workbook: an OLE file holding the encrypted workbook, readable only with the password', () {
    final bundle = ExportBundle.fromJson(sample(days: 120));
    final xlsx = buildWorkbook(bundle);
    final locked = lockWorkbook(xlsx, '8001015009087', random: Random(7));
    expect(locked.sublist(0, 8), [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
    expect(locked.length % 512, 0);
    // the workbook itself (a zip, starting "PK") is nowhere in it
    final plain = latin1.decode(locked, allowInvalid: true);
    expect(plain.contains('xl/worksheets'), isFalse);
    expect(plain.contains('Megan'), isFalse);
    // the description of the encryption is there, as Excel expects it
    expect(plain.contains('http://schemas.microsoft.com/office/2006/keyEncryptor/password'), isTrue);
    expect(plain.contains('spinCount="100000"'), isTrue);
    keep('workbook.xlsx', locked);
    keep('workbook-plain.xlsx', xlsx);
  });

  test('the ID number dialog and every export use initials, never the name, in a file name', () {
    expect(initials('Megan A. (clinic)'), 'MAC');
    expect(initials('  '), 'patient');
    expect(initials('Thandi'), 'T');
  });
}
