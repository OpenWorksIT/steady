// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models.dart';
import '../../schedule.dart';
import '../theme.dart';
import '../widgets.dart';
import 'medication_screen.dart';
import 'schedule_editor.dart';

class AssignScreen extends StatefulWidget {
  final String patientId, patientName;
  const AssignScreen({required this.patientId, required this.patientName, super.key});
  @override
  State<AssignScreen> createState() => _AssignScreenState();
}

class _AssignScreenState extends State<AssignScreen> {
  String? _picked;
  String _repeat = 'once';

  /// A time of day or a custom frequency; null: as soon as it's sent.
  Schedule? _schedule;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send(List<Instrument> all) async {
    final api = AppScope.api(context);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final inst = all.firstWhere((i) => i.id == _picked);
    await api.assign(patientId: widget.patientId, instrumentId: inst.id, note: _note.text.trim(), repeat: _repeat, schedule: _schedule);
    final first = widget.patientName.split(' ').first;
    messenger.showSnackBar(SnackBar(
        content: Text(_schedule == null ? '${inst.name} sent. $first will see it now.' : '${inst.name} sent. It reaches $first ${_schedule!.describe()}.')));
    nav.pop(true);
  }

  Future<void> _medication() async {
    final nav = Navigator.of(context);
    final done = await nav.push<bool>(
        MaterialPageRoute(builder: (_) => MedicationScreen(patientId: widget.patientId, patientName: widget.patientName)));
    if (done == true) nav.pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Send to ${widget.patientName.split(' ').first}')),
      body: Loader<List<Instrument>>(
        load: AppScope.api(context).instruments,
        builder: (context, all, _) {
          final sendable = all.where((i) => i.sendable).toList();
          final q = sendable.where((i) => i.isQuestionnaire).toList();
          final ex = sendable.where((i) => !i.isQuestionnaire).toList();
          final waiting = all.where((i) => i.licenceStatus == 'review').length;
          Widget option(Instrument i) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: _picked == i.id ? context.cs.primary : Colors.transparent, width: 2),
                  ),
                  child: InkWell(
                    onTap: () => setState(() => _picked = i.id),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(children: [
                        Glyph(iconFor(i), calm: !i.isQuestionnaire),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(i.name, style: context.tt.titleMedium),
                            if (i.summary.isNotEmpty) Text(i.summary, style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                          ]),
                        ),
                        if (_picked == i.id) Icon(Icons.check_circle, color: context.cs.primary),
                      ]),
                    ),
                  ),
                ),
              );
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: [
              const SectionHeader('Questionnaires'),
              for (final i in q) option(i),
              if (waiting > 0)
                Text('$waiting more in your library need a licence check before you can send them.',
                    style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
              const SectionHeader('Exercises'),
              for (final i in ex) option(i),
              const SectionHeader('Medication'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _medication,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      const Glyph(Icons.medication_outlined, calm: true),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Medication reminder', style: context.tt.titleMedium),
                          Text('Remind them to take a medicine, with your dose and instructions, at the times you choose.',
                              style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                        ]),
                      ),
                      Icon(Icons.chevron_right, color: context.sc.ink3),
                    ]),
                  ),
                ),
              ),
              const SectionHeader('How often, and when'),
              // the cadences of Kempie's measurement paper: weekly check-ins, a monthly AWARE,
              // a quarterly AUDIT; from 1.5 at a time of day, or on a custom schedule
              ScheduleEditor(
                repeat: _repeat,
                schedule: _schedule,
                onChanged: (r, s) => setState(() {
                  _repeat = r;
                  _schedule = s;
                }),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _note,
                maxLength: 280,
                decoration: const InputDecoration(labelText: 'Note for the patient (optional)', hintText: 'e.g. before Thursday\'s session'),
              ),
              const SizedBox(height: 8),
              BusyButton(
                label: _picked == null ? 'Choose something to send' : 'Send ${all.firstWhere((i) => i.id == _picked).name}',
                onPressed: _picked == null ? null : () => _send(all),
              ),
            ],
          );
        },
      ),
    );
  }
}
