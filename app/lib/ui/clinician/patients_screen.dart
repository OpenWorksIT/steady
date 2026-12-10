// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../export/export_actions.dart';
import '../../models.dart';
import '../../services/api.dart';
import '../../services/sharing.dart';
import '../settings_screen.dart';
import '../theme.dart';
import '../widgets.dart';
import 'clinician_shell.dart';
import 'invite_dialog.dart';
import 'linked_patients.dart';
import 'patient_detail_screen.dart';
import 'radr_explain.dart';
import '../brand.dart';

/// The list: this practice's patients, and patients at other practices this clinician sees.
class _Lists {
  final List<PatientSummary> own;
  final List<LinkedPatient> linked;
  final bool network;
  _Lists(this.own, this.linked, this.network);
}

class PatientsScreen extends StatefulWidget {
  final ClinicianBus bus;
  const PatientsScreen({required this.bus, super.key});
  @override
  State<PatientsScreen> createState() => _PatientsScreenState();
}

class _PatientsScreenState extends State<PatientsScreen> with BusReload {
  @override
  ClinicianBus get bus => widget.bus;

  @override
  void initState() {
    super.initState();
    listenToBus();
  }

  /// Whether this practice's server is in Steady's network: until it is, there's no asking
  /// another practice for a patient, so no button for it.
  final _network = ValueNotifier<bool>(false);

  @override
  void dispose() {
    stopListening();
    _network.dispose();
    super.dispose();
  }

  Future<void> _invite() async {
    final label = TextEditingController();
    final api = AppScope.api(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Invite a patient'),
        content: TextField(
          controller: label,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: "Patient's name",
            helperText: 'How they will appear to you. They choose their own name in the app.',
            helperMaxLines: 2,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create code')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    try {
      final inv = await api.createInvite(label.text.trim());
      if (!mounted) return;
      await showInviteCode(context, api.serverUrl, inv.code, inv.expires);
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    } finally {
      label.dispose();
    }
  }

  /// Patients at other practices come from their own practices' servers: one that can't be
  /// reached doesn't hold up the list.
  Future<_Lists> _load() async {
    final api = AppScope.api(context);
    Future<({bool on, List<LinkedPatient> patients})> linked() async {
      try {
        return await api.linkedPatients();
      } catch (_) {
        return (on: false, patients: const <LinkedPatient>[]); // shown as nothing from other practices
      }
    }

    final r = await Future.wait<Object>([api.overview(), linked()]);
    final l = r[1] as ({bool on, List<LinkedPatient> patients});
    if (mounted) _network.value = l.on;
    return _Lists(r[0] as List<PatientSummary>, l.patients, l.on);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const BrandedTitle(Text('Patients')),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: _network,
            builder: (context, on, _) => on
                ? IconButton(
                    tooltip: 'A patient from another practice',
                    icon: const Icon(Icons.person_search_outlined),
                    onPressed: () => addFromAnotherPractice(context, onAdded: reloadNow),
                  )
                : const SizedBox.shrink(),
          ),
          PopupMenuButton<String>(
            tooltip: 'Export',
            icon: const Icon(Icons.download_outlined),
            onSelected: (_) => exportExcel(context),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'all', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Export all my patients to Excel'), subtitle: Text('The last 12 months'))),
            ],
          ),
          const SettingsButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _invite,
        icon: const Icon(Icons.person_add_alt),
        label: const Text('Invite'),
      ),
      body: Loader<_Lists>(
        key: reloadKey,
        load: _load,
        builder: (context, lists, reload) {
          final list = lists.own;
          if (list.isEmpty && lists.linked.isEmpty) {
            return ListView(padding: const EdgeInsets.all(24), children: [
              Text('No patients yet.', style: context.tt.titleMedium),
              const SizedBox(height: 6),
              Text('Tap Invite to create a code for a patient. They join with it from their own phone.',
                  style: TextStyle(color: context.sc.ink2)),
            ]);
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
            children: [
              for (final p in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _PatientRow(
                    p,
                    onChanged: reload,
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => PatientDetailScreen(patientId: p.id, name: p.name, shared: p.shared, owner: p.owner)));
                      reload();
                    },
                  ),
                ),
              if (lists.linked.isNotEmpty) ...[
                const SectionHeader('From other practices'),
                for (final p in lists.linked)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: LinkedPatientRow(p, onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LinkedPatientScreen(patient: p)));
                      reload();
                    }),
                  ),
              ],
              const SizedBox(height: 6),
              InkWell(
                onTap: () => showListOrder(context),
                child: Text('Answers waiting for review come first, then RADR (watch data away from the person\'s usual), then the '
                    'rest. An ordering of data, not alerts. Tap a patient\'s flags to see why they\'re where they are, or here for how '
                    'the list is ordered.',
                    style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PatientRow extends StatelessWidget {
  final PatientSummary p;
  final VoidCallback onTap;

  /// After a RADR flag was marked as reviewed from the "why here" sheet.
  final VoidCallback onChanged;
  const _PatientRow(this.p, {required this.onTap, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final last = p.lastCheckinAt == null ? 'No check-ins yet' : 'Last check-in ${relTime(p.lastCheckinAt)} · mood ${p.lastMood}/5';
    final open = p.flags.where((f) => f.reviewed == null).toList();
    final reviewed = p.flags.length - open.length;
    final radr = p.radr;
    final showRadr = radr != null && radr.level != 'none' && !p.stable;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Avatar(p.initials),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(child: Text(p.name, style: context.tt.titleMedium, overflow: TextOverflow.ellipsis)),
                    if (p.stable) ...[const SizedBox(width: 8), const FlagChip('Stable', Severity.none)],
                  ]),
                  // they said no to "the practice may contact me about what I share in Steady":
                  // right under the name, so it's seen before anyone picks up the phone
                  if (p.contact == 'no')
                    Padding(
                      padding: const EdgeInsets.only(top: 1, bottom: 1),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.speaker_notes_off_outlined, size: 14, color: context.sc.warn),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text('Asked not to be contacted about what they share in Steady',
                              style: context.tt.bodySmall?.copyWith(color: context.sc.warn, fontWeight: FontWeight.w600)),
                        ),
                      ]),
                    ),
                  Text(last, style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                  if (p.lastNote != null)
                    Row(children: [
                      Icon(Icons.sticky_note_2_outlined, size: 13, color: context.sc.ink3),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(p.lastNote!.text,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.bodySmall?.copyWith(color: context.sc.ink2)),
                      ),
                    ]),
                  if (p.shared)
                    Row(children: [
                      Icon(Icons.visibility_outlined, size: 13, color: context.sc.ink3),
                      const SizedBox(width: 3),
                      Text('Shared by ${p.owner}', style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
                    ]),
                  // their Steady moved: export and sign on their page; or it came from another practice
                  if (p.movedTo.isNotEmpty || p.movedFrom.isNotEmpty)
                    Row(children: [
                      Icon(Icons.swap_horiz, size: 13, color: p.movedTo.isNotEmpty ? context.sc.warn : context.sc.ink3),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(p.movedTo.isNotEmpty ? 'Moved to ${p.movedTo}: export, then sign on their page' : 'Came from ${p.movedFrom}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.tt.bodySmall?.copyWith(color: p.movedTo.isNotEmpty ? context.sc.warn : context.sc.ink3)),
                      ),
                    ]),
                  // clinicians at other practices the patient lets see their Steady
                  if (p.linked.isNotEmpty || p.primaryElsewhere != null)
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Padding(padding: const EdgeInsets.only(top: 1), child: Icon(Icons.hub_outlined, size: 13, color: context.sc.ink3)),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                            [
                              if (p.primaryElsewhere != null) 'Primary: ${p.primaryElsewhere!.name} (${p.primaryElsewhere!.practice})',
                              if (p.linked.isNotEmpty) 'Also seen by ${p.linked.map((l) => '${l.name} (${l.practice})').join(', ')}',
                            ].join(' · '),
                            style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
                      ),
                    ]),
                  if (p.wearable.connected)
                    Row(children: [
                      Icon(Icons.watch_outlined, size: 13, color: context.sc.ink3),
                      const SizedBox(width: 3),
                      Text('${p.wearable.days14} of 14 days', style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
                    ]),
                ]),
              ),
              Sparkline(p.mood),
            ]),
            if (open.isNotEmpty || reviewed > 0 || showRadr || p.watchLapsedSince != null) ...[
              const SizedBox(height: 8),
              // tap: why they're here in the list, and the RADR flags to open
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => showWhyHere(context, p, onChanged: onChanged),
                child: Padding(
                  padding: const EdgeInsets.only(left: 52),
                  child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    // the answers first: RADR never comes before them
                    // a stable patient's flags are still listed, but not highlighted
                    for (final f in open.take(3)) FlagChip(f.label, p.stable ? Severity.none : f.severity),
                    // RADR is an ordering of data, never shown as an alert
                    if (showRadr)
                      radr.level == 'reviewed'
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.check_circle_outline, size: 14, color: context.sc.calm),
                              const SizedBox(width: 3),
                              const FlagChip('RADR reviewed', Severity.none),
                            ])
                          : FlagChip('RADR: ${radr.convergent} of 4 away from usual', Severity.info),
                    if (p.watchLapsedSince != null) const FlagChip('Watch permissions lapsed', Severity.info),
                    if (reviewed > 0)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.check_circle_outline, size: 14, color: context.sc.calm),
                        const SizedBox(width: 3),
                        Text('$reviewed reviewed', style: context.tt.bodySmall?.copyWith(color: context.sc.ink3)),
                      ]),
                    Icon(Icons.info_outline, size: 14, color: context.sc.ink3),
                  ]),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
