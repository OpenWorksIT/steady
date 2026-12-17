// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A one-page handout for someone a clinician invites: what Steady is, what joining means, and
// their invite QR code and code, so they can take it home (printed or emailed), think it over and
// join when they're ready. Built on the device; nothing is sent anywhere.
//
// It never names the patient: the page may be left lying around, and the code alone says nothing
// about whom it is for. The clinician's name is on it, as on an appointment card.
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models.dart';
import '../services/api.dart' show inviteLink;
import '../ui/source_link.dart' show kNotMedicalDevice;

const _ink = PdfColor.fromInt(0xFF1F2A33);
const _ink2 = PdfColor.fromInt(0xFF5B6770);
const _line = PdfColor.fromInt(0xFFDCE3E7);
const _soft = PdfColor.fromInt(0xFFF3F6F8);
const _brand = PdfColor.fromInt(0xFF2C5F7C);
const _accent = PdfColor.fromInt(0xFFB0690C);

const _body = pw.TextStyle(fontSize: 9.8, color: _ink, lineSpacing: 2.2);
const _small = pw.TextStyle(fontSize: 8, color: _ink2, lineSpacing: 1.6);
const _line9 = pw.TextStyle(fontSize: 9, color: _ink);

/// What goes on the handout.
class InviteSheet {
  /// The practice's name ('' for "your practice") and the server the invite is for.
  final String practice, serverUrl;

  /// The invite code as the server gives it ("ABCD-2345").
  final String code;

  /// The clinician the patient will join ('' to leave the name out).
  final String clinician;
  final DateTime expires;

  /// The crisis lines and notice the app shows (from the server's config).
  final String crisisNotice;
  final List<CrisisLine> crisisLines;

  /// The practice's logo (PNG) from its server; without it, Steady's own mark.
  final Uint8List? logo;

  const InviteSheet({
    required this.practice,
    required this.serverUrl,
    required this.code,
    required this.expires,
    this.clinician = '',
    this.crisisNotice = '',
    this.crisisLines = const [],
    this.logo,
  });

  String get practiceName => practice.trim().isEmpty ? 'your practice' : practice.trim();

  /// The server's address as a person types it: no https://, no trailing slash.
  String get address => serverUrl.trim().replaceFirst(RegExp(r'^https?://', caseSensitive: false), '').replaceAll(RegExp(r'/+$'), '');
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];

/// "Thursday 24 December 2026".
String longDay(DateTime d) => '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]} ${d.year}';

/// The handout as a PDF.
Future<Uint8List> buildInviteSheetPdf(InviteSheet s) async => (await inviteSheetDocument(s)).save();

/// The handout as a document, to save; one A4 page (the tests check it stays one).
Future<pw.Document> inviteSheetDocument(InviteSheet s) async {
  final base = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans-Bold.ttf'));
  final steadyMark = (await rootBundle.load('assets/brand/steady-mark.png')).buffer.asUint8List();
  pw.MemoryImage logo;
  try {
    logo = pw.MemoryImage(s.logo ?? steadyMark);
  } catch (_) {
    logo = pw.MemoryImage(steadyMark);
  }
  final practice = s.practiceName;
  final doc = pw.Document(
    theme: pw.ThemeData.withFont(base: base, bold: bold),
    title: 'Steady: an invitation from $practice',
    author: practice,
    creator: 'Steady (OpenWorks IT)',
  );
  doc.addPage(pw.MultiPage(
    pageTheme: const pw.PageTheme(pageFormat: PdfPageFormat.a4, margin: pw.EdgeInsets.fromLTRB(50, 36, 50, 30)),
    footer: (_) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 10),
      child: pw.Text('OpenWorks IT makes Steady and runs the practice\'s Steady server. $kNotMedicalDevice', style: _small),
    ),
    build: (_) => [
      _header(logo, practice),
      pw.SizedBox(height: 12),
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
        pw.Text('Steady', style: pw.TextStyle(fontSize: 26, fontWeight: pw.FontWeight.bold, color: _brand)),
        pw.SizedBox(width: 12),
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 4),
          child: pw.Text('Check-ins between your sessions', style: const pw.TextStyle(fontSize: 13, color: _ink2)),
        ),
      ]),
      pw.SizedBox(height: 8),
      pw.Text(
        '${_capital(s.clinician.trim().isEmpty ? practice : '${s.clinician.trim()} at $practice')} has invited you to use Steady. '
        'There\'s no rush: keep this page, think it over, and join when you\'re ready. Joining is your choice.',
        style: const pw.TextStyle(fontSize: 11, color: _ink, lineSpacing: 2.5),
      ),
      pw.SizedBox(height: 12),
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: _section('What it\'s like', const [
            'Check in when it suits you: four ratings from 1 to 5 (mood, anxiety, sleep and energy) and a note if you like.',
            'Questionnaires and exercises your clinician sends you.',
            'Reminders, if your clinician sets them: to check in, or to take your medication.',
            'If you like, a daily summary from your watch. You\'re asked first, and you can stop it at any time.',
          ]),
        ),
        pw.SizedBox(width: 24),
        pw.Expanded(
          child: _section('Your information', const [
            'What you send goes to your clinician, who looks at it alongside your sessions.',
            'It stays on the practice\'s own Steady server in South Africa, and isn\'t sold or used for advertising.',
            'Notifications only ever say “New notification”: never your name or what you wrote.',
            'Before you join, Steady shows you how your information is used. You can stop at any time.',
          ]),
        ),
      ]),
      pw.SizedBox(height: 10),
      _emergency(s),
      pw.SizedBox(height: 12),
      _join(s),
    ],
  ));
  return doc;
}

String _capital(String t) => t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);

pw.Widget _header(pw.MemoryImage logo, String practice) => pw.Container(
      padding: const pw.EdgeInsets.only(bottom: 8),
      decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: _line, width: 0.8))),
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
        pw.Container(
          height: 38,
          constraints: const pw.BoxConstraints(maxWidth: 170),
          alignment: pw.Alignment.centerLeft,
          child: pw.Image(logo, fit: pw.BoxFit.contain),
        ),
        pw.SizedBox(width: 16),
        pw.Expanded(
          child: pw.Text(practice,
              textAlign: pw.TextAlign.right, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: _ink2)),
        ),
      ]),
    );

pw.Widget _heading(String text) => pw.Row(children: [
      pw.Container(width: 3, height: 13, decoration: pw.BoxDecoration(color: _accent, borderRadius: pw.BorderRadius.circular(1.5))),
      pw.SizedBox(width: 6),
      pw.Text(text, style: pw.TextStyle(fontSize: 11.5, fontWeight: pw.FontWeight.bold, color: _ink)),
    ]);

pw.Widget _section(String title, List<String> items) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      _heading(title),
      pw.SizedBox(height: 7),
      for (final t in items)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 4),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: 10, child: pw.Text('•', style: _body)),
            pw.Expanded(child: pw.Text(t, style: _body)),
          ]),
        ),
    ]);

pw.Widget _emergency(InviteSheet s) => pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(12, 9, 12, 10),
      decoration: const pw.BoxDecoration(
        color: _soft,
        border: pw.Border(left: pw.BorderSide(color: _accent, width: 3)),
      ),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('Steady is not an emergency service', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold, color: _ink)),
        pw.SizedBox(height: 3),
        pw.Text(
          s.crisisNotice.trim().isNotEmpty
              ? s.crisisNotice.trim()
              : 'Nobody watches the app around the clock. If you need help now, call one of these numbers.',
          style: _body,
        ),
        if (s.crisisLines.isNotEmpty) ...[
          pw.SizedBox(height: 4),
          pw.Table(
            columnWidths: const {0: pw.FlexColumnWidth(2.3), 1: pw.FixedColumnWidth(92), 2: pw.FlexColumnWidth(1.5)},
            children: [
              for (final l in s.crisisLines)
                pw.TableRow(children: [
                  pw.Padding(padding: const pw.EdgeInsets.only(top: 1, right: 8), child: pw.Text(l.label, style: _line9)),
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 1, right: 8),
                    child: pw.Text(l.number, style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: _ink)),
                  ),
                  pw.Padding(padding: const pw.EdgeInsets.only(top: 1), child: pw.Text(l.hours, style: _line9.copyWith(color: _ink2))),
                ]),
            ],
          ),
        ],
      ]),
    );

pw.Widget _step(int n, String text) => pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 7),
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Container(
          width: 16,
          height: 16,
          alignment: pw.Alignment.center,
          decoration: const pw.BoxDecoration(color: _brand, shape: pw.BoxShape.circle),
          child: pw.Text('$n', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
        ),
        pw.SizedBox(width: 8),
        pw.Expanded(child: pw.Text(text, style: _body)),
      ]),
    );

pw.Widget _join(InviteSheet s) => pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _brand, width: 1.2),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('When you\'re ready to join', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold, color: _brand)),
        pw.SizedBox(height: 8),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Column(children: [
            pw.BarcodeWidget(
              barcode: pw.Barcode.qrCode(errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium),
              data: inviteLink(s.serverUrl, s.code),
              width: 120,
              height: 120,
              drawText: false,
            ),
            pw.SizedBox(height: 6),
            pw.Text(s.code, style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold, color: _ink, letterSpacing: 2)),
          ]),
          pw.SizedBox(width: 18),
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _step(1, 'Scan this code with your phone\'s camera, and install Steady from Google Play or the App Store.'),
              _step(2, 'Open Steady, tap “Scan invite QR code” and scan this code again. Steady connects to your practice by itself.'),
              _step(3, 'Fill in your name, email address and a password, and agree to how your information is used.'),
              pw.SizedBox(height: 2),
              pw.Text(
                'No camera? In Steady, enter the server address ${s.address}, tap “I have an invite code” and type '
                'the code. On a computer, go to ${s.address} and do the same.',
                style: _small,
              ),
            ]),
          ),
        ]),
        pw.SizedBox(height: 8),
        pw.Text(
          'This code is just for you. It works once, until ${longDay(s.expires)}. If it runs out, ask your clinician for a new one.',
          style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: _ink),
        ),
      ]),
    );
