import 'dart:async';

/// The signed-in person on this device.
class Account {
  const Account({required this.userId, required this.homeserver, this.displayName, this.deviceId = ''});
  final String userId;
  final String homeserver;
  final String? displayName;
  final String deviceId;

  /// "@aina:north.example.com" becomes "aina".
  String get shortName => userId.startsWith('@') ? userId.substring(1).split(':').first : userId;
  String get name => (displayName == null || displayName!.trim().isEmpty) ? shortName : displayName!;
  String get serverName => userId.contains(':') ? userId.split(':').sublist(1).join(':') : homeserver;
}

class SignInWay {
  const SignInWay({required this.id, required this.name});
  final String id;
  final String name;
}

/// What a team server said when we asked how to sign in.
class ServerInfo {
  const ServerInfo({required this.address, required this.name, this.password = false, this.browser = const []});
  final String address;
  final String name;

  /// Name and password sign-in is on (test servers).
  final bool password;

  /// Sign-in through the team's sign-in server in the browser (passkeys).
  final List<SignInWay> browser;
}

/// How much this device is trusted with the encrypted chats.
enum DeviceTrust {
  /// The first device of this account. A new recovery key is made.
  firstDevice,

  /// The account has other devices. This one must be checked first.
  needsCheck,

  /// Already checked.
  trusted,
}

/// Does this account have a recovery key?
enum RecoveryKeyState {
  /// Not known yet (still loading).
  unknown,

  /// No recovery key was ever made for this account.
  disabled,

  /// A recovery key exists and this device has all it opens.
  enabled,

  /// A recovery key exists, but it was not used on this device yet.
  incomplete,
}

class CheckSymbol {
  const CheckSymbol(this.symbol, [this.label = '']);
  final String symbol;
  final String label;
}

sealed class DeviceCheckEvent {
  const DeviceCheckEvent();
}

class CheckWaiting extends DeviceCheckEvent {
  const CheckWaiting();
}

class CheckCode extends DeviceCheckEvent {
  const CheckCode(this.symbols);
  final List<CheckSymbol> symbols;
}

class CheckDone extends DeviceCheckEvent {
  const CheckDone();
}

class CheckStopped extends DeviceCheckEvent {
  const CheckStopped(this.reason);
  final String reason;
}

/// A problem the person can read and act on.
class AuthProblem implements Exception {
  const AuthProblem(this.message, {this.code});
  final String message;

  /// A short machine name from the core, like "BackupExists". May be null.
  final String? code;
  @override
  String toString() => message;
}

/// Everything sign-in needs. The real one talks to the Rust core.
abstract class AuthBackend {
  /// Brings back the last session on this device, if there is one.
  Future<Account?> restore();
  Future<ServerInfo> lookup(String address);
  Future<Account> signInWithPassword(String address, String name, String password);
  Future<Account> createAccount(String address, String name, String password, String signUpCode);
  Future<Account> signInWithBrowser(String address, {String? wayId});
  Future<DeviceTrust> deviceTrust();

  /// Whether the account has a recovery key. What is known now comes first.
  Stream<RecoveryKeyState> watchRecoveryKey();

  /// Turns on backup and returns the new recovery key.
  Future<String> createRecoveryKey();
  Future<void> useRecoveryKey(String key);

  /// Starts a check with another signed-in device.
  Stream<DeviceCheckEvent> startDeviceCheck();
  Future<void> answerDeviceCheck({required bool match});
  Future<void> signOut();
}

/// Sample backend: no network. Used for screenshots, tests and "look around".
class DemoAuthBackend implements AuthBackend {
  DemoAuthBackend({
    this.trust = DeviceTrust.firstDevice,
    this.delay = const Duration(milliseconds: 450),
    this.passwordServer = false,
    RecoveryKeyState recoveryKey = RecoveryKeyState.enabled,
    this.recoveryKeyProblem,
  }) : _recoveryKey = recoveryKey;

  final DeviceTrust trust;
  final Duration delay;
  final bool passwordServer;

  /// If set, making a recovery key fails with this.
  final AuthProblem? recoveryKeyProblem;
  RecoveryKeyState _recoveryKey;
  final _recoveryKeyWatchers = <StreamController<RecoveryKeyState>>{};
  StreamController<DeviceCheckEvent>? _check;

  static const demoAccount = Account(userId: '@aina:north.example.com', homeserver: 'https://north.example.com', displayName: 'Aina Rahman', deviceId: 'DEMO');

  @override
  Future<Account?> restore() async => null;

  @override
  Future<ServerInfo> lookup(String address) async {
    await Future<void>.delayed(delay);
    final host = address.replaceFirst(RegExp(r'^https?://'), '').split('/').first;
    if (!host.contains('.') && !host.startsWith('localhost')) throw const AuthProblem('No team server at this address.');
    final first = host.split('.').first;
    return ServerInfo(
      address: address,
      name: host == 'north.example.com' ? 'North Studio' : first[0].toUpperCase() + first.substring(1),
      password: passwordServer,
      browser: passwordServer ? const [] : const [SignInWay(id: 'passkey', name: 'Passkey')],
    );
  }

  @override
  Future<Account> signInWithBrowser(String address, {String? wayId}) async {
    await Future<void>.delayed(delay * 2);
    return demoAccount;
  }

  @override
  Future<Account> signInWithPassword(String address, String name, String password) async {
    await Future<void>.delayed(delay);
    if (password.isEmpty) throw const AuthProblem('Wrong name or password.');
    return demoAccount;
  }

  @override
  Future<Account> createAccount(String address, String name, String password, String signUpCode) async {
    await Future<void>.delayed(delay);
    return demoAccount;
  }

  @override
  Future<DeviceTrust> deviceTrust() async => trust;

  @override
  Stream<RecoveryKeyState> watchRecoveryKey() {
    late final StreamController<RecoveryKeyState> out;
    out = StreamController<RecoveryKeyState>(
      onListen: () {
        out.add(_recoveryKey);
        _recoveryKeyWatchers.add(out);
      },
      onCancel: () => _recoveryKeyWatchers.remove(out),
    );
    return out.stream;
  }

  @override
  Future<String> createRecoveryKey() async {
    await Future<void>.delayed(delay);
    if (recoveryKeyProblem != null) throw recoveryKeyProblem!;
    _recoveryKey = RecoveryKeyState.enabled;
    for (final w in _recoveryKeyWatchers) {
      w.add(_recoveryKey);
    }
    return '4mT8 Kq2x 9bRw Zc5n';
  }

  @override
  Future<void> useRecoveryKey(String key) async {
    await Future<void>.delayed(delay);
    if (key.replaceAll(' ', '').length < 12) throw const AuthProblem('That key is not right. Check it and try again.');
  }

  @override
  Stream<DeviceCheckEvent> startDeviceCheck() {
    final c = _check = StreamController<DeviceCheckEvent>();
    c.add(const CheckWaiting());
    Future<void>.delayed(delay, () {
      if (!c.isClosed) c.add(const CheckCode([CheckSymbol('47'), CheckSymbol('12'), CheckSymbol('86')]));
    });
    return c.stream;
  }

  @override
  Future<void> answerDeviceCheck({required bool match}) async {
    await Future<void>.delayed(delay);
    _check?.add(match ? const CheckDone() : const CheckStopped('The numbers did not match.'));
    await _check?.close();
  }

  @override
  Future<void> signOut() async {}
}
