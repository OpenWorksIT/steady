// SPDX-License-Identifier: AGPL-3.0-or-later
// The patient's say over who at other practices sees their Steady (docs/SHARING.md): a
// clinician elsewhere who asks is shown here, and sees nothing until the patient says yes. They
// can stop it at any time.
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/api.dart';
import '../../services/sharing.dart';
import '../theme.dart';
import '../widgets.dart';

Future<bool> _confirmYes(BuildContext context, String who, String registeredAt) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Let $who see your Steady?'),
        content: Text('They\'ll see your check-ins, what you answer and, if you share it, your watch data, as your clinician '
            'does, and can save a copy in your record at their practice. They can\'t change anything. $registeredAt keeps your '
            'Steady, every look is recorded, and you can stop it at any time in Settings, under Who can see your Steady.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, they may')),
        ],
      ),
    ) ==
    true;

/// On the home screen: each clinician elsewhere who asks to see the patient's Steady, to answer.
/// Nothing when nobody asks (or the practice can't be reached).
class SharingAsksCard extends StatefulWidget {
  const SharingAsksCard({super.key});
  @override
  State<SharingAsksCard> createState() => _SharingAsksCardState();
}

class _SharingAsksCardState extends State<SharingAsksCard> {
  MySharing? _s;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final s = await AppScope.api(context).mySharing();
      if (mounted) setState(() => _s = s);
    } catch (_) {/* offline: asked again next time */}
  }

  Future<void> _answer(String id, String who, String answer) async {
    final api = AppScope.api(context);
    if (answer == 'yes') {
      if (!await _confirmYes(context, who, _s?.registeredAt ?? 'Your practice')) return;
    }
    try {
      final s = await api.answerSharing(id, answer);
      if (!mounted) return;
      setState(() => _s = s);
      showSnack(context, answer == 'yes' ? '$who can now see your Steady.' : 'Done. $who won\'t see your Steady.');
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    }
  }

  Future<void> _answerMove(PatientMove m, bool yes) async {
    final api = AppScope.api(context);
    if (yes) {
      final from = _s?.registeredAt ?? 'Your practice';
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Move your Steady to ${m.to}?'),
          content: Text('Your check-ins, answers and watch data move to ${m.to}'
              '${m.clinician.isNotEmpty ? ', and ${m.clinician} becomes your clinician there' : ''}. '
              '$from keeps what it needs in your record there, then removes your Steady from its server. '
              'Next time you open Steady, you choose a password for it at ${m.to}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, move it')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await api.answerMyMove(m.id, yes);
      await _load();
      if (mounted) showSnack(context, yes ? 'Your Steady moves to ${m.to} in a few minutes.' : 'Done. Your Steady stays here.');
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final asks = _s?.asks ?? const [];
    final move = _s?.move;
    final moveCard = move == null || (move.status != 'asked' && move.status != 'moving')
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              color: context.sc.accentSoft,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(move.status == 'asked' ? 'Move your Steady to ${move.to}?' : 'Your Steady is moving to ${move.to}',
                      style: context.tt.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    move.status == 'asked'
                        ? '${move.clinician.isNotEmpty ? '${move.clinician} at ${move.to}' : move.to} asks, and your practice agreed. '
                            'Only if you say yes.${move.message.isNotEmpty ? ' “${move.message}”' : ''}'
                        : 'It takes a few minutes. Next time you open Steady, you carry on there.',
                    style: context.tt.bodyMedium?.copyWith(color: context.sc.ink2),
                  ),
                  if (move.status == 'asked') ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, children: [
                      FilledButton(onPressed: () => _answerMove(move, true), child: const Text('Yes')),
                      OutlinedButton(onPressed: () => _answerMove(move, false), child: const Text('No')),
                    ]),
                  ],
                ]),
              ),
            ),
          );
    if (asks.isEmpty && moveCard == null) return const SizedBox.shrink();
    return Column(children: [
      ?moveCard,
      for (final a in asks)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Card(
            color: context.sc.accentSoft,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${a.who.name} at ${a.who.practice} asks to see your Steady', style: context.tt.titleMedium),
                const SizedBox(height: 4),
                Text('Only if you say yes. They\'d see what your clinician sees, read only, and could save a copy in your record '
                    'at their practice. You can stop it at any time.',
                    style: context.tt.bodyMedium?.copyWith(color: context.sc.ink2)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, children: [
                  FilledButton(onPressed: () => _answer(a.id, a.who.name, 'yes'), child: const Text('Yes')),
                  OutlinedButton(onPressed: () => _answer(a.id, a.who.name, 'no'), child: const Text('No')),
                ]),
              ]),
            ),
          ),
        ),
    ]);
  }
}

/// Settings: who sees the patient's Steady at other practices, with a way to stop each.
/// Settings: "Who can see your Steady", only where the practice's server is in Steady's network
/// or someone elsewhere still asks or sees it. Loads quietly; nothing shows until it knows.
class SharingSettingsTile extends StatelessWidget {
  const SharingSettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<MySharing>(
      future: AppScope.api(context).mySharing(),
      builder: (context, snap) {
        if (snap.data?.worthShowing != true) return const SizedBox.shrink();
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.hub_outlined),
          title: const Text('Who can see your Steady'),
          subtitle: const Text('Clinicians at other practices, only if you say yes'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SharingScreen())),
        );
      },
    );
  }
}

class SharingScreen extends StatefulWidget {
  const SharingScreen({super.key});
  @override
  State<SharingScreen> createState() => _SharingScreenState();
}

class _SharingScreenState extends State<SharingScreen> {
  Key _key = UniqueKey();

  Future<void> _answer(String id, String who, String answer, String registeredAt) async {
    final api = AppScope.api(context);
    if (answer == 'yes') {
      if (!await _confirmYes(context, who, registeredAt)) return;
    } else if (answer == 'stop') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Stop $who seeing your Steady?'),
          content: const Text('They stop seeing it straight away. If they\'re your primary clinician, that goes back to your '
              'clinician at your own practice.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Stop it')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await api.answerSharing(id, answer);
      if (mounted) {
        showSnack(context, answer == 'yes' ? '$who can now see your Steady.' : 'Done. $who won\'t see your Steady.');
        setState(() => _key = UniqueKey());
      }
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = AppScope.api(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Who can see your Steady')),
      body: Loader<MySharing>(
        key: _key,
        load: api.mySharing,
        builder: (context, s, _) => ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 28), children: [
          Text('${s.registeredAt} keeps your Steady. ${s.primary} is your primary clinician: the one who sends you things '
              'and sets your reminder.',
              style: context.tt.bodyMedium),
          const SizedBox(height: 8),
          Text('A clinician at another practice can see it only if you say yes here, and you can stop that at any time. '
              'Every time they look, it\'s recorded at both practices.',
              style: context.tt.bodyMedium?.copyWith(color: context.sc.ink2)),
          const SizedBox(height: 16),
          if (s.asks.isNotEmpty) ...[
            const SectionHeader('Asking to see it'),
            for (final a in s.asks)
              Card(
                child: ListTile(
                  title: Text(a.who.name),
                  subtitle: Text('${a.who.practice} · asked ${relTime(a.at)}'),
                  trailing: Wrap(spacing: 4, children: [
                    TextButton(onPressed: () => _answer(a.id, a.who.name, 'no', s.registeredAt), child: const Text('No')),
                    FilledButton(onPressed: () => _answer(a.id, a.who.name, 'yes', s.registeredAt), child: const Text('Yes')),
                  ]),
                ),
              ),
            const SizedBox(height: 12),
          ],
          const SectionHeader('Clinicians at other practices who see it'),
          if (s.links.isEmpty) Text('Nobody at another practice.', style: TextStyle(color: context.sc.ink2)),
          for (final l in s.links)
            Card(
              child: ListTile(
                title: Text(l.who.name),
                subtitle: Text('${l.who.practice}${l.primary ? ' · your primary clinician' : ''} · since ${relTime(l.at)}'),
                trailing: TextButton(onPressed: () => _answer(l.id, l.who.name, 'stop', s.registeredAt), child: const Text('Stop')),
              ),
            ),
        ]),
      ),
    );
  }
}
