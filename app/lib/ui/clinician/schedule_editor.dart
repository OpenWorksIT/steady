// SPDX-License-Identifier: AGPL-3.0-or-later
// How often, and when: the presets, a time of day, or a custom schedule (lib/schedule.dart).
import 'package:flutter/material.dart';

import '../../schedule.dart';
import '../theme.dart';

const _presetLabels = [
  ('once', 'Once'),
  ('daily', 'Daily'),
  ('weekly', 'Weekly'),
  ('fortnightly', 'Fortnightly'),
  ('monthly', 'Monthly'),
  ('quarterly', 'Quarterly'),
];

DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

Future<String?> _pickTime(BuildContext context, String? current) async {
  final parts = (current ?? '08:00').split(':');
  final t = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: int.tryParse(parts.first) ?? 8, minute: int.tryParse(parts.last) ?? 0),
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: child!),
  );
  return t == null ? null : Schedule.hm(t.hour, t.minute);
}

/// The repeat presets with a time of day, and "Custom…" for anything else. [schedule] null means
/// no time set: it reaches them as soon as it's sent (and a preset repeats as before). With
/// [timeRequired] (medication) there's always a time.
class ScheduleEditor extends StatelessWidget {
  final String repeat;
  final Schedule? schedule;
  final bool timeRequired, allowOnce;
  final void Function(String repeat, Schedule? schedule) onChanged;
  const ScheduleEditor({
    required this.repeat,
    required this.schedule,
    required this.onChanged,
    this.timeRequired = false,
    this.allowOnce = true,
    super.key,
  });

  Future<void> _custom(BuildContext context) async {
    final start = schedule ?? Schedule.preset(repeat == 'custom' || repeat == 'once' ? 'daily' : repeat, '08:00', _today());
    final s = await showDialog<Schedule>(context: context, builder: (_) => CustomScheduleDialog(initial: start.unit == 'once' ? start.copyWith(unit: 'day') : start));
    if (s != null) onChanged(s.repeatName, s);
  }

  Future<void> _time(BuildContext context) async {
    final at = await _pickTime(context, schedule?.times.first);
    if (at == null) return;
    final base = repeat == 'custom' ? 'daily' : repeat;
    onChanged(base, Schedule.preset(base, at, _today()));
  }

  @override
  Widget build(BuildContext context) {
    final custom = schedule != null && schedule!.repeatName == 'custom';
    final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final r in _presetLabels)
          if (allowOnce || r.$1 != 'once')
            ChoiceChip(
              label: Text(r.$2),
              selected: !custom && repeat == r.$1,
              onSelected: (_) => onChanged(r.$1, schedule == null ? null : Schedule.preset(r.$1, schedule!.times.first, _today())),
            ),
        ChoiceChip(label: const Text('Custom…'), selected: custom, onSelected: (_) => _custom(context)),
      ]),
      const SizedBox(height: 8),
      if (custom)
        Row(children: [
          Expanded(child: Text('Custom: ${schedule!.describe()}', style: context.tt.bodyMedium)),
          TextButton(onPressed: () => _custom(context), child: const Text('Change')),
        ])
      else
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          Text('At', style: context.tt.bodyMedium),
          if (schedule == null)
            ActionChip(avatar: const Icon(Icons.schedule, size: 18), label: const Text('Choose a time'), onPressed: () => _time(context))
          else
            InputChip(
              avatar: const Icon(Icons.schedule, size: 18),
              label: Text(schedule!.times.first),
              onPressed: () => _time(context),
              onDeleted: timeRequired ? null : () => onChanged(repeat, null),
            ),
        ]),
      const SizedBox(height: 4),
      Text(
        schedule != null
            ? 'Reaches them ${schedule!.describe()}, their time.'
            : repeat == 'once'
                ? 'Reaches them as soon as you send it.'
                : 'Reaches them as soon as you send it, then again from the start of each ${_period(repeat)} after they answer.',
        style: small,
      ),
    ]);
  }

  static String _period(String r) => switch (r) {
        'daily' => 'day',
        'weekly' => 'week',
        'fortnightly' => 'second week',
        'monthly' => 'month',
        _ => 'third month',
      };
}

/// Every N days, weeks or months, on chosen weekdays, at one or more times, from a first day to
/// an optional last.
class CustomScheduleDialog extends StatefulWidget {
  final Schedule initial;
  const CustomScheduleDialog({required this.initial, super.key});
  @override
  State<CustomScheduleDialog> createState() => _CustomScheduleDialogState();
}

class _CustomScheduleDialogState extends State<CustomScheduleDialog> {
  late Schedule _s = widget.initial;
  late final _every = TextEditingController(text: '${widget.initial.every}');
  String? _error;

  @override
  void dispose() {
    _every.dispose();
    super.dispose();
  }

  void _set(Schedule s) => setState(() {
        _s = s;
        _error = null;
      });

  Future<void> _addTime() async {
    final at = await _pickTime(context, _s.times.isEmpty ? null : _s.times.last);
    if (at == null || _s.times.contains(at)) return;
    _set(_s.copyWith(times: [..._s.times, at]..sort()));
  }

  Future<void> _day(bool first) async {
    final current = Schedule.parseDay(first ? _s.start : (_s.end.isEmpty ? _s.start : _s.end)) ?? _today();
    final d = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: _today().subtract(const Duration(days: 1)),
      lastDate: _today().add(const Duration(days: 3 * 366)),
    );
    if (d == null) return;
    if (first) {
      final days = _s.unit == 'week' && _s.days.length == 1 && _s.days.first == Schedule.parseDay(_s.start)?.weekday ? [d.weekday] : _s.days;
      _set(_s.copyWith(start: Schedule.ymd(d), days: days));
    } else {
      _set(_s.copyWith(end: Schedule.ymd(d)));
    }
  }

  void _save() {
    final n = int.tryParse(_every.text.trim()) ?? 0;
    final s = _s.copyWith(every: n, days: _s.unit == 'week' ? _s.days : const []);
    final p = s.problem;
    if (p != null) return setState(() => _error = p);
    Navigator.pop(context, s);
  }

  @override
  Widget build(BuildContext context) {
    const units = [('day', 'days'), ('week', 'weeks'), ('month', 'months')];
    return AlertDialog(
      title: const Text('Custom schedule'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Text('Every'),
              const SizedBox(width: 10),
              SizedBox(
                width: 64,
                child: TextField(controller: _every, keyboardType: TextInputType.number, textAlign: TextAlign.center),
              ),
              const SizedBox(width: 10),
              DropdownButton<String>(
                value: _s.unit == 'once' ? 'day' : _s.unit,
                items: [for (final u in units) DropdownMenuItem(value: u.$1, child: Text(u.$2))],
                onChanged: (u) => _set(_s.copyWith(unit: u, days: u == 'week' && _s.days.isEmpty ? [Schedule.parseDay(_s.start)?.weekday ?? 1] : _s.days)),
              ),
            ]),
            if (_s.unit == 'week') ...[
              const SizedBox(height: 10),
              Text('On', style: context.tt.bodyMedium),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (var d = 1; d <= 7; d++)
                  FilterChip(
                    label: Text(Schedule.weekdays[d - 1].substring(0, 3)),
                    selected: _s.days.contains(d),
                    onSelected: (on) => _set(_s.copyWith(days: on ? ([..._s.days, d]..sort()) : _s.days.where((x) => x != d).toList())),
                  ),
              ]),
            ],
            const SizedBox(height: 12),
            Text('At', style: context.tt.bodyMedium),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final t in _s.times) InputChip(label: Text(t), onDeleted: () => _set(_s.copyWith(times: _s.times.where((x) => x != t).toList()))),
              ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('Add a time'), onPressed: _addTime),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: Text('Starts ${_s.start}')),
              TextButton(onPressed: () => _day(true), child: const Text('Change')),
            ]),
            Row(children: [
              Expanded(child: Text(_s.end.isEmpty ? 'No last day' : 'Last day ${_s.end}')),
              if (_s.end.isNotEmpty) TextButton(onPressed: () => _set(_s.copyWith(end: '')), child: const Text('Remove')),
              TextButton(onPressed: () => _day(false), child: Text(_s.end.isEmpty ? 'Set one' : 'Change')),
            ]),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: context.cs.error)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Use this')),
      ],
    );
  }
}
