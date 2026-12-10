// SPDX-License-Identifier: AGPL-3.0-or-later
// A patient's Steady moved to another practice (docs/SHARING.md, "Moving a patient"): the old
// practice's server sends the app on, with a one-time code, and at the new one the patient
// chooses a password and carries on.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_state.dart';
import '../../services/api.dart';
import '../../services/sharing.dart';
import '../brand.dart';
import '../theme.dart';
import '../widgets.dart';

/// At the old practice: where their Steady went, and on to it.
class MovedScreen extends StatefulWidget {
  const MovedScreen({super.key});
  @override
  State<MovedScreen> createState() => _MovedScreenState();
}

class _MovedScreenState extends State<MovedScreen> {
  late Future<PatientMove?> _move = AppScope.api(context).myMove();

  Future<void> _go(PatientMove m) async {
    final state = AppScope.of(context);
    try {
      if (kIsWeb) {
        // the new practice's own web app picks the code up from the address
        await state.api.endSessionsOnServer();
        state.api.signOut();
        await launchUrl(Uri.parse('${m.url}/?move=${m.code}'), webOnlyWindowName: '_self');
        return;
      }
      await state.followMove(m.url, m.code);
    } catch (e) {
      if (mounted) showSnack(context, errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      body: SafeArea(
        child: FutureBuilder<PatientMove?>(
          future: _move,
          builder: (context, snap) {
            final m = snap.data;
            final ready = m != null && m.status == 'moved' && m.url.isNotEmpty && m.code.isNotEmpty;
            return ListView(padding: const EdgeInsets.fromLTRB(22, 40, 22, 24), children: [
              Text('Your Steady has moved', style: context.tt.headlineSmall),
              const SizedBox(height: 10),
              Text(
                'You said yes to moving your Steady to ${state.api.movedTo}${m != null && m.clinician.isNotEmpty ? ', where ${m.clinician} is your clinician now' : ''}. '
                'Your check-ins, answers and watch data went with it.',
                style: TextStyle(color: context.sc.ink2),
              ),
              const SizedBox(height: 18),
              if (snap.connectionState != ConnectionState.done)
                const Center(child: CircularProgressIndicator())
              else if (ready) ...[
                Text('Next, choose a password for Steady at ${m.to}. You sign in there from now on.', style: context.tt.bodyMedium),
                const SizedBox(height: 18),
                BusyButton(label: 'Carry on at ${m.to}', onPressed: () => _go(m)),
              ] else ...[
                Text(
                  snap.hasError
                      ? errorText(snap.error!)
                      : 'Ask your clinician at ${state.api.movedTo} for a password, then sign in there.',
                  style: TextStyle(color: context.sc.ink2),
                ),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: () => setState(() => _move = state.api.myMove()), child: const Text('Try again')),
              ],
              const SizedBox(height: 8),
              TextButton(onPressed: () => state.signOut(), child: const Text('Sign out')),
            ]);
          },
        ),
      ),
    );
  }
}

/// At the new practice: the patient chooses a password, and the app signs in with the code.
class MoveClaimScreen extends StatefulWidget {
  const MoveClaimScreen({super.key});
  @override
  State<MoveClaimScreen> createState() => _MoveClaimScreenState();
}

class _MoveClaimScreenState extends State<MoveClaimScreen> {
  final _pw = TextEditingController();
  final _again = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pw.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _error = null);
    if (_pw.text.length < 10) {
      setState(() => _error = 'Choose a password of at least 10 characters.');
      return;
    }
    if (_pw.text != _again.text) {
      setState(() => _error = "The two passwords aren't the same.");
      return;
    }
    try {
      await AppScope.of(context).claimMove(_pw.text);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(22, 32, 22, 24), children: [
          PracticeHeader(name: state.config.practiceName),
          const SizedBox(height: 24),
          Text('Welcome to ${state.config.practiceName}', style: context.tt.headlineSmall),
          const SizedBox(height: 6),
          Text('Your Steady is here now. Choose a password for it: you sign in with it and your email address from now on.',
              style: TextStyle(color: context.sc.ink2)),
          const SizedBox(height: 18),
          AutofillGroup(
            child: Column(children: [
              TextField(
                controller: _pw,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: const InputDecoration(labelText: 'Password', helperText: 'At least 10 characters. A short sentence works well.'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _again,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: const InputDecoration(labelText: 'Password again'),
                onSubmitted: (_) => _save(),
              ),
            ]),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: context.cs.error)),
          ],
          const SizedBox(height: 16),
          BusyButton(label: 'Carry on', onPressed: _save),
          TextButton(
            onPressed: () {
              state.pendingMove = null;
              state.changed();
            },
            child: const Text('I already have a password here'),
          ),
        ]),
      ),
    );
  }
}
