// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:pocketbase/pocketbase.dart' show ClientException;

import 'build_info.dart';
import 'content/privacy_notice.dart';
import 'models.dart';
import 'services/api.dart';
import 'services/push.dart';
import 'services/sharing.dart';
import 'ui/community/community_frame.dart' show forgetCommunity;

/// App-wide state: the API client, server configuration and who is signed in.
class AppState extends ChangeNotifier {
  final Api api;
  AppConfig config = AppConfig.fallback();
  bool pushEnabled = false;
  bool privacyAcknowledged = false;

  /// An invite code the app was opened with, waiting for the join screen.
  String? pendingInvite;

  /// A patient's app arriving at their new practice's server (their Steady moved there): the
  /// one-time code it signs in with, waiting for them to choose a password.
  String? pendingMove;
  String _privacyAckAt = '';
  final _storage = kSecureStorage;
  AppState(this.api);

  static const _privacyKey = 'steady.privacy';

  /// Reads what this phone has already acknowledged. Call before the first frame.
  Future<void> loadLocal() async {
    // the web app opened from an invite QR code: https://<server>/?invite=<code>
    if (kIsWeb) {
      final code = Uri.base.queryParameters['invite'];
      if (code != null && code.trim().isNotEmpty) pendingInvite = code.trim();
      // the web app opened from the old practice's, after a patient's Steady moved here
      final move = Uri.base.queryParameters['move'];
      if (move != null && RegExp(r'^[A-Za-z0-9]{24,64}$').hasMatch(move.trim())) pendingMove = move.trim();
    }
    try {
      final v = await _storage.read(key: _privacyKey);
      if (v != null && v.startsWith('$privacyNoticeVersion|')) {
        privacyAcknowledged = true;
        _privacyAckAt = v.substring(privacyNoticeVersion.length + 1);
      }
    } catch (_) {}
  }

  Future<void> acknowledgePrivacy() async {
    _privacyAckAt = DateTime.now().toIso8601String();
    privacyAcknowledged = true;
    try {
      await _storage.write(key: _privacyKey, value: '$privacyNoticeVersion|$_privacyAckAt');
    } catch (_) {}
    notifyListeners();
    unawaited(_recordPrivacyOnServer());
  }

  /// Copies this phone's acknowledgement to the account, once per notice version.
  Future<void> _recordPrivacyOnServer() async {
    if (!privacyAcknowledged || !api.signedIn || api.privacyNoticeVersion == privacyNoticeVersion) return;
    try {
      await api.setConsent('privacy', privacyNoticeVersion);
    } catch (_) {/* tried again next start */}
  }

  bool get signedIn => api.signedIn;

  /// This patient's Steady moved to another practice: the app shows where, and follows it.
  bool get movedAway => isPatient && api.movedTo.isNotEmpty;

  /// Leaves this server (as signing out does) for the patient's new practice's server, where the
  /// app signs in with [code] once they've chosen a password there.
  Future<void> followMove(String url, String code) async {
    try {
      await api.forgetThisDevice();
    } catch (_) {}
    try {
      await PushService.instance.disable();
    } catch (_) {}
    await api.endSessionsOnServer();
    await api.forgetPatientCopies();
    api.signOut();
    await api.setServer(url);
    pendingMove = code;
    await start();
  }

  /// At the new server: signs in with the code and the password the patient chose.
  Future<void> claimMove(String password) async {
    final code = pendingMove;
    if (code == null) return;
    await api.claimMove(code, password);
    pendingMove = null;
    await signedInNow();
  }
  bool get isClinician => api.role == 'clinician';
  bool get isPatient => api.role == 'patient';

  /// The practice changed its consent statement after this patient agreed to it: they read the
  /// new one and agree before going on. Only with the server's own statement in hand (never the
  /// stand-in used while offline).
  bool get needsConsentAgain =>
      isPatient &&
      config.consentVersion.isNotEmpty &&
      config.consentText.isNotEmpty &&
      api.myConsentVersion.isNotEmpty &&
      api.myConsentVersion != config.consentVersion;

  /// The patient hasn't said whether the practice may contact them about what they share (they
  /// joined before Steady asked): asked once, on the same screen.
  bool get needsContactAnswer => isPatient && config.contactAsk && api.myContactConsent.isEmpty && !_contactDeferred;
  bool _contactDeferred = false;

  /// The answer couldn't be sent (no signal): asked again next time Steady opens, not now, so
  /// the question never keeps a patient from checking in.
  void deferContactAnswer() {
    _contactDeferred = true;
    notifyListeners();
  }

  /// After the patient agreed (the account was refreshed): on to the app.
  void consentRecorded() => notifyListeners();
  bool get isAdmin => api.role == 'admin';
  bool get isSupport => api.role == 'support';

  /// Tells the server which version of the app this is (and, for patients, whether the phone
  /// still lets Steady read watch data), so the practice can see who needs to update or
  /// reconnect. Best effort.
  Future<void> reportApp({String health = ''}) async {
    if (!api.signedIn) return;
    final platform = kIsWeb ? 'web' : (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android');
    try {
      await api.reportApp(build: kAppBuild.isEmpty ? 'dev' : kAppBuild, platform: platform, health: health);
    } catch (_) {}
  }

  /// Staff must set up two-step sign-in before they can see anything (unless the server says off).
  bool get needsTwoStepSetup => api.isStaff && config.twoStep != 'off' && !api.twoStepOn;

  Future<void> start() async {
    if (!api.hasServer) {
      notifyListeners();
      return;
    }
    try {
      config = await api.config();
    } catch (_) {/* keep fallback; crisis numbers are built in */}
    if (api.signedIn) {
      try {
        await api.refresh();
      } on ClientException catch (e) {
        // Signed out only when the server says so (expired, stopped). If it can't be reached,
        // stay signed in: the screens show the problem and work again once it's back.
        if (e.statusCode != 0) api.signOut();
      } catch (_) {/* keep the session */}
    }
    notifyListeners();
    if (api.signedIn) {
      unawaited(enablePush());
      unawaited(_recordPrivacyOnServer());
      unawaited(reportApp());
    }
  }

  Future<void> enablePush() async {
    try {
      pushEnabled = await PushService.instance.enable();
    } catch (_) {
      pushEnabled = false;
    }
    notifyListeners();
  }

  /// Switches to another server (test builds). Signs out.
  Future<void> setServer(String url) async {
    await PushService.instance.disable();
    await api.setServer(url);
    try {
      config = await api.config();
    } catch (_) {
      config = AppConfig.fallback();
    }
    notifyListeners();
  }

  /// Something about the signed-in account changed (e.g. consent); redraw.
  void changed() => notifyListeners();

  Future<void> signedInNow() async {
    notifyListeners();
    unawaited(enablePush());
    unawaited(_recordPrivacyOnServer());
    unawaited(reportApp());
  }

  Future<void> signOut() async {
    // each step is best effort: whatever fails, this device is signed out at the end
    try {
      await api.forgetThisDevice();
    } catch (_) {}
    try {
      await PushService.instance.disable();
    } catch (_) {}
    await api.endSessionsOnServer();
    try {
      await forgetCommunity();
    } catch (_) {}
    // a patient's answers still on the phone, and the home screen's copy
    await api.forgetPatientCopies();
    api.signOut();
    notifyListeners();
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({required AppState state, required super.child, super.key}) : super(notifier: state);
  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static Api api(BuildContext context) => of(context).api;
}
