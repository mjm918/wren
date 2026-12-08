import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import 'auth_backend.dart';

/// The backend sign-in talks to. main() swaps in the real one.
final authBackendProvider = Provider<AuthBackend>((ref) => DemoAuthBackend());

/// Who is signed in. null shows the sign-in screens.
final sessionProvider = value<Account?>(null);

enum Lookup { idle, looking, found, failed }

class SignInState {
  const SignInState({
    this.step = 0,
    this.forward = true,
    this.address = '',
    this.lookup = Lookup.idle,
    this.server,
    this.lookupError,
    this.busy = false,
    this.error,
    this.account,
    this.signedIn = false,
    this.usePassword = false,
    this.createMode = false,
    this.trust,
    this.recoveryKey,
    this.keyCopied = false,
    this.checkWaiting = false,
    this.checkSymbols,
    this.typeKey = false,
  });

  /// 0 team, 1 sign in, 2 check this device, 3 connect AI.
  final int step;
  final bool forward;
  final String address;
  final Lookup lookup;
  final ServerInfo? server;
  final String? lookupError;
  final bool busy;
  final String? error;
  final Account? account;

  /// True for a moment after sign-in worked, to show the green tick.
  final bool signedIn;
  final bool usePassword;
  final bool createMode;
  final DeviceTrust? trust;
  final String? recoveryKey;
  final bool keyCopied;
  final bool checkWaiting;
  final List<CheckSymbol>? checkSymbols;

  /// The person picked "use my recovery key" instead of another device.
  final bool typeKey;

  bool get passwordMode => server != null && (server!.browser.isEmpty || (usePassword && server!.password));

  SignInState copyWith({
    int? step,
    bool? forward,
    String? address,
    Lookup? lookup,
    ServerInfo? server,
    String? lookupError,
    bool? busy,
    String? error,
    bool clearError = false,
    Account? account,
    bool? signedIn,
    bool? usePassword,
    bool? createMode,
    DeviceTrust? trust,
    String? recoveryKey,
    bool? keyCopied,
    bool? checkWaiting,
    List<CheckSymbol>? checkSymbols,
    bool clearCheck = false,
    bool? typeKey,
  }) =>
      SignInState(
        step: step ?? this.step,
        forward: forward ?? this.forward,
        address: address ?? this.address,
        lookup: lookup ?? this.lookup,
        server: server ?? this.server,
        lookupError: lookupError ?? this.lookupError,
        busy: busy ?? this.busy,
        error: clearError ? null : (error ?? this.error),
        account: account ?? this.account,
        signedIn: signedIn ?? this.signedIn,
        usePassword: usePassword ?? this.usePassword,
        createMode: createMode ?? this.createMode,
        trust: trust ?? this.trust,
        recoveryKey: recoveryKey ?? this.recoveryKey,
        keyCopied: keyCopied ?? this.keyCopied,
        checkWaiting: checkWaiting ?? this.checkWaiting,
        checkSymbols: clearCheck ? null : (checkSymbols ?? this.checkSymbols),
        typeKey: typeKey ?? this.typeKey,
      );
}

class SignInController extends Notifier<SignInState> {
  Timer? _debounce;
  int _lookupRun = 0;
  StreamSubscription<DeviceCheckEvent>? _check;

  @override
  SignInState build() {
    ref.onDispose(() {
      _debounce?.cancel();
      _check?.cancel();
    });
    return const SignInState();
  }

  AuthBackend get _auth => ref.read(authBackendProvider);

  String _say(Object e) => e is AuthProblem ? e.message : 'Something went wrong. Try again.';

  // Step 0: team address.

  void setAddress(String value) {
    final address = value.trim();
    _debounce?.cancel();
    _lookupRun++;
    if (address.isEmpty) {
      state = SignInState(address: address);
      return;
    }
    state = SignInState(address: address, lookup: Lookup.looking);
    _debounce = Timer(const Duration(milliseconds: 450), () => _lookup(address));
  }

  Future<void> _lookup(String address) async {
    final run = _lookupRun;
    try {
      final info = await _auth.lookup(address);
      if (run != _lookupRun || !ref.mounted) return;
      state = state.copyWith(lookup: Lookup.found, server: info);
    } on Object catch (e) {
      if (run != _lookupRun || !ref.mounted) return;
      state = state.copyWith(lookup: Lookup.failed, lookupError: e is AuthProblem ? e.message : 'Could not reach this address.');
    }
  }

  void continueFromTeam() {
    if (state.lookup == Lookup.found) state = state.copyWith(step: 1, forward: true, clearError: true);
  }

  void back() {
    if (state.busy) return;
    if (state.step == 1) state = state.copyWith(step: 0, forward: false, clearError: true);
  }

  // Step 1: sign in.

  void togglePassword() => state = state.copyWith(usePassword: !state.usePassword, clearError: true);
  void toggleCreate() => state = state.copyWith(createMode: !state.createMode, clearError: true);

  Future<void> _signIn(Future<Account> Function() run) async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final account = await run();
      if (!ref.mounted) return;
      state = state.copyWith(account: account, signedIn: true);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      if (!ref.mounted) return;
      await _enterDeviceStep();
    } on Object catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(busy: false, error: _say(e));
    }
  }

  Future<void> useBrowser() => _signIn(() => _auth.signInWithBrowser(state.server!.address, wayId: state.server!.browser.firstOrNull?.id));

  Future<void> usePassword(String name, String password, {String signUpCode = ''}) {
    if (name.trim().isEmpty || password.isEmpty) {
      state = state.copyWith(error: 'Type your name and password.');
      return Future.value();
    }
    return _signIn(() => state.createMode
        ? _auth.createAccount(state.server!.address, name.trim(), password, signUpCode.trim())
        : _auth.signInWithPassword(state.server!.address, name.trim(), password));
  }

  // Step 2: check this device.

  Future<void> _enterDeviceStep() async {
    final trust = await _auth.deviceTrust();
    if (!ref.mounted) return;
    if (trust == DeviceTrust.trusted) {
      state = state.copyWith(step: 3, forward: true, busy: false, trust: trust);
      return;
    }
    state = state.copyWith(step: 2, forward: true, busy: false, trust: trust);
    if (trust == DeviceTrust.firstDevice) {
      try {
        final key = await _auth.createRecoveryKey();
        if (ref.mounted) state = state.copyWith(recoveryKey: key);
      } on Object catch (e) {
        if (!ref.mounted) return;
        if (e is AuthProblem && e.code == 'BackupExists') {
          // The account has a backup after all, so this is not its first device.
          state = state.copyWith(trust: DeviceTrust.needsCheck);
          startCheck();
        } else {
          state = state.copyWith(error: _say(e));
        }
      }
    } else {
      startCheck();
    }
  }

  void markKeyCopied() => state = state.copyWith(keyCopied: true);

  void startCheck() {
    _check?.cancel();
    state = state.copyWith(checkWaiting: true, clearCheck: true, clearError: true, typeKey: false);
    _check = _auth.startDeviceCheck().listen((e) {
      switch (e) {
        case CheckWaiting():
          state = state.copyWith(checkWaiting: true);
        case CheckCode(:final symbols):
          state = state.copyWith(checkWaiting: false, checkSymbols: symbols);
        case CheckDone():
          state = state.copyWith(step: 3, forward: true, busy: false, trust: DeviceTrust.trusted);
        case CheckStopped(:final reason):
          state = state.copyWith(busy: false, checkWaiting: false, clearCheck: true, error: reason);
      }
    });
  }

  Future<void> answerCheck({required bool match}) async {
    if (state.busy || state.checkSymbols == null) return;
    state = state.copyWith(busy: true);
    try {
      await _auth.answerDeviceCheck(match: match);
    } on Object catch (e) {
      if (ref.mounted) state = state.copyWith(busy: false, error: _say(e));
    }
  }

  void showKeyEntry(bool show) => state = state.copyWith(typeKey: show, clearError: true);

  Future<void> useRecoveryKey(String key) async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    try {
      await _auth.useRecoveryKey(key.trim());
      if (!ref.mounted) return;
      unawaited(_check?.cancel());
      state = state.copyWith(step: 3, forward: true, busy: false, trust: DeviceTrust.trusted);
    } on Object catch (e) {
      if (ref.mounted) state = state.copyWith(busy: false, error: _say(e));
    }
  }

  void continueFromDevice() => state = state.copyWith(step: 3, forward: true, clearError: true);

  // Step 3: connect AI, then open the app.

  void finish() {
    final account = state.account;
    if (account != null) ref.read(sessionProvider.notifier).set(account);
  }
}

final signInProvider = NotifierProvider<SignInController, SignInState>(SignInController.new);
