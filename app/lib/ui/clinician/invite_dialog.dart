// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app_state.dart';
import '../../export/export_data.dart' show dayText;
import '../../export/invite_sheet_pdf.dart';
import '../../export/save_file.dart';
import '../../services/api.dart';
import '../theme.dart';
import '../widgets.dart';

/// The invite QR code and code, for the patient to scan or type, and a one-page handout with
/// them to print or email (for someone who wants to think it over first).
Future<void> showInviteCode(BuildContext context, String serverUrl, String code, DateTime expires, {String? forClinician}) {
  final state = AppScope.of(context);
  final api = state.api;
  final cfg = state.config;
  Future<void> handout(BuildContext c) async {
    try {
      final bytes = await buildInviteSheetPdf(InviteSheet(
        practice: cfg.practiceName,
        serverUrl: serverUrl,
        code: code,
        expires: expires,
        clinician: forClinician ?? api.myName,
        crisisNotice: cfg.crisisNotice,
        crisisLines: cfg.crisisLines,
        logo: await api.brandLogo(cfg.brandLogo),
      ));
      // no name in the file name or subject: the page is about Steady, not about the patient
      await saveBytes(bytes, 'steady-invite-${dayText(DateTime.now())}.pdf', 'application/pdf',
          subject: 'Steady: an invitation from ${cfg.practiceName}');
    } catch (e) {
      if (c.mounted) showSnack(c, errorText(e));
    }
  }

  return showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(forClinician == null ? 'Invite code' : 'Invite code for $forClinician'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Center(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                  child: QrImageView(
                    data: inviteLink(serverUrl, code),
                    size: 220,
                    backgroundColor: Colors.white,
                    semanticsLabel: 'Invite QR code',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Center(child: SelectableText(code, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: 2))),
              const SizedBox(height: 12),
              const Text('Your patient installs Steady, taps "Scan invite QR code" and points the camera here. '
                  'Steady connects to the practice and fills in the code.'),
              const SizedBox(height: 6),
              const Text('No app yet? They scan it with the phone\'s camera, which takes them to Steady on Google Play '
                  'or the App Store.'),
              const SizedBox(height: 6),
              Text('Or they type the code. It works once and expires on ${expires.day}/${expires.month}/${expires.year}.',
                  style: TextStyle(color: context.sc.ink2)),
              const SizedBox(height: 14),
              const Text('Want to think it over first? Give them a page about Steady with this code on it, '
                  'to take home: print it, or attach it to an email.'),
              const SizedBox(height: 4),
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
                onPressed: () => handout(c),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Page to print or email (PDF)'),
              ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.pop(c);
                showSnack(context, 'Code copied');
              },
              child: const Text('Copy'),
            ),
            FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
          ],
        ),
      );
}
