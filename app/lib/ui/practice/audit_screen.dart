// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Settings > Practice > Audit report (master clinician and practice admin): who opened or changed
// what, for a patient's access request (POPIA section 23) or a review. Reading it is logged too.
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/api.dart';
import '../../services/sharing.dart';
import '../clinician/server_health.dart';
import '../theme.dart';
import '../widgets.dart';

const _actions = {
  'patients.overview': 'Opened the patient list',
  'patient.summary': 'Opened a patient',
  'patient.biometrics': 'Looked at watch data',
  'patient.radr': 'Looked at RADR',
  'patient.radr.explain': 'Looked at how RADR was worked out',
  'patient.radr.review': 'Marked RADR as reviewed',
  'patient.notes': 'Read notes',
  'patient.note.add': 'Added a note',
  'patient.export': 'Exported a patient',
  'patients.export': 'Exported all patients',
  'patient.flag.review': 'Marked a flag as reviewed',
  'patient.export.heidi': 'Exported a patient for AI note-taking',
  'account.self-lock': 'Locked their own account',
  'account.device.linked': 'Linked a device',
  'account.device.removed': 'Removed a device',
  'auth.device.code-sent': 'Asked for a device code',
  'account.password-changed': 'Changed their password',
  'patient.share': 'Shared a patient',
  'patient.unshare': 'Stopped sharing a patient',
  'patient.reassign': 'Moved a patient',
  'patient.join': 'Joined with an invite',
  'patient.remind-watch': 'Reminded to reconnect the watch',
  'account.reset-password': 'Reset a password',
  'account.stop': 'Stopped an account',
  'account.restore': 'Restored an account',
  'account.create': 'Added a staff account',
  'audit.read': 'Read the audit report',
  'people.list': 'Opened the practice\'s people',
  'operator-agreement.sign': 'Signed the operator agreement',
  'account.community-sign-in': 'Signed in to the community forum',
  'practice.community': 'Changed who is in the community',
  'fleet.community.on': 'OpenWorks switched the community on',
  'fleet.community.off': 'OpenWorks switched the community off',
  'fleet.account.reset-password': 'OpenWorks reset a password (fleet view)',
  'account.email-changed': 'Changed their email address',
  'account.email-code-sent': 'Asked for a code to change their email',
  'account.email-change.failed': 'Tried to change their email (wrong password)',
  // between practices (1.4; docs/SHARING.md): "peer." is a clinician at another practice, through
  // their server; "linked." is a clinician here, about a patient at another practice
  'peer.search': 'Another practice searched by ID number',
  'peer.refused': 'Another practice\'s search was refused',
  'peer.overview': 'Another practice opened its list',
  'peer.patient.summary': 'Another practice opened a patient',
  'peer.patient.activity': 'Another practice read what was sent and answered',
  'peer.patient.biometrics': 'Another practice looked at watch data',
  'peer.patient.radr': 'Another practice looked at RADR',
  'peer.patient.radr-explain': 'Another practice looked at how RADR was worked out',
  'peer.patient.export': 'Another practice exported a patient',
  'peer.patient.export.heidi': 'Another practice exported a patient for AI note-taking',
  'peer.assignment.create': 'Another practice sent something',
  'peer.assignment.cancel': 'Another practice cancelled something sent',
  'peer.primary.asked': 'Another practice asked for primary care',
  'peer.primary.kept': 'Primary care stayed with another practice',
  'peer.link.left': 'Another practice stopped seeing a patient',
  'link.granted': 'A patient let another practice see their Steady',
  'link.declined': 'A patient said no to another practice',
  'link.withdrawn': 'A patient stopped another practice seeing their Steady',
  'patient.primary': 'Primary care changed',
  'patient.primary.kept': 'Kept primary care here',
  'patient.primary.asked-back': 'Asked for primary care back',
  'linked.search': 'Searched another practice by ID number',
  'linked.overview': 'Opened patients at other practices',
  'linked.patient.summary': 'Opened a patient at another practice',
  'linked.patient.export': 'Exported a patient at another practice',
  // moving a patient's Steady (1.5)
  'peer.move.asked': 'Another practice asked to move a patient\'s Steady there',
  'patient.move.agreed': 'Agreed to move a patient\'s Steady to another practice',
  'patient.move.declined': 'Said no to moving a patient\'s Steady',
  'move.patient-yes': 'A patient said yes to moving their Steady',
  'move.patient-no': 'A patient said no to moving their Steady',
  'peer.move.export': 'Another practice copied a patient\'s Steady (moving)',
  'peer.move.copied': 'A patient\'s Steady moved to another practice',
  'patient.move.released': 'Signed and removed a moved patient\'s Steady',
  'linked.move-request': 'Asked to move a patient\'s Steady here',
  'linked.move.copied': 'A patient\'s Steady was copied here from another practice',
  'linked.move.done': 'A patient\'s Steady moved here',
  'patient.move.signed-in': 'A patient opened their moved Steady here',
  // times of day and medication reminders (1.5)
  'assignment.schedule': 'Changed when something reaches a patient',
  'medication.create': 'Set a medication reminder',
  'medication.update': 'Changed a medication reminder',
  'medication.stop': 'Stopped a medication reminder',
  'medication.taken': 'A patient said they took their medicine',
  'medication.not-taken': 'A patient said they didn\'t take their medicine',
};

String _describe(String action) {
  if (_actions[action] != null) return _actions[action]!;
  if (action.startsWith('list.') || action.startsWith('view.')) return 'Read ${action.split('.').last}';
  if (action.startsWith('patient.care')) return 'Changed a patient\'s care settings';
  if (action.startsWith('patient.radr.')) return 'Changed RADR measures';
  if (action.startsWith('linked.patient.')) return 'Looked at a patient at another practice';
  if (action.startsWith('linked.')) return 'Did something for a patient at another practice';
  return action;
}

String _two(int n) => n.toString().padLeft(2, '0');
String _hm(DateTime? t) => t == null ? '' : '${_two(t.hour)}:${_two(t.minute)}';
String _dayKey(DateTime? t) => t == null ? '' : '${t.year}-${t.month}-${t.day}';

String _dayLabel(DateTime? t) {
  if (t == null) return 'Unknown day';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  if (day == today) return 'Today';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
  const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  return '${days[t.weekday - 1]} ${t.day} ${months[t.month - 1]}${t.year == now.year ? '' : ' ${t.year}'}';
}

/// Rows next to each other in time, with the same person doing the same thing on the same day:
/// one line in the report, which opens to show each of them.
class _Entry {
  final List<AuditRow> rows;
  _Entry(AuditRow first) : rows = [first];
  AuditRow get first => rows.first;
  bool takes(AuditRow r) => r.actor == first.actor && r.action == first.action && _dayKey(r.at) == _dayKey(first.at);

  /// Everyone it was about, newest first, once each.
  List<String> get patients {
    final out = <String>[];
    for (final r in rows) {
      for (final p in [if (r.patient.isNotEmpty) r.patient, ...r.patients]) {
        if (!out.contains(p)) out.add(p);
      }
    }
    return out;
  }
}

List<_Entry> _group(List<AuditRow> rows) {
  final out = <_Entry>[];
  for (final r in rows) {
    if (out.isNotEmpty && out.last.takes(r)) {
      out.last.rows.add(r);
    } else {
      out.add(_Entry(r));
    }
  }
  return out;
}

class AuditScreen extends StatefulWidget {
  const AuditScreen({super.key});
  @override
  State<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<AuditScreen> {
  int _days = 7;
  String _query = '';
  Key _key = UniqueKey();

  bool _matches(AuditRow r, String q) =>
      q.isEmpty ||
      r.actor.toLowerCase().contains(q) ||
      r.patient.toLowerCase().contains(q) ||
      _describe(r.action).toLowerCase().contains(q) ||
      r.patients.any((p) => p.toLowerCase().contains(q));

  Widget _entry(BuildContext context, _Entry e) {
    final small = context.tt.bodySmall?.copyWith(color: context.sc.ink2);
    final names = e.patients;
    final n = e.rows.length;
    final title = '${e.first.actor} · ${_describe(e.first.action)}${n > 1 ? ' ($n times)' : ''}';
    final ips = {for (final r in e.rows) if (r.ip.isNotEmpty) r.ip};
    final sub = [
      n == 1 ? _hm(e.first.at) : '${_hm(e.rows.last.at)} to ${_hm(e.first.at)}',
      if (names.isNotEmpty) '${names.take(3).join(', ')}${names.length > 3 ? ' and ${names.length - 3} more' : ''}',
      if (n == 1 && e.first.others > 0) 'with ${e.first.others} other patient${e.first.others == 1 ? '' : 's'}',
      if (ips.length == 1) 'from ${ips.first}',
    ].join(' · ');
    final opens = n > 1 || names.length > 3;
    if (!opens) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: context.tt.titleSmall),
            Text(sub, style: small),
          ]),
        ),
      );
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(title, style: context.tt.titleSmall),
        subtitle: Text(sub, style: small),
        children: [
          for (final r in e.rows) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                  [
                    _hm(r.at),
                    if (r.patient.isNotEmpty) r.patient,
                    if (r.patients.isNotEmpty) '${r.patients.length + r.others} patients',
                    if (r.ip.isNotEmpty) 'from ${r.ip}',
                  ].join(' · '),
                  style: context.tt.bodyMedium),
            ),
            if (r.patients.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 2),
                child: Text(
                    r.others > 0
                        ? '${r.patients.join(', ')}, and ${r.others} other patient${r.others == 1 ? '' : 's'}'
                        : r.patients.join(', '),
                    style: small),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = AppScope.api(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Audit report'), actions: [
        // what the practice signed before a moved patient's Steady was removed (1.5)
        IconButton(
          tooltip: 'Patients moved to other practices',
          icon: const Icon(Icons.swap_horiz),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MovedAwayScreen())),
        ),
      ]),
      body: Loader<({List<AuditRow> rows, bool truncated})>(
        key: _key,
        load: () => api.audit(days: _days),
        builder: (context, d, _) {
          final q = _query.toLowerCase();
          final entries = _group(d.rows.where((r) => _matches(r, q)).toList());
          final list = <Widget>[];
          var day = '';
          for (final e in entries) {
            final k = _dayKey(e.first.at);
            if (k != day) {
              day = k;
              list.add(Padding(
                padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
                child: Text(_dayLabel(e.first.at), style: context.tt.titleSmall?.copyWith(color: context.sc.ink2)),
              ));
            }
            list.add(Padding(padding: const EdgeInsets.only(bottom: 6), child: _entry(context, e)));
          }
          return ListView(padding: const EdgeInsets.fromLTRB(16, 10, 16, 28), children: [
            Text('Who opened or changed what, for a patient\'s request to see who accessed their information, or a review. '
                'Repeats and lists of patients are folded into one line: tap it to see each. Reading this report is logged too.',
                style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
            const SizedBox(height: 10),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 1, label: Text('Day')),
                ButtonSegment(value: 7, label: Text('Week')),
                ButtonSegment(value: 30, label: Text('Month')),
                ButtonSegment(value: 365, label: Text('Year')),
              ],
              selected: {_days},
              onSelectionChanged: (v) => setState(() {
                _days = v.first;
                _key = UniqueKey();
              }),
            ),
            const SizedBox(height: 8),
            TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Find a person, patient or action'),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            if (d.truncated) Text('Showing the newest 5000. Choose a shorter period to see everything.', style: TextStyle(color: context.sc.warn)),
            if (entries.isEmpty) Text('Nothing in this period.', style: TextStyle(color: context.sc.ink2)),
            ...list,
          ]);
        },
      ),
    );
  }
}

/// Settings > Server health, for the practice admin (who sees it but doesn't start updates).
class ServerHealthScreen extends StatelessWidget {
  const ServerHealthScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Server health')),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 10, 16, 28), children: [
          const ServerHealthCard(),
          const SizedBox(height: 8),
          Text('Updates are installed by OpenWorks IT or the master clinician.', style: TextStyle(color: context.sc.ink3)),
        ]),
      );
}

/// The signed statements of patients whose Steady moved to another practice: who asked, who
/// agreed, and who signed that the practice kept what it must before it was removed here.
class MovedAwayScreen extends StatelessWidget {
  const MovedAwayScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final api = AppScope.api(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Moved to other practices')),
      body: Loader<List<ReleasedMove>>(
        load: api.releasedMoves,
        builder: (context, list, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 10, 16, 28), children: [
          if (list.isEmpty) Text('No patient\'s Steady has moved away from this practice.', style: TextStyle(color: context.sc.ink2)),
          for (final m in list)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${m.patient} to ${m.to}', style: context.tt.titleSmall),
                  const SizedBox(height: 4),
                  Text('Asked by ${m.askedBy}; agreed by ${m.agreedBy}. Signed by ${m.signedBy}${m.at == null ? '' : ', ${relTime(m.at)}'}.',
                      style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                  const SizedBox(height: 6),
                  Text('“${m.statement}”', style: context.tt.bodySmall),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}
