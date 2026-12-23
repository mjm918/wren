import 'core_streams.dart';
import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import '../features/signin/auth_backend.dart';
import '../src/rust/api/core.dart' as rust;

/// Turns what the person typed into an address the core can use.
/// A bare "localhost:8009" becomes "http://localhost:8009" (no TLS on a test server).
String normalizeTeamAddress(String typed) {
  final a = typed.trim().replaceFirst(RegExp(r'/+$'), '');
  if (a.contains('://')) return a;
  final host = a.split('/').first.split(':').first.toLowerCase();
  final local = host == 'localhost' || host == '127.0.0.1' || a.startsWith('[::1]') || host.endsWith('.localhost');
  return local ? 'http://$a' : a;
}

/// "north.example.com" becomes "North".
String teamNameFromAddress(String address) {
  final host = address.replaceFirst(RegExp(r'^https?://'), '').split('/').first.split(':').first;
  final parts = host.split('.');
  final skip = {'matrix', 'chat', 'team', 'wren', 'www'};
  final word = parts.firstWhere((p) => !skip.contains(p), orElse: () => parts.first);
  if (word.isEmpty) return host;
  return word[0].toUpperCase() + word.substring(1);
}

Account accountFromRust(rust.Account a) => Account(userId: a.userId, homeserver: a.homeserver, displayName: a.displayName, deviceId: a.deviceId);

AuthProblem _problem(Object e) => e is rust.Failure ? AuthProblem(e.message, code: e.kind) : const AuthProblem('Something went wrong. Try again.');

/// Sign-in that talks to the team's server through the Rust core.
class MatrixAuthBackend implements AuthBackend {
  MatrixAuthBackend({this.openUrl});

  /// Opens the sign-in page. Tests pass their own; the app uses the browser.
  final Future<void> Function(String url)? openUrl;

  String? _flow;
  StreamSubscription<rust.VerificationEvent>? _events;
  StreamController<DeviceCheckEvent>? _check;

  Future<T> _run<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on Object catch (e) {
      throw _problem(e);
    }
  }

  @override
  Future<Account?> restore() => _run(() async {
    final a = await rust.restore();
    return a == null ? null : accountFromRust(a);
  });

  @override
  Future<ServerInfo> lookup(String address) => _run(() async {
    final server = normalizeTeamAddress(address);
    final m = await rust.loginMethods(homeserver: server);
    final ways = [for (final p in m.ssoProviders) SignInWay(id: p.id, name: p.name)];
    if (m.sso && ways.isEmpty) ways.add(const SignInWay(id: '', name: 'Team sign-in'));
    return ServerInfo(address: server, name: teamNameFromAddress(server), password: m.password, browser: ways);
  });

  @override
  Future<Account> signInWithPassword(String address, String name, String password) =>
      _run(() async => accountFromRust(await rust.loginPassword(homeserver: address, username: name, password: password)));

  @override
  Future<Account> createAccount(String address, String name, String password, String signUpCode) =>
      _run(() async => accountFromRust(await rust.registerWithToken(homeserver: address, username: name, password: password, registrationToken: signUpCode)));

  @override
  Future<Account> signInWithBrowser(String address, {String? wayId}) => _run(() async {
    final a = await rust.ssoLogin(
      homeserver: address,
      idpId: (wayId == null || wayId.isEmpty) ? null : wayId,
      openUrl: (url) async {
        final open = openUrl;
        if (open != null) return open(url);
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      },
    );
    return accountFromRust(a);
  });

  /// The first value of [s] that passes [ready], or null after [wait].
  Future<T?> _first<T>(Stream<T> s, bool Function(T) ready, Duration wait) async {
    try {
      return await s.firstWhere(ready).timeout(wait);
    } on Object {
      return null;
    }
  }

  @override
  Future<DeviceTrust> deviceTrust() async {
    const wait = Duration(seconds: 12);
    final results = await Future.wait([
      _first(rust.watchVerificationState().quick, (s) => s != rust.VerificationState.unknown, wait),
      _first(rust.watchRecoveryState().quick, (s) => s != rust.RecoveryState.unknown, wait),
    ]);
    final v = results[0] as rust.VerificationState?;
    final r = results[1] as rust.RecoveryState?;
    // No backup on the account yet: this is its first device. It still needs a
    // recovery key, even though a new account trusts its own first device.
    if (r == rust.RecoveryState.disabled) return DeviceTrust.firstDevice;
    if (v == rust.VerificationState.verified) return DeviceTrust.trusted;
    return DeviceTrust.needsCheck;
  }

  @override
  Stream<RecoveryKeyState> watchRecoveryKey() => rust.watchRecoveryState().quick.map(
        (s) => switch (s) {
          rust.RecoveryState.unknown => RecoveryKeyState.unknown,
          rust.RecoveryState.disabled => RecoveryKeyState.disabled,
          rust.RecoveryState.enabled => RecoveryKeyState.enabled,
          rust.RecoveryState.incomplete => RecoveryKeyState.incomplete,
        },
      );

  @override
  Future<String> createRecoveryKey() => _run(rust.enableRecovery);

  @override
  Future<void> useRecoveryKey(String key) => _run(() => rust.recover(recoveryKey: key));

  @override
  Stream<DeviceCheckEvent> startDeviceCheck() {
    _events?.cancel();
    _check?.close();
    final out = _check = StreamController<DeviceCheckEvent>();
    out.add(const CheckWaiting());

    _events = rust.watchVerificationEvents().quick.listen((e) {
      if (out.isClosed) return;
      switch (e) {
        case rust.VerificationEvent_Requested():
          break;
        case rust.VerificationEvent_Emojis(:final flowId, :final emojis):
          if (_flow == null || flowId == _flow) {
            _flow = flowId;
            out.add(CheckCode([for (final m in emojis) CheckSymbol(m.symbol, m.description)]));
          }
        case rust.VerificationEvent_Done(:final flowId):
          if (flowId == _flow) {
            out.add(const CheckDone());
            out.close();
          }
        case rust.VerificationEvent_Cancelled(:final flowId, :final reason):
          if (flowId == _flow) out.add(CheckStopped(reason.isEmpty ? 'The check was stopped. Try again.' : reason));
      }
    });

    rust.requestSelfVerification().then(
      (id) => _flow = id,
      onError: (Object e) {
        if (!out.isClosed) out.add(CheckStopped(_problem(e).message));
      },
    );

    out.onCancel = () => _events?.cancel();
    return out.stream;
  }

  @override
  Future<void> answerDeviceCheck({required bool match}) => _run(() async {
    final flow = _flow;
    if (flow == null) throw const AuthProblem('The check has not started yet.');
    if (match) {
      await rust.confirmEmojis(flowId: flow);
    } else {
      await rust.cancelVerification(flowId: flow);
    }
  });

  @override
  Future<void> signOut() => _run(() async {
    await _events?.cancel();
    _flow = null;
    await rust.logout();
  });
}
