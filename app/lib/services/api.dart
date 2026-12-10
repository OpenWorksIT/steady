// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:pocketbase/pocketbase.dart';

import '../feedback/trail.dart';
import '../models.dart';
import '../schedule.dart';
import 'outbox.dart';
import 'session_store.dart';

export 'outbox.dart' show Outbox, OutboxItem, OutboxRefusal, OutboxFull, isUnreachable;

/// Server address. Practice builds set it at build time:
///   flutter build appbundle --dart-define=STEADY_SERVER=https://steady.yourpractice.co.za
/// Without it, the web app uses the address it was loaded from, and the phone app
/// asks for an address on first launch (handy for testing through a tunnel).
const kServerUrl = String.fromEnvironment('STEADY_SERVER');

const _authKey = 'steady.auth';

/// Secure storage for the session and the device key. On iPhones, "this device only": a backup
/// restored onto another phone doesn't bring them along (that would copy a linked device).
const kSecureStorage = FlutterSecureStorage(iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device));
const _serverKey = 'steady.server';

/// Returns a clean https://host[:port] address, or null if it isn't usable.
/// Plain http only in development builds (a local test server): released apps must never send
/// a password or session over an unencrypted connection. STEADY_ALLOW_HTTP=true for a test build.
const kAllowHttp = kDebugMode || bool.fromEnvironment('STEADY_ALLOW_HTTP');

bool _schemeOk(Uri u) => u.scheme == 'https' || (kAllowHttp && u.scheme == 'http');

String? normaliseServerUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || u.host.isEmpty || !_schemeOk(u)) return null;
  final path = u.path.replaceAll(RegExp(r'/+$'), '');
  return '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}$path';
}

/// Reads an invite QR code: `https://<server>/join?invite=<code>` (or the older
/// `https://<server>/?invite=<code>`). Returns the server address and the 8-character code,
/// or null if it isn't a Steady invite.
({String server, String code})? parseInviteLink(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null || u.host.isEmpty || !_schemeOk(u)) return null;
  final code = (u.queryParameters['invite'] ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  if (code.length != 8) return null;
  final path = u.path.replaceAll(RegExp(r'/+$'), '').replaceAll(RegExp(r'/join$'), '');
  final server = normaliseServerUrl('${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}$path');
  return server == null ? null : (server: server, code: code);
}

/// The link an invite QR code carries. Scanned in the Steady app, it connects and fills in
/// the code; scanned with a phone camera, the server's /join page offers the Android app
/// (or, on an iPhone, opens the web app with the code filled in).
String inviteLink(String serverUrl, String code) =>
    '${serverUrl.replaceAll(RegExp(r'/+$'), '')}/join?invite=${code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '')}';

/// Where the community's sign-in may go: an https address, nothing else.
bool isForumAddress(String url) {
  final u = Uri.tryParse(url);
  return u != null && u.scheme == 'https' && u.host.isNotEmpty && u.userInfo.isEmpty;
}

/// Turns any error into a sentence a person can act on.
String errorText(Object error) {
  if (error is FormatException) return error.message;
  if (error is NotConfirmed) return 'Not confirmed, so nothing was changed.';
  if (error is OutboxFull) return error.toString();
  if (error is TimeoutException) return "The server didn't answer in time. Check your connection and try again.";
  if (error is ClientException) {
    if (error.statusCode == 0) return "Can't reach the server. Check your connection and try again.";
    final r = error.response;
    final msg = '${r['message'] ?? ''}'.trim();
    final details = asList(asMap(r['data'])['errors']).map((e) => '$e').toList();
    if (details.isNotEmpty) return [if (msg.isNotEmpty) msg, ...details.take(6)].join('\n');
    if (error.statusCode == 400 && r['data'] is Map && (r['data'] as Map).isNotEmpty && msg.isEmpty) {
      return 'Please check the details and try again.';
    }
    if (msg.isNotEmpty) return msg;
    if (error.statusCode == 401 || error.statusCode == 403) return 'Please sign in again.';
    return 'Something went wrong (${error.statusCode}). Please try again.';
  }
  return 'Something went wrong. Please try again.';
}

/// Password accepted; the account uses two-step sign-in, so ask for the 6-digit code.
class TwoStepNeeded implements Exception {
  const TwoStepNeeded();
}

/// Password and code accepted on a device that isn't linked yet: the server emailed a 6-digit
/// code to [email] (masked). Finish with [Api.linkDevice].
class DeviceLinkNeeded implements Exception {
  final String ticket, email;
  const DeviceLinkNeeded(this.ticket, this.email);
}

/// The server wanted "confirm it's you" and it wasn't confirmed (cancelled, or no way to).
class NotConfirmed implements Exception {
  const NotConfirmed();
  @override
  String toString() => 'Not confirmed: nothing was changed.';
}

/// True when the server asks to confirm it's you before this.
bool isConfirmNeeded(Object e) =>
    e is ClientException && e.statusCode == 403 && '${asMap(asMap(e.response['data'])['confirm'])['code']}' == 'confirm_needed';

/// One of a staff member's linked phones or browsers.
class LinkedDevice {
  final String id, name, platform, lastIp;
  final DateTime? linkedAt, lastUsedAt;
  final bool current;
  const LinkedDevice({required this.id, required this.name, required this.platform, required this.lastIp, this.linkedAt, this.lastUsedAt, this.current = false});
  factory LinkedDevice.fromJson(Map<String, dynamic> j) => LinkedDevice(
        id: '${j['id']}',
        name: '${j['name'] ?? ''}',
        platform: '${j['platform'] ?? ''}',
        lastIp: '${j['lastIp'] ?? ''}',
        linkedAt: fromMs(j['linkedAt']),
        lastUsedAt: fromMs(j['lastUsedAt']),
        current: j['current'] == true,
      );
}

/// A patient's connection and agreement status, as the practice admin sees it: dates and
/// yes/no only, never what they shared.
class PatientStatus {
  final DateTime? consentAt, privacyAt, lastCheckinAt, watchPermissionSince;
  final bool consentCurrent, watchSharing, watchLapsed;
  final String consentVersion, watchPermission, watchLastDay, careStatus;
  /// may the practice contact them about what they share: 'yes', 'no', '' (not asked yet)
  final String contact;
  final List<String> notifications;
  PatientStatus({
    this.contact = '',
    this.consentAt,
    this.privacyAt,
    this.lastCheckinAt,
    this.watchPermissionSince,
    this.consentCurrent = false,
    this.watchSharing = false,
    this.watchLapsed = false,
    this.consentVersion = '',
    this.watchPermission = '',
    this.watchLastDay = '',
    this.careStatus = '',
    this.notifications = const [],
  });
  factory PatientStatus.fromJson(Map<String, dynamic> j) {
    final c = asMap(j['consent']), w = asMap(j['watch']);
    return PatientStatus(
      consentAt: fromMs(c['at']),
      consentVersion: '${c['version'] ?? ''}',
      consentCurrent: c['current'] == true,
      contact: '${c['contact'] ?? ''}',
      privacyAt: fromMs(j['privacyNoticeAt']),
      lastCheckinAt: fromMs(j['lastCheckinAt']),
      notifications: asList(j['notifications']).map((x) => '$x').toList(),
      watchSharing: w['sharing'] == true,
      watchPermission: '${w['permission'] ?? ''}',
      watchPermissionSince: fromMs(w['permissionSince']),
      watchLapsed: w['lapsed'] == true,
      watchLastDay: '${w['lastDay'] ?? ''}',
      careStatus: '${j['careStatus'] ?? ''}',
    );
  }
}

/// Someone at the practice, with what an administrator may see: name and role, and for
/// patients their connection status.
class Person {
  final String id, name, role, email;
  final bool active, master, serverAdmin, twoStep;
  final bool community; // staff the master clinician put in Steady Community
  final String clinicianId, clinicianName;
  final DateTime? joinedAt;
  final String appBuild, appPlatform;
  final DateTime? appSeenAt;
  final PatientStatus? status;
  Person({
    this.appBuild = '',
    this.appPlatform = '',
    this.appSeenAt,
    this.status,
    required this.id,
    required this.name,
    required this.role,
    this.email = '',
    this.active = true,
    this.master = false,
    this.serverAdmin = false,
    this.twoStep = false,
    this.community = false,
    this.clinicianId = '',
    this.clinicianName = '',
    this.joinedAt,
  });
  factory Person.fromJson(Map<String, dynamic> j) {
    final c = asMap(j['clinician']);
    return Person(
      id: '${j['id']}',
      name: '${j['name'] ?? ''}',
      role: '${j['role'] ?? ''}',
      email: '${j['email'] ?? ''}',
      active: j['active'] == true,
      master: j['master'] == true,
      serverAdmin: j['serverAdmin'] == true,
      twoStep: j['twoStep'] == true,
      community: j['community'] == true,
      clinicianId: '${c['id'] ?? ''}',
      clinicianName: '${c['name'] ?? ''}',
      joinedAt: fromMs(j['joinedAt']),
      appBuild: '${asMap(j['app'])['build'] ?? ''}',
      appPlatform: '${asMap(j['app'])['platform'] ?? ''}',
      appSeenAt: fromMs(asMap(j['app'])['seenAt']),
      status: j['status'] is Map ? PatientStatus.fromJson(asMap(j['status'])) : null,
    );
  }

  bool get isSupport => role == 'support';
}

/// A patient at another practice, read through this practice's server (services/sharing.dart):
/// their id on this clinician's screens is "peer:<request>".
bool isLinkedPatient(String patientId) => patientId.startsWith('peer:');

/// The route for one patient's [what]: their own practice's, or, for a patient at another
/// practice, the one that reads it from there ([linked], when it's named differently).
String patientRoute(String patientId, String what, {String? linked}) => isLinkedPatient(patientId)
    ? '/api/steady/linked/${patientId.substring(5)}/${linked ?? what}'
    : '/api/steady/patients/$patientId/$what';

/// What a screen shows of a patient's ID number: its kind and last four characters.
class PatientIdNumber {
  final String kind, label, ending;
  PatientIdNumber(this.kind, this.label, this.ending);
  factory PatientIdNumber.fromJson(Map<String, dynamic> j) =>
      PatientIdNumber('${j['kind'] ?? ''}', '${j['label'] ?? ''}', '${j['ending'] ?? ''}');
}

/// A patient's daily check-in reminder (off unless their clinician sets a time), with how many of
/// the last [days] days they checked in on.
class PatientReminder {
  final bool on;
  final String at, setBy;
  final DateTime? setAt, lastCheckin;
  final int days, checkedIn;
  PatientReminder(this.on, this.at, this.setBy, this.setAt, this.lastCheckin, this.days, this.checkedIn);
  factory PatientReminder.fromJson(Map<String, dynamic> j) {
    final p = asMap(j['participation']);
    return PatientReminder(j['on'] == true, '${j['at'] ?? ''}', '${j['setBy'] ?? ''}', fromMs(j['setAt']), fromMs(p['last']),
        (p['days'] as num?)?.toInt() ?? 14, (p['checkedIn'] as num?)?.toInt() ?? 0);
  }
}

/// One line of the audit report.
class AuditRow {
  final DateTime? at;
  final String actor, action, target, patient, ip;

  /// A look at several patients at once (the patient list, an export of everyone): who was in
  /// it. In a report for one patient, only them; [others] says how many more were in it.
  final List<String> patients;
  final int others;
  AuditRow(this.at, this.actor, this.action, this.target, this.patient, this.ip, {this.patients = const [], this.others = 0});
  factory AuditRow.fromJson(Map<String, dynamic> j) => AuditRow(fromMs(j['at']), '${j['actor'] ?? ''}', '${j['action'] ?? ''}',
      '${j['target'] ?? ''}', '${j['patient'] ?? ''}', '${j['ip'] ?? ''}',
      patients: asList(j['patients']).map((x) => '$x').toList(), others: (j['others'] as num?)?.toInt() ?? 0);
}

class Api {
  final PocketBase pb;
  final FlutterSecureStorage _storage;
  Api._(this.pb, this._storage);

  /// A patient's answers kept on this phone while the practice can't be reached (services/outbox.dart).
  late final Outbox outbox = Outbox(_SecureOutboxStore(_storage), _deliver, () => myId, enabled: !kIsWeb);

  /// [httpClient]: for tests (a fake server).
  static Future<Api> create({FlutterSecureStorage storage = kSecureStorage, http.Client Function()? httpClient}) async {
    String? initial;
    String? saved;
    try {
      initial = await readSession(storage, _authKey);
      saved = await storage.read(key: _serverKey);
    } catch (_) {
      initial = null; // e.g. keychain unavailable after restore; user signs in again
    }
    final store = AsyncAuthStore(
      save: (data) => writeSession(storage, _authKey, data),
      initial: initial,
      clear: () => deleteSession(storage, _authKey),
    );
    final url = kServerUrl.isNotEmpty
        ? kServerUrl
        : (saved != null && saved.isNotEmpty)
            ? saved
            : kIsWeb
                ? Uri.base.origin
                : '';
    // every server call goes into the feedback trail (method, path shape, result, time), and
    // carries this device's key (see _DeviceKeyClient)
    final api = Api._(PocketBase(url, authStore: store, httpClientFactory: () => TrailClient(_DeviceKeyClient(httpClient?.call() ?? http.Client()))), storage);
    if (url.isNotEmpty) await api.deviceKey();
    return api;
  }

  /// Fixed at build time, so the server can't be changed in the app.
  bool get serverLocked => kServerUrl.isNotEmpty;
  bool get hasServer => pb.baseURL.isNotEmpty;
  String get serverUrl => pb.baseURL;

  /// Checks the address answers as a Steady server, then switches to it and signs out.
  Future<void> setServer(String input) async {
    final url = normaliseServerUrl(input);
    if (url == null) throw const FormatException('That doesn\'t look like a web address.');
    final probe = PocketBase(url);
    try {
      final res = await probe.send<Map<String, dynamic>>('/api/steady/config');
      if (res['crisisLines'] == null) throw const FormatException('That server isn\'t running Steady.');
    } on ClientException catch (e) {
      throw FormatException(e.statusCode == 0
          ? 'Couldn\'t reach $url. Check the address and that the server is running.'
          : 'That server isn\'t running Steady (${e.statusCode}).');
    } finally {
      probe.close();
    }
    pb.authStore.clear();
    pb.baseURL = url;
    await _storage.write(key: _serverKey, value: url);
    await deviceKey();
  }

  RecordModel? get me => pb.authStore.record;
  bool get signedIn => pb.authStore.isValid && me != null;
  String get myId => me?.id ?? '';
  String get role => me?.getStringValue('role') ?? '';
  String get myName => me?.getStringValue('name') ?? '';
  int get tzOffset => DateTime.now().timeZoneOffset.inMinutes;
  bool get wearableConnected => (me?.getStringValue('wearableConsentAt') ?? '').isNotEmpty;
  String get privacyNoticeVersion => me?.getStringValue('privacyNoticeVersion') ?? '';

  /// The version of the practice's consent statement this patient agreed to.
  String get myConsentVersion => me?.getStringValue('consentVersion') ?? '';

  /// The patient's answer to "my practice may contact me about what I share in Steady": 'yes',
  /// 'no', or '' (not asked yet).
  String get myContactConsent => me?.getStringValue('contactConsent') ?? '';

  /* ---------------- session ---------------- */

  Future<AppConfig> config() async => AppConfig.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/config'));

  /// The full address of a path on this server, e.g. the practice logo.
  String serverAddress(String path) => Uri.parse(pb.baseURL).resolve(path).toString();

  /// The practice logo's bytes (for PDF reports), or null without one.
  Future<Uint8List?> brandLogo(String path) async {
    if (path.isEmpty || !hasServer) return null;
    final client = pb.httpClientFactory();
    try {
      final res = await client.get(Uri.parse(serverAddress(path)));
      return res.statusCode == 200 && res.bodyBytes.isNotEmpty ? res.bodyBytes : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /* ---------------- this device ---------------- */

  /// android | ios | web
  String get platformName {
    if (kIsWeb) return 'web';
    return switch (defaultTargetPlatform) { TargetPlatform.android => 'android', TargetPlatform.iOS => 'ios', _ => 'web' };
  }

  /// A phone with a screen lock to confirm with (not the web app).
  bool get isPhone => platformName != 'web';

  String get defaultDeviceName => switch (platformName) { 'android' => 'Android phone', 'ios' => 'iPhone', _ => 'Web browser' };

  /// This device's own random key for this server, kept in secure storage (the keychain on
  /// iPhones, encrypted storage on Android). The server keeps only its hash. Signing out keeps
  /// it, so the device stays linked.
  Future<String> deviceKey() async {
    final k = 'steady.devicekey.${Uri.tryParse(pb.baseURL)?.host ?? ''}';
    String? v;
    try {
      v = await _storage.read(key: k);
    } catch (_) {
      v = null;
    }
    if (v == null || v.length < 32) {
      final r = Random.secure();
      v = base64Url.encode(List<int>.generate(32, (_) => r.nextInt(256))).replaceAll('=', '');
      try {
        await _storage.write(key: k, value: v);
      } catch (_) {/* this session only */}
    }
    _DeviceKeyClient.key = v;
    _DeviceKeyClient.host = Uri.tryParse(pb.baseURL)?.host ?? '';
    return v;
  }

  Future<Map<String, dynamic>> _device() async => {'key': await deviceKey(), 'platform': platformName, 'name': defaultDeviceName};

  /* ---------------- signing in ---------------- */

  /// Throws [TwoStepNeeded] when the password is right but a code is needed, and
  /// [DeviceLinkNeeded] when a staff member signs in on a new device.
  Future<void> signIn(String email, String password, {String? code}) async {
    final Map<String, dynamic> res;
    try {
      res = await pb.send<Map<String, dynamic>>('/api/steady/auth/sign-in', method: 'POST', body: {
        'email': email.trim(),
        'password': password,
        if (code != null) 'code': code.trim(),
        'device': await _device(),
      });
    } on ClientException catch (e) {
      if (e.statusCode == 400 && '${asMap(asMap(e.response['data'])['twoStep'])['code']}' == 'two_step') throw const TwoStepNeeded();
      rethrow;
    }
    if (res['linkDevice'] == true) throw DeviceLinkNeeded('${res['ticket']}', '${res['email']}');
    _saveAuth(res);
  }

  /// Links this device with the code from the email, and signs in.
  Future<void> linkDevice(String ticket, String code) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/auth/link-device',
        method: 'POST', body: {'ticket': ticket, 'code': code.replaceAll(RegExp(r'[^0-9]'), '')});
    _saveAuth(res);
  }

  /// Lost or stolen phone: locks a staff account (signed out everywhere, no linked devices).
  /// Works without being signed in. Only OpenWorks IT support restores it.
  Future<void> lockAccount(String email, String password) =>
      pb.send('/api/steady/auth/lock', method: 'POST', body: {'email': email.trim(), 'password': password});

  /* ---------------- confirm it's you ---------------- */

  /// Set by the app: asks the person to confirm it's them (the phone's screen lock, or a code
  /// on the web) and calls [confirmWithDevice] or [confirmWithCode]. True when confirmed.
  Future<bool> Function()? onConfirmNeeded;

  /// A linked phone, after its screen lock. False when the server doesn't accept it (this phone
  /// isn't linked, e.g. on a server without email), so ask for a code instead.
  Future<bool> confirmWithDevice() async {
    try {
      await pb.send('/api/steady/me/confirm', method: 'POST', body: {'device': {'key': await deviceKey(), 'platform': platformName}});
      return true;
    } on ClientException catch (e) {
      if (e.statusCode == 400) return false;
      rethrow;
    }
  }

  /// An authenticator code (the web app, or a phone that isn't linked). Throws when it's wrong.
  Future<void> confirmWithCode(String code) => pb.send('/api/steady/me/confirm', method: 'POST', body: {'code': code.trim()});

  /// Where two-step sign-in is off: the password.
  Future<void> confirmWithPassword(String password) => pb.send('/api/steady/me/confirm', method: 'POST', body: {'password': password});

  /// Runs a sensitive call; if the server asks to confirm it's you, asks, then tries once more.
  Future<T> confirmed<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ClientException catch (e) {
      if (!isConfirmNeeded(e)) rethrow;
      final ask = onConfirmNeeded;
      if (ask == null || !await ask()) throw const NotConfirmed();
      return await call();
    }
  }

  /// Your linked devices, this one marked.
  Future<({List<LinkedDevice> devices, bool required})> myDevices() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/devices', headers: {'X-Steady-Device': await deviceKey()});
    return (devices: asList(res['devices']).map((d) => LinkedDevice.fromJson(asMap(d))).toList(), required: res['required'] == true);
  }

  /// Unlinks one of your devices; every other session ends, this one stays signed in.
  Future<void> removeDevice(String id) async {
    final res = await confirmed(() => pb.send<Map<String, dynamic>>('/api/steady/me/devices/$id/remove', method: 'POST'));
    _saveAuth(res);
  }

  void _saveAuth(Map<String, dynamic> res) =>
      pb.authStore.save('${res['token']}', RecordModel.fromJson(asMap(res['record'])));

  bool get mustChangePassword => me?.getBoolValue('mustChangePassword') ?? false;

  /// A patient whose Steady moved to another practice: that practice's name (their app follows it).
  String get movedTo => me?.getStringValue('movedTo') ?? '';
  /// A reset by the practice admin or master clinician: finished with a code emailed to the patient.
  bool get emailCodeNeeded => me?.getBoolValue('emailCodeNeeded') ?? false;
  bool get twoStepOn => (me?.getStringValue('totpEnabledAt') ?? '').isNotEmpty;
  bool get isMaster => role == 'clinician' && (me?.getBoolValue('master') ?? false);
  bool get isSupport => role == 'support';
  bool get isStaff => role == 'clinician' || role == 'admin' || role == 'support';

  /// Choose a new password (also the way out of a temporary one).
  /// [emailCode]: after a reset by the practice (not the clinician), the code emailed to the patient.
  Future<void> changePassword(String current, String next, {String? emailCode}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/password',
        method: 'POST', body: {'password': current, 'newPassword': next, 'emailCode': ?emailCode});
    _saveAuth(res);
  }

  /// Change your own email address, step 1: your password and the new address. A code goes to
  /// the new address; returns that address as the email shows it (t***@example.org).
  Future<String> emailChangeStart(String email, String password) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/email',
        method: 'POST', body: {'email': email.trim(), 'password': password});
    return '${res['email'] ?? ''}';
  }

  /// Step 2: the code from that email. The account then has the new address.
  Future<void> emailChangeFinish(String code) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/email/confirm', method: 'POST', body: {'code': code.trim()});
    _saveAuth(res);
  }

  /// Two-step sign-in: a new secret and the otpauth:// address for the QR code.
  Future<({String secret, String uri})> twoStepStart() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/two-step/start', method: 'POST');
    return (secret: '${res['secret']}', uri: '${res['uri']}');
  }

  /// Confirms with the first code; returns the one-time recovery codes.
  Future<List<String>> twoStepConfirm(String code) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/two-step/confirm', method: 'POST', body: {'code': code.trim()});
    await pb.collection('users').authRefresh();
    return asList(res['recoveryCodes']).map((c) => '$c').toList();
  }

  Future<void> twoStepOff(String password) async {
    await pb.send('/api/steady/me/two-step/off', method: 'POST', body: {'password': password});
    await pb.collection('users').authRefresh();
  }

  /// Patients: who at the practice can see what they send.
  Future<({String clinician, List<String> shared})> careTeam() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/care-team');
    return (
      clinician: '${asMap(res['clinician'])['name'] ?? ''}',
      shared: asList(res['sharedWith']).map((x) => '${asMap(x)['name']}').toList(),
    );
  }

  Future<void> join({
    required String code,
    required String name,
    required String email,
    required String password,
    required bool consent,
    required bool contact,
  }) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/join', method: 'POST', body: {
      'code': code,
      'name': name,
      'email': email,
      'password': password,
      'consent': consent,
      'contact': contact,
      'tzOffset': tzOffset,
    });
    pb.authStore.save('${res['token']}', RecordModel.fromJson(asMap(res['record'])));
  }

  /// Refreshes the token and the user's record (role, name, active).
  Future<void> refresh() async {
    if (!pb.authStore.isValid) return;
    await pb.collection('users').authRefresh();
    final stored = me?.getIntValue('tzOffset');
    if (stored != tzOffset) {
      try {
        await pb.collection('users').update(myId, body: {'tzOffset': tzOffset});
      } catch (_) {/* not important */}
    }
  }

  void signOut() => pb.authStore.clear();

  /// Ends this account's sessions on the server too (every device: PocketBase can't end just
  /// one), so a copy of the token stops working. Best effort: signing out here goes ahead anyway.
  Future<void> endSessionsOnServer() async {
    if (!signedIn) return;
    try {
      await pb.send('/api/steady/me/sign-out', method: 'POST').timeout(const Duration(seconds: 8));
    } catch (_) {/* offline: the local sign-out still happens */}
  }

  String? _deviceToken;

  /// Removes this phone's push registration, so a signed-out account gets no more
  /// notifications here. Call before [signOut].
  Future<void> forgetThisDevice() async {
    final t = _deviceToken;
    if (!signedIn || t == null) return;
    try {
      final list = await pb.collection('devices').getList(perPage: 5, filter: pb.filter('token = {:t}', {'t': t}));
      for (final d in list.items) {
        await pb.collection('devices').delete(d.id);
      }
    } catch (_) {/* best effort; the server drops dead registrations */}
    _deviceToken = null;
  }

  /* ---------------- shared ---------------- */

  Future<List<Instrument>> instruments({bool includeArchived = false}) async {
    final list = await pb.collection('instruments').getFullList(
          filter: includeArchived ? null : 'active = true',
          sort: 'kind,name',
        );
    return list.map(Instrument.fromRecord).toList();
  }

  Future<Instrument> instrument(String id) async => Instrument.fromRecord(await pb.collection('instruments').getOne(id));

  Future<void> registerDevice({
    required String platform,
    required String provider,
    required String token,
    bool sandbox = false,
  }) async {
    if (!signedIn) return;
    _deviceToken = token;
    final body = {'user': myId, 'platform': platform, 'provider': provider, 'token': token, 'sandbox': sandbox};
    try {
      final existing = await pb.collection('devices').getList(
            perPage: 1,
            filter: pb.filter('token = {:t}', {'t': token}),
          );
      if (existing.items.isNotEmpty) {
        await pb.collection('devices').update(existing.items.first.id, body: {'sandbox': sandbox, 'platform': platform});
      } else {
        await pb.collection('devices').create(body: body);
      }
    } catch (_) {
      // The token may belong to another account on this phone (shared device). Ignore;
      // push is a convenience and the app still shows everything when opened.
    }
  }

  Future<List<AppNotification>> notifications() async {
    final res = await pb.collection('notifications').getList(perPage: 60, sort: '-created');
    return res.items.map(AppNotification.fromRecord).toList();
  }

  Future<void> markRead(String id) => pb.collection('notifications').update(id, body: {'read': true});

  Future<void> markAllRead(List<AppNotification> items) async {
    for (final n in items.where((n) => !n.read)) {
      await markRead(n.id);
    }
  }

  /// Live updates while the app is open. Returns a function that stops them.
  Future<UnsubscribeFunc> watchNotifications(void Function(AppNotification n) onNew) {
    return pb.collection('notifications').subscribe('*', (e) {
      if (e.action == 'create' && e.record != null) onNew(AppNotification.fromRecord(e.record!));
    });
  }

  /// kind: privacy | wearable | consent | contact. With consent, [contact] answers the contact
  /// question too. Refreshes the account afterwards so its consent fields are current.
  Future<void> setConsent(String kind, String version, {bool accepted = true, bool? contact}) async {
    await pb.send('/api/steady/consent', method: 'POST', body: {
      'kind': kind,
      'version': version,
      'accepted': accepted,
      'contact': ?contact,
    });
    await pb.collection('users').authRefresh();
  }

  /* ---------------- patient ---------------- */

  /// The patient's answers go through the outbox: each returns true when it reached the practice,
  /// false when the practice couldn't be reached and it was kept on this phone to send later.
  Future<bool> addCheckin({required int mood, required int anxiety, required int sleep, required int energy, String note = ''}) =>
      outbox.submit(OutboxItem(
        kind: 'checkin',
        id: OutboxItem.newId(),
        at: DateTime.now().millisecondsSinceEpoch,
        target: '',
        title: 'Check-in',
        body: {'mood': mood, 'anxiety': anxiety, 'sleep': sleep, 'energy': energy, 'note': note},
      ));

  Future<List<Checkin>> myCheckins({int days = 14}) => checkinsFor(myId, days: days);

  /// Sends one waiting answer, with the phone's id for it and how long it waited. A reply that
  /// doesn't come within 30 seconds counts as "couldn't reach": it is sent again later, and the
  /// server keeps one.
  Future<void> _deliver(OutboxItem it, int waited) async {
    final extra = <String, Object?>{'clientId': it.id, if (waited > 0) 'waited': waited};
    const t = Duration(seconds: 30);
    switch (it.kind) {
      case 'checkin':
        await pb.collection('checkins').create(body: {...it.body, 'patient': myId, ...extra}).timeout(t);
      case 'questionnaire':
        await pb.send('/api/steady/assignments/${it.target}/complete', method: 'POST', body: {'answers': it.body['answers'], ...extra}).timeout(t);
      case 'exercise':
        await pb.send('/api/steady/assignments/${it.target}/complete', method: 'POST', body: {'result': it.body['result'], ...extra}).timeout(t);
      case 'selfstart':
        await pb.send('/api/steady/self-start', method: 'POST', body: {'instrument': it.target, 'result': it.body['result'], ...extra}).timeout(t);
    }
  }

  String get _homeKey => 'steady.home.$myId';

  /// What the patient's home screen and calm start show: what's waiting from the clinician,
  /// recent check-ins (mood only) and the exercises they can start. Sends anything waiting on the
  /// phone first. When the practice can't be reached, the copy this phone kept last time (in its
  /// secure storage; deleted at sign-out), so the patient can still check in and answer what was
  /// waiting; [PatientHomeData.offlineSince] then says when that copy is from.
  Future<PatientHomeData> patientHome({int days = 7}) async {
    try {
      await outbox.flush();
    } catch (_) {}
    try {
      final r = await Future.wait<List<RecordModel>>([
        pb.collection('assignments').getFullList(
              filter: pb.filter('patient = {:p} && status = "pending"', {'p': myId}),
              sort: '-created',
              expand: 'instrument',
            ),
        // a week at least, so the copy kept for the home screen has the week's moods
        _checkinRecords(myId, max(days, 7)),
        pb.collection('instruments').getFullList(filter: 'active = true', sort: 'kind,name'),
      ]).timeout(const Duration(seconds: 30));
      final exercises = r[2].where((x) => x.getStringValue('kind') != 'questionnaire').toList();
      if (!kIsWeb) {
        Map<String, dynamic> j(RecordModel x) => {...x.data, 'id': x.id};
        final copy = {
          'at': DateTime.now().millisecondsSinceEpoch,
          'pending': r[0].map(j).toList(),
          // the week's moods for the home screen: no notes kept on the phone
          'recent': r[1].map((x) => {...j(x), 'note': ''}).toList(),
          'instruments': exercises.map(j).toList(),
        };
        try {
          await _storage.write(key: _homeKey, value: jsonEncode(copy));
        } catch (_) {}
      }
      return _home(r[0], r[1], exercises, null, days);
    } catch (e) {
      if (kIsWeb || !isUnreachable(e)) rethrow;
      Map<String, dynamic>? copy;
      try {
        final raw = await _storage.read(key: _homeKey);
        if (raw != null) copy = asMap(jsonDecode(raw));
      } catch (_) {}
      if (copy == null) rethrow;
      final Map<String, dynamic> saved = copy;
      List<RecordModel> recs(String k) => asList(saved[k]).map((x) => RecordModel.fromJson(asMap(x))).toList();
      return _home(recs('pending'), recs('recent'), recs('instruments'), fromMs(saved['at']) ?? DateTime.now(), days);
    }
  }

  PatientHomeData _home(List<RecordModel> pending, List<RecordModel> recent, List<RecordModel> instruments, DateTime? offlineSince, int days) {
    final waiting = outbox.items;
    final answered = waiting.where((i) => i.kind == 'questionnaire' || i.kind == 'exercise').map((i) => i.target).toSet();
    final since = DateTime.now().subtract(Duration(days: days));
    final kept = waiting.where((i) => i.kind == 'checkin').map((i) => Checkin(
          '',
          DateTime.fromMillisecondsSinceEpoch(i.at),
          (i.body['mood'] as num?)?.toInt() ?? 0,
          (i.body['anxiety'] as num?)?.toInt() ?? 0,
          (i.body['sleep'] as num?)?.toInt() ?? 0,
          (i.body['energy'] as num?)?.toInt() ?? 0,
          '',
        ));
    final checkins = [...kept, ...recent.map(Checkin.fromRecord)].where((c) => c.created.isAfter(since)).toList()
      ..sort((a, b) => b.created.compareTo(a.created));
    return PatientHomeData(
      pending: pending.map(Assignment.fromRecord).where((a) => a.available && !answered.contains(a.id)).toList(),
      recent: checkins,
      exercises: instruments.map(Instrument.fromRecord).where((i) => !i.isQuestionnaire && i.sendable).toList(),
      offlineSince: offlineSince,
    );
  }

  /// Signing out: what this phone kept for the account goes (unsent answers, the home screen's copy).
  Future<void> forgetPatientCopies() async {
    try {
      await outbox.clear();
    } catch (_) {}
    try {
      if (myId.isNotEmpty) await _storage.delete(key: _homeKey);
    } catch (_) {}
  }

  Future<List<Assignment>> myPending() async {
    final list = await pb.collection('assignments').getFullList(
          filter: pb.filter('patient = {:p} && status = "pending"', {'p': myId}),
          sort: '-created',
          expand: 'instrument',
        );
    return list.map(Assignment.fromRecord).where((a) => a.available).toList();
  }

  Future<bool> completeQuestionnaire(String assignmentId, Map<String, Object?> answers, {String title = 'Questionnaire'}) =>
      outbox.submit(OutboxItem(kind: 'questionnaire', id: OutboxItem.newId(), at: DateTime.now().millisecondsSinceEpoch, target: assignmentId, title: title, body: {'answers': answers}));

  Future<bool> completeExercise(String assignmentId, Map<String, Object?> result, {String title = 'Exercise'}) =>
      outbox.submit(OutboxItem(kind: 'exercise', id: OutboxItem.newId(), at: DateTime.now().millisecondsSinceEpoch, target: assignmentId, title: title, body: {'result': result}));

  Future<bool> selfStart(String instrumentId, Map<String, Object?> result, {String title = 'Exercise'}) =>
      outbox.submit(OutboxItem(kind: 'selfstart', id: OutboxItem.newId(), at: DateTime.now().millisecondsSinceEpoch, target: instrumentId, title: title, body: {'result': result}));

  Future<void> uploadBiometrics(List<Map<String, Object>> days,
      {required String platform, required String source, required String algorithm}) async {
    await pb.send('/api/steady/biometrics', method: 'POST', body: {
      'days': days,
      'platform': platform,
      'source': source,
      'algorithm': algorithm,
    });
  }

  /* ---------------- clinician ---------------- */

  Future<List<PatientSummary>> overview() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/overview');
    return asList(res['patients']).map((p) => PatientSummary.fromJson(asMap(p))).toList();
  }

  Future<PatientSummary> patientSummary(String patientId) async =>
      PatientSummary.fromJson(await pb.send<Map<String, dynamic>>(patientRoute(patientId, 'summary')));

  Future<List<RecordModel>> _checkinRecords(String patientId, int days) async {
    final since = DateTime.now().toUtc().subtract(Duration(days: days)).toIso8601String().replaceFirst('T', ' ');
    final res = await pb.collection('checkins').getList(
          perPage: 200,
          sort: '-created',
          filter: pb.filter('patient = {:p} && created >= {:s}', {'p': patientId, 's': since}),
        );
    return res.items;
  }

  /// Newest answered first (one that waited on a phone arrives after later ones).
  Future<List<Checkin>> checkinsFor(String patientId, {int days = 14}) async =>
      (await _checkinRecords(patientId, days)).map(Checkin.fromRecord).toList()..sort((a, b) => b.created.compareTo(a.created));

  Future<List<Assignment>> assignmentsFor(String patientId) async {
    final res = await pb.collection('assignments').getList(
          perPage: 60,
          sort: '-created',
          expand: 'instrument',
          filter: pb.filter('patient = {:p} && status != "cancelled"', {'p': patientId}),
        );
    return res.items.map(Assignment.fromRecord).toList();
  }

  Future<Assignment> assignment(String id) async =>
      Assignment.fromRecord(await pb.collection('assignments').getOne(id, expand: 'instrument'));

  /// Daily watch values and the patient's own usual range. Dates are YYYY-MM-DD.
  Future<Biometrics> patientBiometrics(String patientId, {String? from, String? to}) async {
    final res = await pb.send<Map<String, dynamic>>(patientRoute(patientId, 'biometrics'), query: {
      'from': ?from,
      'to': ?to,
    });
    return Biometrics.fromJson(res);
  }

  /// The signed-in patient's own watch data (1.2.4), the same as their clinician sees.
  Future<Biometrics> myBiometrics({String? from, String? to}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/biometrics', query: {
      'from': ?from,
      'to': ?to,
    });
    return Biometrics.fromJson(res);
  }

  /// [schedule]: a time of day or a custom frequency (1.5); null reaches them as soon as it's sent.
  Future<void> assign({required String patientId, required String instrumentId, String note = '', String repeat = 'once', Schedule? schedule}) async {
    await pb.collection('assignments').create(body: {
      'patient': patientId,
      'clinician': myId,
      'instrument': instrumentId,
      'note': note,
      'repeat': schedule?.repeatName ?? repeat,
      if (schedule != null) 'schedule': schedule.toJson(),
    });
  }

  /// When a waiting questionnaire or exercise reaches the patient (null: now, repeating [repeat]
  /// as before).
  Future<void> setAssignmentSchedule(String id, Schedule? schedule, {String? repeat}) =>
      pb.send('/api/steady/assignments/$id/schedule', method: 'POST', body: {'schedule': schedule?.toJson(), 'repeat': ?repeat});

  Future<void> cancelAssignment(String id) => pb.send('/api/steady/assignments/$id/cancel', method: 'POST');

  Future<({String code, DateTime expires})> createInvite(String label) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/invites', method: 'POST', body: {'label': label});
    return (code: '${res['code']}', expires: fromMs(res['expiresAt']) ?? DateTime.now());
  }

  bool get isServerAdmin => me?.getBoolValue('serverAdmin') ?? false;

  /// Who may check for and install server updates (the server checks the same).
  bool get canUpdate => isServerAdmin || isMaster || isSupport;

  /// Who sees the server's health: as above, plus the practice admin.
  bool get canSeeHealth => canUpdate || role == 'admin';

  /// The master clinician and the practice admin: the practice's people, the audit report.
  bool get isManager => isMaster || role == 'admin';

  /// This app's version (and, for patients, whether watch data can still be read).
  Future<String> reportApp({required String build, required String platform, String health = ''}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/app',
        method: 'POST', body: {'build': build, 'platform': platform, if (health.isNotEmpty) 'health': health});
    return '${res['serverBuild'] ?? ''}';
  }

  /// Opening the community: the address of its sign-in bridge, with a short note from this server
  /// saying who is signed in (clinicians, practice admins and OpenWorks support;
  /// server/pb_hooks/steady_community.pb.js).
  Future<String> communitySignIn() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/community/sign-in', method: 'POST');
    final url = '${res['url'] ?? ''}';
    if (!isForumAddress(url)) throw const FormatException("The community's sign-in isn't set up right. Please tell OpenWorks IT.");
    return url;
  }

  /// Asks a patient to reconnect their watch (their clinician, the master clinician, reception).
  Future<void> remindWatch(String patientId) => pb.send('/api/steady/patients/$patientId/remind-watch', method: 'POST');

  /// OpenWorks support: the practice's staff (no patients), and the server's current build.
  Future<({List<Person> staff, String serverBuild})> supportStaff() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/support/staff');
    return (staff: asList(res['staff']).map((p) => Person.fromJson(asMap(p))).toList(), serverBuild: '${res['serverBuild'] ?? ''}');
  }

  /// The audit report: who opened or changed what (master clinician, practice admin).
  Future<({List<AuditRow> rows, bool truncated})> audit({int days = 30, String? patientId, String? actorId}) async {
    final res = await confirmed(() => pb.send<Map<String, dynamic>>('/api/steady/audit',
        query: {'days': '$days', 'patient': ?patientId, 'actor': ?actorId}));
    return (rows: asList(res['rows']).map((r) => AuditRow.fromJson(asMap(r))).toList(), truncated: res['truncated'] == true);
  }

  /* ---------------- the practice (master clinician, administrator) ---------------- */

  /// A temporary password for someone; they must choose their own at next sign-in.
  /// A temporary password for someone, and the (masked) address a finishing code was emailed to
  /// when the patient must confirm it themselves (empty otherwise).
  Future<({String password, String emailed})> resetPassword(String userId, {bool twoStep = false}) async {
    final res = await confirmed(() => pb.send<Map<String, dynamic>>('/api/steady/people/$userId/reset-password',
        method: 'POST', body: {'twoStep': twoStep}));
    return (password: '${res['temporaryPassword']}', emailed: '${res['emailed'] ?? ''}');
  }

  Future<({List<Person> patients, List<Person> clinicians, List<Person> admins, String serverBuild})> people() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/admin/people');
    List<Person> list(Object? v) => asList(v).map((p) => Person.fromJson(asMap(p))).toList();
    return (
      patients: list(res['patients']),
      clinicians: list(res['clinicians']),
      admins: list(res['admins']),
      serverBuild: '${res['serverBuild'] ?? ''}',
    );
  }

  /// The master clinician puts a staff member in Steady Community, or takes them out.
  Future<Person> setCommunity(String userId, bool on) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/practice/community', method: 'POST', body: {'user': userId, 'on': on});
    return Person.fromJson(res);
  }

  /// Active clinicians (names only).
  Future<List<({String id, String name, bool you})>> clinicians() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/clinicians');
    return asList(res['clinicians']).map((raw) {
      final j = asMap(raw);
      return (id: '${j['id']}', name: '${j['name']}', you: j['you'] == true);
    }).toList();
  }

  Future<({String code, DateTime expires})> createInviteFor(String clinicianId, String label) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/admin/invites',
        method: 'POST', body: {'label': label, 'clinician': clinicianId});
    return (code: '${res['code']}', expires: fromMs(res['expiresAt']) ?? DateTime.now());
  }

  Future<void> reassignPatient(String patientId, String clinicianId) =>
      pb.send('/api/steady/admin/patients/$patientId/reassign', method: 'POST', body: {'clinician': clinicianId});

  Future<void> setActive(String userId, bool active) =>
      confirmed(() => pb.send('/api/steady/admin/people/$userId/active', method: 'POST', body: {'active': active}));

  /// role: clinician | admin. Returns the temporary password.
  Future<String> createStaff({required String role, required String name, required String email}) async {
    final res = await confirmed(() => pb.send<Map<String, dynamic>>('/api/steady/admin/people',
        method: 'POST', body: {'role': role, 'name': name, 'email': email}));
    return '${res['temporaryPassword']}';
  }

  /* ---------------- sharing and exports ---------------- */

  Future<List<({String id, String name, bool shared})>> sharing(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/sharing');
    return asList(res['colleagues']).map((raw) {
      final j = asMap(raw);
      return (id: '${j['id']}', name: '${j['name']}', shared: j['shared'] == true);
    }).toList();
  }

  Future<void> share(String patientId, String clinicianId, bool shared) =>
      pb.send('/api/steady/patients/$patientId/share', method: 'POST', body: {'clinician': clinicianId, 'shared': shared});

  /* ---------------- looking after a patient ---------------- */

  Future<List<Note>> patientNotes(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/notes');
    return asList(res['notes']).map((n) => Note.fromJson(asMap(n))).toList();
  }

  Future<void> addNote(String patientId, String text) =>
      pb.send('/api/steady/patients/$patientId/notes', method: 'POST', body: {'text': text});

  /// status: '' (seeing them), 'stable' or 'archived'.
  /// The patient's ID number as the clinician's screens show it (kind and last four), or null.
  Future<PatientIdNumber?> idNumber(String patientId) async => (await idNumberOnFile(patientId)).number;

  /// The ID number on file, and whether this clinician is the one who adds it (their own patient)
  /// or a colleague the patient is shared with.
  Future<({PatientIdNumber? number, bool own})> idNumberOnFile(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/id-number');
    return (number: res['idNumber'] is Map ? PatientIdNumber.fromJson(asMap(res['idNumber'])) : null, own: res['own'] != false);
  }

  /// kind: "sa" (South African ID, checked by the server) or "passport" (passport or other ID).
  Future<PatientIdNumber?> setIdNumber(String patientId, {required String kind, required String number}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/id-number',
        method: 'POST', body: {'kind': kind, 'number': number});
    return res['idNumber'] is Map ? PatientIdNumber.fromJson(asMap(res['idNumber'])) : null;
  }

  /// The patient's daily check-in reminder and how often they've checked in lately.
  Future<PatientReminder> reminder(String patientId) async =>
      PatientReminder.fromJson(await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/reminder'));

  /// [at]: "HH:MM" in the patient's own time, or empty to switch it off.
  Future<PatientReminder> setReminder(String patientId, String at) async => PatientReminder.fromJson(
      await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/reminder', method: 'POST', body: {'at': at}));

  Future<void> setCareStatus(String patientId, String status) =>
      pb.send('/api/steady/patients/$patientId/care', method: 'POST', body: {'status': status});

  Future<List<({String id, String name, DateTime? archivedAt})>> archivedPatients() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients-archived');
    return asList(res['patients']).map((raw) {
      final j = asMap(raw);
      return (id: '${j['id']}', name: '${j['name'] ?? ''}', archivedAt: fromMs(j['archivedAt']));
    }).toList();
  }

  /// Switch a RADR domain (sleep, circadian, activity, cardiac) off or on for one patient.
  Future<void> setRadrExclusion(String patientId, String domain, bool excluded, {String reason = ''}) =>
      pb.send('/api/steady/patients/$patientId/radr-exclusions',
          method: 'POST', body: {'domain': domain, 'excluded': excluded, 'reason': reason});

  /// Starts a patient's RADR baseline again from [from] (with why), or, with null, goes back to
  /// all their data. Returns the first day RADR can rate again.
  Future<DateTime?> setRadrBaseline(String patientId, DateTime? from, {String reason = ''}) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$patientId/radr-baseline', method: 'POST', body: {
      'from': from == null ? '' : '${from.year}-${'${from.month}'.padLeft(2, '0')}-${'${from.day}'.padLeft(2, '0')}',
      'reason': reason,
    });
    return DateTime.tryParse('${res['ratedAgainFrom'] ?? ''}');
  }

  Future<void> reviewFlag(String patientId, Flag flag, String note) => pb.send('/api/steady/patients/$patientId/flags/review',
      method: 'POST', body: {'key': flag.key, 'label': flag.label, 'note': note});

  /// RADR: daily domain scores against the patient's own normal, to improve care (radr_tab.dart).
  Future<Map<String, dynamic>> radr(String patientId, {int days = 56}) =>
      pb.send<Map<String, dynamic>>(patientRoute(patientId, 'radr'), query: {'days': '$days'});

  /// One RADR day explained, with the data behind it (default: the latest rated day).
  Future<Map<String, dynamic>> radrExplain(String patientId, {String? day}) =>
      pb.send<Map<String, dynamic>>(patientRoute(patientId, 'radr/explain', linked: 'radr-explain'), query: {'day': ?day});

  /// Marks a RADR flag on the latest day as reviewed: who and when, with an optional note.
  Future<void> reviewRadr(String patientId, String key, String note) =>
      pb.send('/api/steady/patients/$patientId/radr/review', method: 'POST', body: {'key': key, 'note': note});

  /* ---------------- daily start ---------------- */

  /// Words of encouragement: the clinician's own (for their patients), or a clinician's list.
  Future<List<({String id, String text, String author, bool active})>> quotes() async {
    final list = await pb.collection('quotes').getFullList(sort: '-created');
    return list
        .map((r) => (id: r.id, text: r.getStringValue('text'), author: r.getStringValue('author'), active: r.getBoolValue('active')))
        .toList();
  }

  Future<void> addQuote(String text, {String author = ''}) =>
      pb.collection('quotes').create(body: {'text': text, 'author': author, 'active': true, 'createdBy': myId});

  Future<void> setQuoteActive(String id, bool active) => pb.collection('quotes').update(id, body: {'active': active});

  Future<void> deleteQuote(String id) => pb.collection('quotes').delete(id);

  /// One patient's whole record (or a date range), for a PDF or Excel export: a patient of this
  /// practice (their own clinician's or a colleague's), or one at another practice (read from
  /// there, logged at both).
  /// (lock=1: this app locks the file, so the server hands it the record; older apps get no export)
  Future<Map<String, dynamic>> exportPatient(String patientId, {String? from, String? to}) =>
      confirmed(() => pb.send<Map<String, dynamic>>(patientRoute(patientId, 'export'), query: {'from': ?from, 'to': ?to, 'lock': '1'}));

  /// This clinician's last Heidi-ready export of the patient, or null (for offering "since the
  /// last export"). Each clinician has their own series.
  Future<Map<String, dynamic>?> lastHeidiExport(String patientId) async {
    final res = await pb.send<Map<String, dynamic>>(patientRoute(patientId, 'heidi-export'));
    return res['last'] is Map ? asMap(res['last']) : null;
  }

  /// After saving a Heidi-ready export: what it covered (kind: since | all; days YYYY-MM-DD).
  Future<void> markHeidiExport(String patientId, {required String kind, required String from, required String to}) => isLinkedPatient(patientId)
      ? pb.send('/api/steady/linked/${patientId.substring(5)}/act',
          method: 'POST', body: {'action': 'heidi-mark', 'kind': kind, 'from': from, 'to': to})
      : pb.send('/api/steady/patients/$patientId/heidi-export', method: 'POST', body: {'kind': kind, 'from': from, 'to': to});

  /// All of this clinician's own patients.
  /// (lock=1: this app locks the file, so the server hands it the record; older apps get no export)
  Future<Map<String, dynamic>> exportAll() => confirmed(() => pb.send<Map<String, dynamic>>('/api/steady/export', query: {'lock': '1'}));

  /// Server and updates (server admins): status from deploy/ctl/steady-ctl.sh.
  Future<Map<String, dynamic>> systemStatus() => pb.send<Map<String, dynamic>>('/api/steady/system');

  /// How the server is coping (master clinician and administrators): see ServerHealthCard.
  /* ---------------- feedback (staff) ---------------- */

  Future<void> sendFeedback({
    required String kind,
    required String message,
    required String screen,
    required DateTime pressedAt,
    required List<Map<String, dynamic>> trail,
    required Map<String, dynamic> client,
    Uint8List? screenshot,
    bool screenshotBlurred = true,
  }) =>
      pb.send(
        '/api/steady/feedback',
        method: 'POST',
        body: {
          'kind': kind,
          'message': message,
          'screen': screen,
          'pressedAt': pressedAt.toUtc().toIso8601String(),
          'trail': jsonEncode(trail),
          'client': jsonEncode(client),
          'screenshotMasked': screenshotBlurred ? 'true' : 'false',
        },
        files: [if (screenshot != null) http.MultipartFile.fromBytes('screenshot', screenshot, filename: 'screenshot.png')],
      );

  /// status: open, done or all. OpenWorks support gets the full reports ([full]); the
  /// practice's staff get tickets (what, who, when, status).
  Future<({List<Map<String, dynamic>> items, bool full})> feedbackList(String status) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/feedback', query: {'status': status});
    return (
      items: ((res['items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList(),
      full: res['full'] == true,
    );
  }

  Future<Map<String, dynamic>> feedbackGet(String id) => pb.send<Map<String, dynamic>>('/api/steady/feedback/$id');

  Future<void> feedbackSetStatus(String id, String status, String note) =>
      pb.send('/api/steady/feedback/$id', method: 'PATCH', body: {'status': status, 'note': note});

  Future<Uint8List?> feedbackScreenshot(String id) async {
    final client = pb.httpClientFactory();
    try {
      final res = await client.get(Uri.parse(serverAddress('/api/steady/feedback/$id/screenshot')), headers: {'Authorization': pb.authStore.token});
      return res.statusCode == 200 ? res.bodyBytes : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> serverHealth() => pb.send<Map<String, dynamic>>('/api/steady/health', query: {'hours': 24});

  /// Asks the server to 'check' for or install an 'update'.
  Future<void> systemRequest(String action) =>
      pb.send('/api/steady/system/request', method: 'POST', body: {'action': action});

  /// Renames a patient on the clinician's screens; returns the name now shown.
  Future<String> setPatientLabel(String id, String label) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/patients/$id/label', method: 'POST', body: {'label': label});
    return '${res['name'] ?? label}';
  }

  Future<void> deactivatePatient(String id) => pb.send('/api/steady/patients/$id/deactivate', method: 'POST');

  /// The patient's own request to delete their account (the practice carries it out).
  String _deletionAskedBy = '';
  DateTime? _deletionAskedAt;
  DateTime? get deletionRequestedAt =>
      (_deletionAskedBy == myId ? _deletionAskedAt : null) ?? DateTime.tryParse(me?.getStringValue('deletionRequestedAt') ?? '')?.toLocal();
  Future<({DateTime requestedAt, int days})> requestAccountDeletion(String password) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/me/delete-request', method: 'POST', body: {'password': password});
    final at = fromMs(res['requestedAt']) ?? DateTime.now();
    _deletionAskedBy = myId;
    _deletionAskedAt = at;
    return (requestedAt: at, days: (res['days'] as num?)?.toInt() ?? 30);
  }

  /// Deletes a patient's account and everything Steady holds about them (after they asked).
  Future<void> deletePatientAccount(String id) => confirmed(() => pb.send('/api/steady/patients/$id/delete-account', method: 'POST'));

  Future<String> createInstrument(Map<String, dynamic> definition) async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/instruments', method: 'POST', body: {'definition': definition});
    return '${res['id']}';
  }

  Future<void> updateInstrument(String id, Map<String, dynamic> definition) =>
      pb.send('/api/steady/instruments/$id', method: 'PUT', body: {'definition': definition});

  Future<void> archiveInstrument(String id) => pb.send('/api/steady/instruments/$id/archive', method: 'POST');

  Future<void> confirmLicence(String id) =>
      pb.send('/api/steady/instruments/$id/licence', method: 'POST', body: {'confirm': true});

  /// format: steady | fhir | reproschema
  Future<Map<String, dynamic>> importInstrument({
    required String format,
    Map<String, dynamic>? data,
    String? activity,
    bool ownWork = false,
  }) =>
      pb.send<Map<String, dynamic>>('/api/steady/instruments/import', method: 'POST', body: {
        'format': format,
        'data': ?data,
        'activity': ?activity,
        'ownWork': ownWork,
      });

  Future<List<({String activity, String label, String status, bool imported})>> reproCatalog() async {
    final res = await pb.send<Map<String, dynamic>>('/api/steady/reproschema/catalog');
    return asList(res['items']).map((raw) {
      final j = asMap(raw);
      return (
        activity: '${j['activity']}',
        label: '${j['label']}',
        status: '${j['status']}',
        imported: j['imported'] == true,
      );
    }).toList();
  }
}

/// Adds this device's key to requests to its own Steady server (X-Steady-Device), never to
/// anywhere else: the server ties "confirm it's you" to the device it was given on.
class _DeviceKeyClient extends http.BaseClient {
  final http.Client _inner;
  _DeviceKeyClient(this._inner);
  static String? key;
  static String host = '';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final k = key;
    if (k != null && host.isNotEmpty && request.url.host == host) request.headers['X-Steady-Device'] = k;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// What the patient's home screen shows ([Api.patientHome]).
class PatientHomeData {
  final List<Assignment> pending;
  final List<Checkin> recent;
  final List<Instrument> exercises;

  /// When the practice couldn't be reached: when the copy shown was kept. Null: fresh.
  final DateTime? offlineSince;
  const PatientHomeData({required this.pending, required this.recent, required this.exercises, this.offlineSince});
}

class _SecureOutboxStore implements OutboxStore {
  final FlutterSecureStorage storage;
  _SecureOutboxStore(this.storage);
  @override
  Future<String?> read(String key) => storage.read(key: key);
  @override
  Future<void> write(String key, String? value) => value == null ? storage.delete(key: key) : storage.write(key: key, value: value);
}
