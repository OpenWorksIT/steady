// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../services/api.dart';
import '../ui/widgets.dart';
import 'export_data.dart';
import 'heidi_pdf.dart';
import 'report_pdf.dart';
import 'save_file.dart';
import 'workbook.dart';
import 'workbook_lock.dart';

const _xlsx = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// [locked]: the file opens only with a password, said how.
Future<bool> _confirm(BuildContext context, String what, {String locked = ''}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Export $what'),
      content: Text('The file holds confidential health information. Save it to the patient file or the '
          'practice\'s records, not to email, chat or a shared folder. The export is noted in the audit log.'
          '${locked.isEmpty ? '' : '\n\n$locked'}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Export')),
      ],
    ),
  );
  return ok == true;
}

const _lockedById = 'It opens only with the patient\'s ID number. If you send it to someone, give them the number '
    'another way, by phone for example, never in the same email.';

/// Asks for a patient's ID number, or a new one ([current]). Returns it as saved, or null.
Future<PatientIdNumber?> editIdNumber(BuildContext context, String patientId, {String why = '', PatientIdNumber? current}) async {
  final api = AppScope.api(context);
  var kind = current?.kind == 'passport' ? 'passport' : 'sa';
  final ctl = TextEditingController();
  String? error;
  PatientIdNumber? saved;
  var busy = false;
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        title: Text(current == null ? 'Their ID number' : 'Change their ID number'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (why.isNotEmpty) ...[Text(why), const SizedBox(height: 12)],
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'sa', label: Text('South African ID')),
                ButtonSegment(value: 'passport', label: Text('Passport or other')),
              ],
              selected: {kind},
              onSelectionChanged: (v) => setLocal(() {
                kind = v.first;
                error = null;
              }),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              // keyboards don't learn from what's typed here
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: kind == 'sa' ? TextInputType.number : TextInputType.text,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: kind == 'sa' ? 'ID number (13 digits)' : 'Passport or ID number',
                errorText: error,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Text(
                'It\'s the password for every PDF report and workbook you export for them, and how another practice '
                'can find them to ask to see their Steady (they agree on their phone first). Only their own clinician sees '
                'it; the audit log notes when it was added, never the number.',
                style: Theme.of(c).textTheme.bodySmall),
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setLocal(() => busy = true);
                    try {
                      saved = await api.setIdNumber(patientId, kind: kind, number: ctl.text);
                      if (c.mounted) Navigator.pop(c);
                    } catch (e) {
                      setLocal(() {
                        busy = false;
                        error = errorText(e);
                      });
                    }
                  },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  ctl.dispose();
  return saved;
}

/// No export for anyone without their ID number on file: asks for it first. False when it's
/// still not there.
Future<bool> ensureIdNumber(BuildContext context, String patientId) async {
  final api = AppScope.api(context);
  // a patient at another practice was found by their ID number: that practice checks it's there
  if (isLinkedPatient(patientId)) return true;
  bool own;
  try {
    final got = await api.idNumberOnFile(patientId);
    if (got.number != null) return true;
    own = got.own;
  } catch (e) {
    if (context.mounted) showSnack(context, errorText(e));
    return false;
  }
  if (!context.mounted) return false;
  if (!own) {
    // only their own clinician adds it
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('No ID number yet'),
        content: const Text('Every export opens with the patient\'s ID number. Their own clinician adds it, in Patient settings; '
            'you can export once it\'s there.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
    return false;
  }
  final added = await editIdNumber(context, patientId,
      why: 'Every export for a patient opens only with their ID number, so it\'s needed before the first one.');
  return added != null;
}

/// A password of the clinician's own, for the workbook of all their patients. Null: cancelled.
Future<String?> _choosePassword(BuildContext context) async {
  final a = TextEditingController(), b = TextEditingController();
  String? error;
  String? chosen;
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        title: const Text('A password for this file'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('The workbook holds all your patients, so it opens with a password you choose: at least 10 '
                'characters. Steady doesn\'t keep it, and without it the file can\'t be opened.'),
            const SizedBox(height: 12),
            TextField(
              controller: a,
              obscureText: true,
              autofocus: true,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: b,
              obscureText: true,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: 'Again', errorText: error, border: const OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (a.text.length < 10) {
                setLocal(() => error = 'At least 10 characters.');
              } else if (a.text != b.text) {
                setLocal(() => error = 'The two don\'t match.');
              } else {
                chosen = a.text;
                Navigator.pop(c);
              }
            },
            child: const Text('Lock it with this'),
          ),
        ],
      ),
    ),
  );
  a.dispose();
  b.dispose();
  return chosen;
}

Future<void> _run(BuildContext context, Future<void> Function() fn) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Preparing the export...')));
  try {
    await fn();
    messenger.hideCurrentSnackBar();
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(errorText(e))));
  }
}

/// A PDF report with charts for one patient, locked with their ID number.
Future<void> exportPatientPdf(BuildContext context, String patientId) async {
  final api = AppScope.api(context);
  final logoPath = AppScope.of(context).config.brandLogo;
  if (!await ensureIdNumber(context, patientId) || !context.mounted) return;
  if (!await _confirm(context, 'a PDF report', locked: _lockedById)) return;
  if (!context.mounted) return;
  await _run(context, () async {
    final bundle = ExportBundle.fromJson(await api.exportPatient(patientId));
    if (bundle.patients.isEmpty) throw const FormatException('Nothing to export.');
    if (bundle.password.isEmpty) throw const FormatException('The server sent no ID number to lock the file with.');
    final p = bundle.patients.first;
    final logo = await api.brandLogo(logoPath);
    final bytes = await buildPdfReport(bundle, p, practiceLogo: logo, password: bundle.password);
    // the name in neither the file's name nor the subject: they show even when the file is locked
    await saveBytes(bytes, 'steady-report-${initials(p.name)}-${dayText(bundle.generatedAt)}.pdf', 'application/pdf',
        subject: 'Steady report');
  });
}

/// A text-first PDF for Heidi (the practice's AI scribe) to read as session context. Offers
/// "since the last export" (only what's new), "everything", or chosen dates.
Future<void> exportHeidiPdf(BuildContext context, String patientId) async {
  final api = AppScope.api(context);
  HeidiMark? last;
  try {
    last = HeidiMark.fromJson(await api.lastHeidiExport(patientId));
  } catch (e) {
    if (context.mounted) showSnack(context, errorText(e));
    return;
  }
  if (!context.mounted) return;
  final today = DateTime.now();
  final lastTo = last == null ? null : DateTime.tryParse(last.to);
  final nextFrom = lastTo?.add(const Duration(days: 1));
  final nothingNew = nextFrom != null && dayText(nextFrom).compareTo(dayText(today)) > 0;
  var kind = last != null && !nothingNew ? HeidiKind.since : HeidiKind.all;
  DateTimeRange? chosen;
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        title: const Text('Export for AI note-taking'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('A PDF written for an AI scribe to read as context: how to read it, the data with dates, and what not to infer. '
                'Add it to the session in your note-taking tool. Once exported, it is part of your clinical record.'),
            const SizedBox(height: 10),
            for (final o in [
              if (last != null)
                (
                  HeidiKind.since,
                  'Since the last export',
                  nothingNew ? 'The last export already covers today' : 'From ${dayText(nextFrom!)}: part ${last.part + 1}, adds to the earlier file',
                  !nothingNew,
                ),
              (HeidiKind.all, 'Everything', 'From when they joined (starts a new series)', true),
              (HeidiKind.range, 'Choose dates', chosen == null ? 'Not part of the series' : '${dayText(chosen!.start)} to ${dayText(chosen!.end)}', true),
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: o.$4,
                leading: Icon(kind == o.$1 ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: kind == o.$1 ? Theme.of(c).colorScheme.primary : null),
                title: Text(o.$2),
                subtitle: Text(o.$3),
                onTap: () => setLocal(() => kind = o.$1),
              ),
            if (kind == HeidiKind.range)
              TextButton.icon(
                icon: const Icon(Icons.date_range),
                label: const Text('Pick the dates'),
                onPressed: () async {
                  final r = await showDateRangePicker(context: c, firstDate: DateTime(2024), lastDate: today, initialDateRange: chosen);
                  if (r != null) setLocal(() => chosen = r);
                },
              ),
            const SizedBox(height: 6),
            Text('Tip: in your AI scribe, link the session to the patient\'s profile, so each new file adds to what it already has.',
                style: Theme.of(c).textTheme.bodySmall),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: kind == HeidiKind.range && chosen == null ? null : () => Navigator.pop(c, true), child: const Text('Export')),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;
  // needed on file like any export; this file isn't locked, so an AI scribe can read it
  if (!await ensureIdNumber(context, patientId) || !context.mounted) return;
  if (!await _confirm(context, 'for AI note-taking')) return;
  if (!context.mounted) return;
  await _run(context, () async {
    final from = switch (kind) { HeidiKind.since => dayText(nextFrom!), HeidiKind.range => dayText(chosen!.start), HeidiKind.all => null };
    final to = kind == HeidiKind.range ? dayText(chosen!.end) : dayText(today);
    final bundle = ExportBundle.fromJson(await api.exportPatient(patientId, from: from, to: to));
    if (bundle.patients.isEmpty) throw const FormatException('Nothing to export.');
    final p = bundle.patients.first;
    final bytes = await buildHeidiPdf(bundle, p, kind: kind, previous: last);
    final part = kind == HeidiKind.since && last != null ? '-part${last.part + 1}' : '';
    await saveBytes(bytes, 'steady-ai-notes-${initials(p.name)}-${dayText(bundle.generatedAt)}$part.pdf', 'application/pdf',
        subject: 'Steady for AI notes');
    if (kind != HeidiKind.range) {
      await api.markHeidiExport(patientId,
          kind: kind == HeidiKind.since ? 'since' : 'all', from: p.from == null ? (from ?? dayText(today)) : dayText(p.from!), to: to);
    }
  });
}

/// An Excel workbook for one patient (locked with their ID number), or all of this clinician's
/// patients when [patientId] is null (locked with a password the clinician chooses; patients
/// without an ID number on file are left out, and named).
Future<void> exportExcel(BuildContext context, {String? patientId}) async {
  final api = AppScope.api(context);
  var password = '';
  if (patientId != null) {
    if (!await ensureIdNumber(context, patientId) || !context.mounted) return;
    if (!await _confirm(context, 'to Excel', locked: _lockedById)) return;
  } else {
    if (!await _confirm(context, 'all your patients to Excel')) return;
    if (!context.mounted) return;
    password = await _choosePassword(context) ?? '';
    if (password.isEmpty) return;
  }
  if (!context.mounted) return;
  List<String> leftOut = const [];
  await _run(context, () async {
    final bundle = ExportBundle.fromJson(patientId == null ? await api.exportAll() : await api.exportPatient(patientId));
    if (patientId != null) password = bundle.password;
    if (password.isEmpty) throw const FormatException('The server sent no ID number to lock the file with.');
    leftOut = bundle.leftOut;
    final name = patientId == null || bundle.patients.isEmpty ? 'all-patients' : initials(bundle.patients.first.name);
    await saveBytes(lockWorkbook(buildWorkbook(bundle), password), 'steady-$name-${dayText(bundle.generatedAt)}.xlsx', _xlsx,
        subject: 'Steady export');
  });
  if (leftOut.isNotEmpty && context.mounted) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${leftOut.length} ${leftOut.length == 1 ? 'patient' : 'patients'} left out'),
        content: Text('No export includes a patient until their ID number is on file: ${leftOut.join(', ')}. '
            'Add it from their page (Patient settings > ID number), then export again.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
  }
}

/// Shows a temporary password once, for the person who reset it to pass on.
/// [emailed]: the patient was also emailed a code (to this masked address) that only they can
/// use to finish the reset.
Future<void> showTemporaryPassword(BuildContext context, String name, String password, {String emailed = ''}) => showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Temporary password for $name'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText(password, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 1.5, fontFamily: 'monospace')),
          const SizedBox(height: 12),
          const Text('Give it to them by phone or in person, not by email or chat. They\'re signed out everywhere now, '
              'and choose their own password when they sign in with this one. It isn\'t shown again.'),
          if (emailed.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('We\'ve also emailed $emailed a code. They need both to finish: the temporary password alone '
                'can\'t set a new one. If the email doesn\'t arrive, their clinician can reset it instead.'),
          ],
        ]),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
      ),
    );

/// Asks, then resets someone's password and shows the temporary one.
Future<void> resetPasswordFlow(BuildContext context, {required String userId, required String name, bool staff = false}) async {
  var twoStep = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        title: Text('Reset $name\'s password?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('They\'ll be signed out on every device and get a temporary password from you.'),
          if (staff)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: twoStep,
              onChanged: (v) => setLocal(() => twoStep = v == true),
              title: const Text('Also reset two-step sign-in (lost phone)'),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Reset')),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    final r = await AppScope.api(context).resetPassword(userId, twoStep: twoStep);
    if (context.mounted) await showTemporaryPassword(context, name, r.password, emailed: r.emailed);
  } catch (e) {
    if (context.mounted) showSnack(context, errorText(e));
  }
}
