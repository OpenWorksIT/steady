// SPDX-License-Identifier: AGPL-3.0-or-later
// Medication reminders, the patient's side (docs/MEDICATION.md): today's times, as their
// clinician wrote them, and (if their clinician asked) whether they took it.
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/api.dart';
import '../../services/meds.dart';
import '../theme.dart';
import '../widgets.dart';

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// On the home screen: "Your medication today", or nothing when there's none.
class MedicationTodayCard extends StatefulWidget {
  const MedicationTodayCard({super.key});
  @override
  State<MedicationTodayCard> createState() => _MedicationTodayCardState();
}

class _MedicationTodayCardState extends State<MedicationTodayCard> {
  MedDay? _day;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final d = await AppScope.api(context).myMedications();
      if (mounted) setState(() => _day = d);
    } catch (_) {
      // quietly: the card just isn't shown (an older server, or offline)
    }
  }

  Future<void> _answer(MedTime t, bool taken) async {
    try {
      final d = await AppScope.api(context).answerMedication(t, taken);
      if (mounted) setState(() => _day = d);
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    }
  }

  void _all() {
    final d = _day!;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 28), shrinkWrap: true, children: [
        Text('Your medication reminders', style: c.tt.titleLarge),
        const SizedBox(height: 8),
        for (final m in d.medicines)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text([m.name, if (m.dose.isNotEmpty) m.dose].join(' · '), style: c.tt.titleMedium),
              if (m.instructions.isNotEmpty) Text(m.instructions),
              Text('Reminded ${m.words}', style: c.tt.bodySmall?.copyWith(color: c.sc.ink2)),
            ]),
          ),
        Text(_label, style: c.tt.bodySmall?.copyWith(color: c.sc.ink2)),
      ]),
    );
  }

  static const _label = 'Take your medicine as prescribed. If anything here is different from the label on your medicine, '
      'follow the label and ask your pharmacist or doctor.';

  Widget _status(MedTime t) {
    final small = context.tt.bodySmall;
    if (t.canAnswer && (t.status == 'due' || t.status == 'later')) {
      return Wrap(spacing: 6, children: [
        FilledButton(onPressed: () => _answer(t, true), child: const Text('Taken')),
        OutlinedButton(onPressed: () => _answer(t, false), child: const Text('Not taken')),
      ]);
    }
    return switch (t.status) {
      'taken' => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.check_circle, size: 18, color: context.sc.calm),
          const SizedBox(width: 4),
          Text('Taken', style: small),
          if (t.canAnswer) TextButton(onPressed: () => _answer(t, false), child: const Text('Undo')),
        ]),
      'not-taken' => Row(mainAxisSize: MainAxisSize.min, children: [
          Text('Not taken', style: small?.copyWith(color: context.sc.ink2)),
          if (t.canAnswer) TextButton(onPressed: () => _answer(t, true), child: const Text('I took it')),
        ]),
      'missed' => Text('No answer', style: small?.copyWith(color: context.sc.ink3)),
      'reminded' => Icon(Icons.notifications_none, size: 18, color: context.sc.ink3),
      _ => Text(_hm(t.at), style: small?.copyWith(color: context.sc.ink2)),
    };
  }

  @override
  Widget build(BuildContext context) {
    final d = _day;
    if (d == null || d.items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('Your medication today', style: context.tt.titleMedium)),
              TextButton(onPressed: _all, child: const Text('All')),
            ]),
            for (final t in d.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 52, child: Text(_hm(t.at), style: context.tt.titleSmall)),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text([t.name, if (t.dose.isNotEmpty) t.dose].join(' · '), style: context.tt.bodyLarge),
                      if (t.instructions.isNotEmpty) Text(t.instructions, style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                      if (t.confirm) Padding(padding: const EdgeInsets.only(top: 4), child: _status(t)),
                    ]),
                  ),
                  if (!t.confirm) _status(t),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}
