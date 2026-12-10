// SPDX-License-Identifier: AGPL-3.0-or-later
// Medication reminders, the clinician's side (docs/MEDICATION.md): write the medicine, dose and
// instructions as on the prescription, choose the times, and whether the patient confirms each
// time that they took it.
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../schedule.dart';
import '../../services/api.dart';
import '../../services/meds.dart';
import '../theme.dart';
import '../widgets.dart';
import 'clinician_shell.dart';
import 'schedule_editor.dart';

/// Add a medication reminder, or change or stop one ([existing]).
class MedicationScreen extends StatefulWidget {
  final String patientId, patientName;
  final Medication? existing;
  const MedicationScreen({required this.patientId, required this.patientName, this.existing, super.key});
  @override
  State<MedicationScreen> createState() => _MedicationScreenState();
}

class _MedicationScreenState extends State<MedicationScreen> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _dose = TextEditingController(text: widget.existing?.dose ?? '');
  late final _how = TextEditingController(text: widget.existing?.instructions ?? '');
  late Schedule _schedule = widget.existing?.schedule ?? Schedule.preset('daily', '08:00', _today());
  late String _repeat = _schedule.repeatName;
  late bool _confirm = widget.existing?.confirm ?? false;
  String? _error;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  @override
  void dispose() {
    _name.dispose();
    _dose.dispose();
    _how.dispose();
    super.dispose();
  }

  String get _first => widget.patientName.split(' ').first;

  Future<void> _save() async {
    final api = AppScope.api(context);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _error = null);
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name the medicine.');
      return;
    }
    final problem = _schedule.problem;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    try {
      final e = widget.existing;
      if (e == null) {
        await api.addMedication(widget.patientId, name: _name.text.trim(), dose: _dose.text.trim(), instructions: _how.text.trim(), schedule: _schedule, confirm: _confirm);
      } else {
        await api.updateMedication(widget.patientId, e.id, name: _name.text.trim(), dose: _dose.text.trim(), instructions: _how.text.trim(), schedule: _schedule, confirm: _confirm);
      }
      messenger.showSnackBar(SnackBar(content: Text('$_first is reminded ${_schedule.describe()}.')));
      nav.pop(true);
    } catch (err) {
      if (mounted) setState(() => _error = errorText(err));
    }
  }

  Future<void> _stop() async {
    final e = widget.existing!;
    final nav = Navigator.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Stop reminding $_first about ${e.name}?'),
        content: const Text('No more reminders from now. What was reminded and answered stays on their record.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Stop')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guarded(context, () async {
      await AppScope.api(context).stopMedication(widget.patientId, e.id);
      nav.pop(true);
    }, done: 'Stopped');
  }

  @override
  Widget build(BuildContext context) {
    final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
    return Scaffold(
      appBar: AppBar(title: Text(widget.existing == null ? 'Medication reminder for $_first' : widget.existing!.name)),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 28), children: [
        Text('$_first sees exactly what you write here, at each time. Write it as on the prescription.', style: small),
        const SizedBox(height: 12),
        TextField(
          controller: _name,
          maxLength: 120,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Medicine', hintText: 'e.g. Epilim CR'),
        ),
        TextField(
          controller: _dose,
          maxLength: 120,
          decoration: const InputDecoration(labelText: 'Dose', hintText: 'e.g. 500 mg, 1 tablet'),
        ),
        TextField(
          controller: _how,
          maxLength: 500,
          maxLines: 3,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Instructions (optional)', hintText: 'e.g. With breakfast. Swallow whole.'),
        ),
        const SectionHeader('When'),
        ScheduleEditor(
          repeat: _repeat,
          schedule: _schedule,
          timeRequired: true,
          onChanged: (r, s) => setState(() {
            _repeat = r;
            if (s != null) _schedule = s;
          }),
        ),
        Text('Each time gets its own reminder. For one tablet in the morning with food and another at night, add both times, '
            'or a separate reminder for each medicine.', style: small),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _confirm,
          onChanged: (v) => setState(() => _confirm = v),
          title: const Text('Ask them to confirm they took it'),
          subtitle: Text('Each time, $_first says whether they took it, and it\'s recorded for you.', style: small),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: context.cs.error)),
        ],
        const SizedBox(height: 12),
        BusyButton(label: widget.existing == null ? 'Start the reminders' : 'Save', onPressed: _save),
        if (widget.existing != null) ...[
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _stop, child: const Text('Stop these reminders')),
        ],
      ]),
    );
  }
}

/// On the patient's page: the medicines they're reminded about, and how often they took them.
class MedicationsCard extends StatefulWidget {
  final String patientId, patientName;

  /// Their own clinician (adds and changes); a colleague it's shared with only reads.
  final bool own;
  const MedicationsCard({required this.patientId, required this.patientName, required this.own, super.key});
  @override
  State<MedicationsCard> createState() => _MedicationsCardState();
}

class _MedicationsCardState extends State<MedicationsCard> {
  late Future<List<Medication>> _meds = AppScope.api(context).medications(widget.patientId);

  Future<void> _open(Medication? m) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => MedicationScreen(patientId: widget.patientId, patientName: widget.patientName, existing: m)),
    );
    if (changed == true && mounted) setState(() => _meds = AppScope.api(context).medications(widget.patientId));
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Medication>>(
      future: _meds,
      builder: (context, snap) {
        final list = snap.data ?? const <Medication>[];
        if (list.isEmpty) return const SizedBox.shrink();
        final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader('Medication reminders'),
          for (final m in list)
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.own && m.active ? () => _open(m) : null,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text([m.name, if (m.dose.isNotEmpty) m.dose].join(' · '),
                        style: context.tt.titleMedium?.copyWith(color: m.active ? null : context.sc.ink3)),
                    if (m.instructions.isNotEmpty) Text(m.instructions, style: context.tt.bodyMedium),
                    Text(m.active ? 'Reminded ${m.words}' : 'Stopped ${relTime(m.stoppedAt)}${m.stoppedBy == null ? '' : ' by ${m.stoppedBy}'}', style: small),
                    if (m.active && m.confirm)
                      Text(m.adherenceLine,
                          style: small?.copyWith(color: m.notTaken + m.noAnswer > 0 ? context.sc.warn : context.sc.ink2)),
                    if (m.byName.isNotEmpty) Text('Set by ${m.byName}', style: small),
                  ]),
                ),
              ),
            ),
          if (widget.own)
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => _open(null), child: const Text('Add another'))),
          const SizedBox(height: 8),
        ]);
      },
    );
  }
}
