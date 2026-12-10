// SPDX-License-Identifier: AGPL-3.0-or-later
// A patient seen at more than one practice (docs/SHARING.md, services/sharing.dart):
//   - asking another practice to see a patient, by their exact ID number;
//   - the patients a clinician sees at other practices, on their list and on their own page;
//   - on a patient's page at their own practice: who else sees them, and who is primary.
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../export/export_actions.dart';
import '../../models.dart';
import '../../services/api.dart';
import '../../services/sharing.dart';
import '../patient/history_screen.dart';
import '../theme.dart';
import '../wearable/wearable_views.dart';
import '../widgets.dart';
import 'clinician_shell.dart';
import 'radr_tab.dart';

/* ---------------- asking another practice ---------------- */

/// Asks a practice in Steady's network to see the patient with an exact ID number. The patient
/// is asked on their own phone; nothing is shown until they say yes. [onAdded] runs after a
/// request went out (or one already stood).
Future<void> addFromAnotherPractice(BuildContext context, {VoidCallback? onAdded}) async {
  final api = AppScope.api(context);
  NetworkPractices net;
  try {
    net = await api.network();
  } catch (e) {
    if (context.mounted) showSnack(context, errorText(e));
    return;
  }
  if (!context.mounted) return;
  if (!net.on || net.practices.isEmpty) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Not in Steady\'s network yet'),
        content: const Text('Your practice\'s Steady isn\'t connected to other practices yet, so patients can\'t be '
            'shared between practices. OpenWorks IT connects practices on request.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
    return;
  }
  final number = TextEditingController();
  var practice = net.practices.length == 1 ? net.practices.first.id : '';
  var kind = 'sa';
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('A patient from another practice'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Steady looks for them at that practice by this exact number. They\'re asked on their own phone, and you '
                'see nothing until they say yes. The search is in both practices\' access logs.',
                style: TextStyle(color: c.sc.ink2)),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: practice.isEmpty ? null : practice,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Practice'),
              items: [for (final p in net.practices) DropdownMenuItem(value: p.id, child: Text(p.name, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => set(() => practice = v ?? ''),
            ),
            const SizedBox(height: 14),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'sa', label: Text('South African ID')),
                ButtonSegment(value: 'passport', label: Text('Passport or other')),
              ],
              selected: {kind},
              onSelectionChanged: (s) => set(() => kind = s.first),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: number,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              keyboardType: kind == 'sa' ? TextInputType.number : TextInputType.text,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(labelText: kind == 'sa' ? 'ID number (13 digits)' : 'Passport or ID number'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: practice.isEmpty ? null : () => Navigator.pop(c, true), child: const Text('Ask')),
        ],
      ),
    ),
  );
  final typed = number.text.trim();
  number.dispose();
  if (go != true || !context.mounted) return;
  try {
    final r = await api.askLinked(practice: practice, kind: kind, number: typed);
    if (!context.mounted) return;
    if (!r.found) {
      showSnack(context, 'Nobody with that number at ${r.practice}. Check the number, or ask the patient which practice they joined.');
      return;
    }
    onAdded?.call();
    showSnack(
        context,
        switch (r.already) {
          'granted' => 'You can already see their Steady: they\'re in your list under From other practices.',
          'asked' => 'You asked already. They\'ll be asked again when they next open Steady.',
          _ => 'Asked. They\'ll be asked on their phone, and you\'ll be told when they answer.',
        });
  } catch (e) {
    if (context.mounted) showSnack(context, errorText(e));
  }
}

/* ---------------- on the list ---------------- */

/// A patient at another practice, on this clinician's list.
class LinkedPatientRow extends StatelessWidget {
  final LinkedPatient p;
  final VoidCallback onTap;
  const LinkedPatientRow(this.p, {required this.onTap, super.key});
  @override
  Widget build(BuildContext context) {
    final s = p.summary;
    final small = context.tt.bodySmall;
    final String line;
    if (p.unreachable != null) {
      line = 'Can\'t reach ${p.practice.isEmpty ? 'their practice' : p.practice} just now';
    } else if (p.status == 'asked') {
      line = 'Asked ${relTime(p.askedAt)}: waiting for them to say yes on their phone';
    } else if (s == null) {
      line = p.status == 'granted' ? 'Their account is stopped at ${p.practice}' : 'No longer shared with you';
    } else {
      line = s.lastCheckinAt == null ? 'No check-ins yet' : 'Last check-in ${relTime(s.lastCheckinAt)} · mood ${s.lastMood}/5';
    }
    final open = s?.flags.where((f) => f.reviewed == null).toList() ?? const <Flag>[];
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: p.granted && s != null ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            Avatar(p.granted && p.name.isNotEmpty ? _initials(p.name) : '?'),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.shownName, style: context.tt.titleMedium, overflow: TextOverflow.ellipsis),
                Text(line, style: small?.copyWith(color: context.sc.ink2)),
                Row(children: [
                  Icon(Icons.hub_outlined, size: 13, color: context.sc.ink3),
                  const SizedBox(width: 3),
                  Expanded(
                    child: Text(
                        [
                          'At ${p.practice}',
                          if (p.primaryYou) 'you\'re their primary clinician' else if (p.primary != null) 'primary: ${p.primary}',
                        ].join(' · '),
                        overflow: TextOverflow.ellipsis,
                        style: small?.copyWith(color: context.sc.ink3)),
                  ),
                ]),
                if (p.waitingForYou.isNotEmpty || open.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    if (p.waitingForYou.isNotEmpty) const FlagChip('Primary care: your answer', Severity.info),
                    for (final f in open.take(3)) FlagChip(f.label, f.severity),
                  ]),
                ],
              ]),
            ),
            if (s != null) Sparkline(s.mood),
          ]),
        ),
      ),
    );
  }
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? '?' : parts.take(2).map((p) => p[0].toUpperCase()).join();
}

/* ---------------- a patient at another practice ---------------- */

class _Linked {
  final PatientSummary summary;
  final LinkedPatient link;
  final List<Assignment> assignments;
  final List<Checkin> checkins;
  _Linked(this.summary, this.link, this.assignments, this.checkins);
}

/// One patient at another practice: read live from there, read only, unless this clinician is
/// their primary clinician (then they send things and set the reminder too).
class LinkedPatientScreen extends StatefulWidget {
  final LinkedPatient patient;
  const LinkedPatientScreen({required this.patient, super.key});
  @override
  State<LinkedPatientScreen> createState() => _LinkedPatientScreenState();
}

class _LinkedPatientScreenState extends State<LinkedPatientScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  Key _key = UniqueKey();
  String get _id => widget.patient.id;
  String get _name => widget.patient.shownName;

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _key = UniqueKey());

  Future<_Linked> _load() async {
    final api = AppScope.api(context);
    final r = await Future.wait([api.linkedSummary(_id), api.linkedActivity(_id)]);
    final s = r[0] as ({PatientSummary summary, LinkedPatient link});
    final a = r[1] as ({List<Assignment> assignments, List<Checkin> checkins});
    return _Linked(s.summary, s.link, a.assignments, a.checkins);
  }

  Future<void> _act(String action, Map<String, dynamic> body, {String? done}) async {
    await guarded(context, () => AppScope.api(context).linkedAct(_id, action, body), done: done);
    if (mounted) _reload();
  }

  Future<void> _send() async {
    final api = AppScope.api(context);
    List<({String id, String name, String kind})> list;
    try {
      list = await api.linkedInstruments(_id);
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
      return;
    }
    if (!mounted) return;
    var chosen = '';
    var repeat = 'once';
    final note = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Send to $_name'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('From ${widget.patient.practice}\'s library. It goes to their phone as from you.', style: TextStyle(color: c.sc.ink2)),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: chosen.isEmpty ? null : chosen,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Questionnaire or exercise'),
                  items: [for (final i in list) DropdownMenuItem(value: i.id, child: Text(i.name, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => set(() => chosen = v ?? ''),
                ),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final r in const [
                    ('once', 'Once'),
                    ('daily', 'Daily'),
                    ('weekly', 'Weekly'),
                    ('fortnightly', 'Fortnightly'),
                    ('monthly', 'Monthly'),
                    ('quarterly', 'Quarterly'),
                  ])
                    ChoiceChip(label: Text(r.$2), selected: repeat == r.$1, onSelected: (_) => set(() => repeat = r.$1)),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: note,
                  maxLength: 280,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'A note for them (optional)'),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: chosen.isEmpty ? null : () => Navigator.pop(c, true), child: const Text('Send')),
          ],
        ),
      ),
    );
    final text = note.text.trim();
    note.dispose();
    if (go != true || !mounted) return;
    await _act('assign', {'instrument': chosen, 'repeat': repeat, 'note': text}, done: 'Sent to $_name');
  }

  Future<void> _reminder() async {
    final api = AppScope.api(context);
    Map<String, dynamic> now;
    try {
      now = await api.linkedAct(_id, 'reminder', {'view': true});
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
      return;
    }
    if (!mounted) return;
    final r = PatientReminder.fromJson(now);
    final parts = r.at.split(':');
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Daily check-in reminder'),
        content: Text(
            '${r.on ? 'On, at ${r.at} their time${r.setBy.isEmpty ? '' : ' (set by ${r.setBy})'}.' : 'Off.'} '
            'They checked in on ${r.checkedIn} of the last ${r.days} days. A reminder is a push with nothing in it, once a day, '
            'only if they haven\'t checked in yet.',
            style: TextStyle(color: c.sc.ink2)),
        actions: [
          if (r.on) TextButton(onPressed: () => Navigator.pop(c, 'off'), child: const Text('Switch off')),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, 'set'), child: Text(r.on ? 'Change the time' : 'Set a time')),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    var at = '';
    if (choice == 'set') {
      final t = await showTimePicker(
        context: context,
        helpText: 'Remind $_name at (their time)',
        initialTime: parts.length == 2
            ? TimeOfDay(hour: int.tryParse(parts[0]) ?? 19, minute: int.tryParse(parts[1]) ?? 0)
            : const TimeOfDay(hour: 19, minute: 0),
      );
      if (t == null || !mounted) return;
      at = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    await _act('reminder', {'at': at}, done: at.isEmpty ? 'Reminder off' : 'Reminder set for $at');
  }

  Future<void> _askPrimary(LinkedPatient l) async {
    final msg = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Ask to become primary clinician'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${l.primary ?? 'Their primary clinician'} decides. Only the primary clinician sends things to $_name and sets their '
              'reminder; ${l.home?.practice ?? 'their practice'} keeps their Steady either way.',
              style: TextStyle(color: c.sc.ink2)),
          const SizedBox(height: 10),
          TextField(
            controller: msg,
            maxLength: 500,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'A message with it (optional)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Ask')),
        ],
      ),
    );
    final text = msg.text.trim();
    msg.dispose();
    if (go != true || !mounted) return;
    await _act('primary-request', {'message': text}, done: 'Asked');
  }

  Future<void> _answer(PrimaryAsk a, bool yes) async {
    if (yes) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Hand primary care to ${a.who.name}?'),
          content: Text('From then on only ${a.who} sends things to $_name and sets their reminder. You keep seeing their '
              'Steady as before, read only.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Hand over')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _act('primary-answer', {'to': a.requestId, 'yes': yes}, done: yes ? 'Primary care handed to ${a.who.name}' : 'You stay primary');
  }

  /// Asks to move the patient's Steady to this practice: their practice agrees, then they do.
  Future<void> _askMove(LinkedPatient l) async {
    final here = AppScope.of(context).config.practiceName;
    final from = l.home?.practice ?? widget.patient.practice;
    final msg = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Move $_name\'s Steady to $here?'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$from agrees first, then $_name on their phone. Their check-ins, answers and watch data then come here, '
                'and they become your patient. $from keeps what it must in its own records before it removes their Steady '
                'there. Every step is in both practices\' access logs.',
                style: TextStyle(color: c.sc.ink2)),
            const SizedBox(height: 10),
            TextField(
              controller: msg,
              maxLength: 500,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'A message with it (optional)', helperText: 'Why, for their practice.'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Ask')),
        ],
      ),
    );
    final text = msg.text.trim();
    msg.dispose();
    if (go != true || !mounted) return;
    await guarded(context, () => AppScope.api(context).askMove(_id, text), done: 'Asked');
    if (mounted) _reload();
  }

  void _export(String what) {
    switch (what) {
      case 'pdf':
        exportPatientPdf(context, _id);
      case 'excel':
        exportExcel(context, patientId: _id);
      case 'heidi':
        exportHeidiPdf(context, _id);
    }
  }

  Future<void> _leave() async {
    final nav = Navigator.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Stop seeing $_name\'s Steady?'),
        content: Text('They\'re taken off your list and ${widget.patient.practice} is told. To see it again you\'d ask, and '
            'they\'d say yes, again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Stop seeing it')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guarded(context, () async {
      await AppScope.api(context).linkedAct(_id, 'leave');
      nav.pop();
    }, done: 'Taken off your list');
  }

  /// Where a move of the patient's Steady to this practice stands, or the way to ask for one.
  List<Widget> _moveLine(LinkedPatient l, TextStyle? small) {
    final from = l.home?.practice ?? widget.patient.practice;
    final here = AppScope.of(context).config.practiceName;
    final said = switch (l.moveStatus) {
      'asked' => 'You asked to move their Steady here. Waiting for $from.',
      'agreed' => '$from agreed to move their Steady here. Waiting for $_name to say yes on their phone.',
      'ready' || 'copied' => 'Both said yes: their Steady moves here within a few minutes.',
      _ => null,
    };
    return [
      if (said != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(said, style: small)),
      if (l.moveError != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(l.moveError!, style: small?.copyWith(color: context.cs.error))),
      if (said == null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => _askMove(l),
            child: Text(l.moveStatus == 'declined' ? 'Ask again to move their Steady to $here' : 'Ask to move their Steady to $here'),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(_name),
          actions: [
            // a copy for this practice's own record of the patient (read at their practice, logged at both)
            PopupMenuButton<String>(
              tooltip: 'Export',
              icon: const Icon(Icons.download_outlined),
              onSelected: _export,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('PDF report'))),
                PopupMenuItem(value: 'excel', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Export to Excel'))),
                PopupMenuItem(value: 'heidi', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('Export for AI note-taking'), subtitle: Text('Text PDF for your AI scribe; only what\'s new'))),
              ],
            ),
          ],
          bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'Overview'), Tab(text: 'Wearable'), Tab(text: 'RADR')]),
        ),
        body: TabBarView(controller: _tabs, children: [
          _overview(),
          WearableTab(patientId: _id),
          RadrTab(patientId: _id),
        ]),
      );

  Widget _overview() => Loader<_Linked>(
        key: _key,
        load: _load,
        builder: (context, d, reload) {
          final l = d.link;
          final s = d.summary;
          final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
          return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 28), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.hub_outlined),
                    const SizedBox(width: 10),
                    Expanded(child: Text('At ${l.home?.practice ?? widget.patient.practice}', style: context.tt.titleSmall)),
                  ]),
                  const SizedBox(height: 4),
                  Text(
                      '${l.home == null || l.home!.name.isEmpty ? '' : 'Registered there with ${l.home!.name}. '}You see their Steady read '
                      'only, live from there, because they said yes on their phone. Every look is in both practices\' access logs.',
                      style: small),
                  const SizedBox(height: 8),
                  Text(
                      l.primaryYou
                          ? 'You\'re their primary clinician: you send things and set their reminder.'
                          : '${l.primary ?? 'Their clinician there'} is their primary clinician.',
                      style: context.tt.bodyMedium),
                  if (l.others.isNotEmpty) Text('Also seen by ${l.others.join(', ')}.', style: small),
                  if (!l.primaryYou)
                    l.askedPrimary
                        ? Padding(padding: const EdgeInsets.only(top: 6), child: Text('You asked to take over primary care. Waiting for an answer.', style: small))
                        : Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(onPressed: () => _askPrimary(l), child: const Text('Ask to become primary clinician')),
                          ),
                  ..._moveLine(l, small),
                ]),
              ),
            ),
            for (final a in l.waitingForYou) ...[
              const SizedBox(height: 10),
              Card(
                color: context.sc.accentSoft,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.requestId == 'home' ? '${a.who} asks for primary care back' : '${a.who} asks to take over primary care',
                        style: context.tt.titleSmall),
                    if (a.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${a.message}”')),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      FilledButton(onPressed: () => _answer(a, true), child: const Text('Hand over')),
                      OutlinedButton(onPressed: () => _answer(a, false), child: const Text('Stay primary')),
                    ]),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (s.flags.isNotEmpty) ...[
              Wrap(spacing: 6, runSpacing: 6, children: [for (final f in s.flags) FlagChip(f.label, f.reviewed == null ? f.severity : Severity.none)]),
              const SizedBox(height: 12),
            ],
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const SectionHeader('Last 14 days', trailing: 'daily average, 1–5'),
                  TrendChart(mood: s.mood, anxiety: s.anxiety),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            WearableWeekCard(patientId: _id, onOpen: (_) => _tabs.animateTo(1)),
            const SizedBox(height: 12),
            if (l.primaryYou) ...[
              FilledButton.icon(onPressed: _send, icon: const Icon(Icons.send), label: const Text('Send a questionnaire or exercise')),
              const SizedBox(height: 6),
              OutlinedButton.icon(onPressed: _reminder, icon: const Icon(Icons.alarm), label: const Text('Daily check-in reminder')),
              if (s.watchLapsedSince != null)
                TextButton(
                  onPressed: () => _act('remind-watch', const {}, done: 'Reminder sent'),
                  child: const Text('Remind them to let Steady read their watch again'),
                ),
              const SizedBox(height: 8),
            ],
            const SectionHeader('Questionnaires and exercises'),
            if (d.assignments.isEmpty) Text('Nothing sent yet.', style: TextStyle(color: context.sc.ink2)),
            for (final a in d.assignments)
              Card(
                child: ListTile(
                  title: Text(a.name),
                  subtitle: Text([
                    a.status == 'done' ? 'Completed ${relTime(a.completedAt)}' : 'Sent ${relTime(a.created)}',
                    if (a.repeat.isNotEmpty && a.repeat != 'once') 'repeats ${a.repeat}',
                    if (a.byName.isNotEmpty) 'from ${a.byName}',
                  ].join(' · ')),
                  trailing: a.status == 'pending'
                      ? (l.primaryYou
                          ? TextButton(onPressed: () => _act('cancel', {'assignment': a.id}, done: 'Cancelled'), child: const Text('Cancel'))
                          : const FlagChip('Waiting', Severity.none))
                      : a.score == null
                          ? const FlagChip('Done', Severity.none)
                          : FlagChip('${_n(a.score!.total)}/${_n(a.score!.max)}', a.score!.severity),
                ),
              ),
            SectionHeader('Check-ins', trailing: '${d.checkins.length} in 14 days'),
            if (d.checkins.isEmpty) Text('No check-ins in the last 14 days.', style: TextStyle(color: context.sc.ink2)),
            for (final c in d.checkins) Padding(padding: const EdgeInsets.only(bottom: 8), child: CheckinCard(c)),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: context.cs.error),
                onPressed: _leave,
                icon: const Icon(Icons.link_off),
                label: Text('Stop seeing $_name\'s Steady'),
              ),
            ),
          ]);
        },
      );
}

String _n(num n) => n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(1);

/* ---------------- at the patient's own practice ---------------- */

/// On a patient's page at their own practice: who else sees their Steady, who is primary, and
/// what's waiting. Nothing when no other practice has asked. [own]: the patient's own clinician
/// (a colleague it's shared with only reads).
class HomeSharingCard extends StatefulWidget {
  final String patientId, name;
  final bool own;
  const HomeSharingCard({required this.patientId, required this.name, required this.own, super.key});
  @override
  State<HomeSharingCard> createState() => _HomeSharingCardState();
}

class _HomeSharingCardState extends State<HomeSharingCard> {
  // loaded quietly: nothing shows while it loads, or if it can't
  late Future<HomeLinks> _links = AppScope.api(context).patientLinks(widget.patientId);

  Future<void> _do(Future<HomeLinks> Function() fn, String done) => guarded(context, () async {
        final h = await fn();
        if (mounted) setState(() => _links = Future.value(h));
      }, done: done);

  Future<void> _askBack(HomeLinks h) async {
    final api = AppScope.api(context);
    final msg = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Ask for primary care back'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${h.primary} decides.', style: TextStyle(color: c.sc.ink2)),
          const SizedBox(height: 8),
          TextField(
            controller: msg,
            maxLength: 500,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'A message with it (optional)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Ask')),
        ],
      ),
    );
    final text = msg.text.trim();
    msg.dispose();
    if (go != true || !mounted) return;
    await _do(() => api.askPrimaryBack(widget.patientId, text), 'Asked');
  }

  Future<void> _answer(HomeLink l, bool yes) async {
    final api = AppScope.api(context);
    if (yes) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Hand primary care to ${l.who.name}?'),
          content: Text('From then on only ${l.who} sends things to ${widget.name} and sets their reminder. ${widget.name}\'s '
              'Steady stays here, and you keep seeing everything.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Hand over')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _do(() => api.answerPrimary(widget.patientId, l.id, yes), yes ? 'Primary care handed to ${l.who.name}' : 'You stay primary');
  }

  Future<void> _takeBack() async {
    final api = AppScope.api(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Take primary care back?'),
        content: const Text('Only when the other practice has left Steady\'s network, so nobody there can hand it back. '
            'It\'s in the access log.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Take it back')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _do(() => api.takePrimaryBack(widget.patientId), 'Primary care is back here');
  }

  /// The practice here agrees (or not) to move the patient's Steady to the practice that asked.
  Future<void> _answerMove(HomeMove m, bool yes) async {
    final api = AppScope.api(context);
    if (yes) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Move ${widget.name}\'s Steady to ${m.to}?'),
          content: Text('${widget.name} is asked on their phone next; nothing moves until they say yes. Once it has moved, '
              'you export what belongs in their clinical record and sign that you have, and then it\'s removed from this server.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Agree')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await guarded(context, () async {
      await api.answerMove(widget.patientId, yes);
      if (mounted) setState(() => _links = api.patientLinks(widget.patientId));
    }, done: yes ? '${widget.name} is asked now' : 'Their Steady stays here');
  }

  /// After the move: the clinician signs that the practice kept what it must, and the patient's
  /// Steady is removed from this server.
  Future<void> _release(HomeMove m) async {
    final api = AppScope.api(context);
    final nav = Navigator.of(context);
    final name = TextEditingController(text: api.myName);
    var agreed = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Sign and remove'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(m.release ?? '', style: c.tt.bodyMedium),
                const SizedBox(height: 10),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: agreed,
                  onChanged: (v) => set(() => agreed = v == true),
                  title: const Text('I confirm this, for the practice'),
                ),
                TextField(
                  controller: name,
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(labelText: 'Your full name', helperText: 'Your signature'),
                ),
                const SizedBox(height: 8),
                Text('${widget.name}\'s Steady is then removed from this server. The signed statement and the access log stay.',
                    style: c.tt.bodySmall?.copyWith(color: c.sc.ink2)),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: agreed && name.text.trim().length >= 3 ? () => Navigator.pop(c, true) : null,
              child: const Text('Sign and remove'),
            ),
          ],
        ),
      ),
    );
    final signed = name.text.trim();
    name.dispose();
    if (ok != true || !mounted) return;
    await guarded(context, () async {
      await api.releaseMove(widget.patientId, signed);
      nav.pop();
    }, done: 'Signed. ${widget.name}\'s Steady is removed from this server.');
  }

  Widget _move(HomeMove m, bool canDecide, TextStyle? small) {
    final said = switch (m.status) {
      'asked' => '${m.by} asks to move ${widget.name}\'s Steady to ${m.to}.',
      'agreed' => '${m.practiceBy ?? 'The practice'} agreed to move it to ${m.to}. Waiting for ${widget.name} to say yes on their phone.',
      'ready' => 'Both said yes: ${widget.name}\'s Steady moves to ${m.to} within a few minutes.',
      _ => '${widget.name}\'s Steady moved to ${m.to} ${relTime(m.copiedAt)}. Export what belongs in their clinical record, '
          'then sign to remove it from this server.',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Moving to ${m.to}', style: context.tt.titleSmall),
      const SizedBox(height: 4),
      Text(said),
      if (m.status == 'asked' && m.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${m.message}”', style: small)),
      if (m.status == 'asked' && canDecide)
        Wrap(spacing: 8, children: [
          TextButton(onPressed: () => _answerMove(m, true), child: const Text('Agree')),
          TextButton(onPressed: () => _answerMove(m, false), child: const Text('Not now')),
        ]),
      if (m.status == 'copied') ...[
        const SizedBox(height: 4),
        Wrap(spacing: 8, children: [
          TextButton(onPressed: () => exportPatientPdf(context, widget.patientId), child: const Text('PDF report')),
          TextButton(onPressed: () => exportExcel(context, patientId: widget.patientId), child: const Text('Excel')),
          TextButton(onPressed: () => exportHeidiPdf(context, widget.patientId), child: const Text('AI note-taking')),
          if (canDecide) FilledButton(onPressed: () => _release(m), child: const Text('Sign and remove')),
        ]),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final api = AppScope.api(context);
    return FutureBuilder<HomeLinks>(
      future: _links,
      builder: (context, snap) {
        final h = snap.data;
        if (h == null || (h.links.isEmpty && h.primaryHere && h.move == null)) return const SizedBox.shrink();
        final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
        final askedBack = h.links.any((l) => l.primary && l.askedBack);
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.hub_outlined),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Other practices', style: context.tt.titleSmall)),
                ]),
                const SizedBox(height: 4),
                if (h.move?.status != 'copied')
                Text('Registered here, at ${h.registeredAt}: ${widget.name}\'s Steady stays here. '
                    '${h.primaryHere ? 'Primary care is here.' : '${h.primary} is their primary clinician: only they send things and set the reminder.'}',
                    style: small),
                if (h.move != null) ...[
                  const Divider(height: 18),
                  // the patient's own clinician or a master clinician decides
                  _move(h.move!, widget.own || api.isMaster, small),
                ],
                for (final l in h.links) ...[
                  const Divider(height: 18),
                  Text(l.who.toString(), style: context.tt.bodyMedium),
                  Text(
                      switch (l.status) {
                        'asked' => 'Asked to see ${widget.name}\'s Steady ${relTime(l.askedAt)}. ${widget.name} decides on their phone.',
                        _ => 'Sees ${widget.name}\'s Steady, read only, since ${relTime(l.decidedAt)}${l.primary ? '. Primary clinician.' : '.'}',
                      },
                      style: small),
                  if (l.asksPrimary != null) ...[
                    const SizedBox(height: 4),
                    Text('Asks to take over primary care${l.asksPrimary!.isEmpty ? '.' : ': “${l.asksPrimary}”'}'),
                    if (widget.own && h.primaryHere)
                      Wrap(spacing: 8, children: [
                        TextButton(onPressed: () => _answer(l, true), child: const Text('Hand over')),
                        TextButton(onPressed: () => _answer(l, false), child: const Text('Stay primary')),
                      ]),
                  ],
                ],
                if (!h.primaryHere && widget.own) ...[
                  const SizedBox(height: 6),
                  askedBack
                      ? Text('You asked for primary care back. Waiting for ${h.primary.name}.', style: small)
                      : TextButton(onPressed: () => _askBack(h), child: const Text('Ask for primary care back')),
                ],
                if (!h.primaryHere && api.isMaster)
                  TextButton(onPressed: _takeBack, child: const Text('Take primary care back (their practice left)')),
              ]),
            ),
          ),
        );
      },
    );
  }
}
