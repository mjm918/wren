// The recovery key part of Settings: a warning with a button when the
// account has no key, the new key once, and one quiet line when there is one.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/recovery_key_card.dart';
import 'package:wren/features/signin/recovery_key_setting.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/widgets/controls.dart';

import '../support/demo_ai.dart';

const _fast = Duration(milliseconds: 300);
const _key = '4mT8 Kq2x 9bRw Zc5n';

/// A backend whose recovery key state the test sets by hand.
class _Auth extends DemoAuthBackend {
  _Auth() : super(delay: _fast);
  final states = StreamController<RecoveryKeyState>();
  int made = 0;

  @override
  Stream<RecoveryKeyState> watchRecoveryKey() => states.stream;

  @override
  Future<String> createRecoveryKey() {
    made++;
    return super.createRecoveryKey();
  }
}

Future<ProviderContainer> _open(WidgetTester tester, AuthBackend auth) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...demoAi(),
        authBackendProvider.overrideWithValue(auth),
        sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
        settingsOpenProvider.overrideWith(() => Val(true)),
      ],
      child: const WrenApp(home: AppShell()),
    ),
  );
  await tester.pump(const Duration(seconds: 3));
  return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _wait(WidgetTester tester, [int ms = 1200]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _in(String text) => find.descendant(of: find.byType(SettingsSheet), matching: find.text(text));
final _warning = _in('No recovery key yet');
final _make = _in('Make a recovery key');
final _set = _in('Recovery key: set');

/// What the app put on the clipboard.
List<String> _clipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return copied;
}

void main() {
  testWidgets('No key: Settings warns, makes one, shows it once and keeps it until it is saved', (tester) async {
    final copied = _clipboard(tester);
    final c = await _open(tester, DemoAuthBackend(delay: _fast, recoveryKey: RecoveryKeyState.disabled));

    expect(_warning, findsOneWidget);
    expect(find.textContaining('Without it you cannot read old chats after you lose this'), findsOneWidget);
    expect(_set, findsNothing);
    expect(find.text(_key), findsNothing);
    // A solid button, not a coloured word.
    expect(tester.widget<WButton>(find.widgetWithText(WButton, 'Make a recovery key')).primary, isTrue);

    await tester.tap(_make);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Making your key…'), findsOneWidget);
    expect(_warning, findsNothing);
    expect(find.text(_key), findsNothing);

    await _wait(tester);
    expect(find.text(_key), findsOneWidget);
    expect(find.text('This key is shown only once. Save it now.'), findsOneWidget);
    expect(_set, findsNothing, reason: 'the key stays up until the person says it is saved');

    await tester.tap(find.widgetWithText(WButton, 'Copy'));
    await _wait(tester, 300);
    expect(copied, [_key]);
    expect(_in('Copied'), findsOneWidget);

    // Closing Settings by mistake does not lose the key.
    c.read(settingsOpenProvider.notifier).set(false);
    await _wait(tester);
    expect(find.byType(SettingsSheet), findsNothing);
    c.read(settingsOpenProvider.notifier).set(true);
    await _wait(tester);
    expect(find.text(_key), findsOneWidget);

    await tester.tap(_in('I saved it'));
    await _wait(tester);
    expect(find.text(_key), findsNothing);
    expect(_set, findsOneWidget);
    expect(_warning, findsNothing);
    expect(_make, findsNothing);
    expect(c.read(recoveryKeyProvider).newKey, isNull, reason: 'the key is not kept after that');
    await _close(tester);
  });

  testWidgets('With a key there is one quiet line and nothing to click', (tester) async {
    await _open(tester, DemoAuthBackend(delay: _fast));
    expect(_set, findsOneWidget);
    expect(_warning, findsNothing);
    expect(_make, findsNothing);
    expect(find.byType(RecoveryKeyCard), findsNothing);
    await _close(tester);
  });

  testWidgets('A key that was not used on this device yet still counts as set', (tester) async {
    await _open(tester, DemoAuthBackend(delay: _fast, recoveryKey: RecoveryKeyState.incomplete));
    expect(_set, findsOneWidget);
    expect(_warning, findsNothing);
    expect(_make, findsNothing);
    await _close(tester);
  });

  testWidgets('While it is not known, nothing is said, and nothing moves when the answer comes', (tester) async {
    final auth = _Auth();
    await _open(tester, auth);
    expect(_set, findsNothing);
    expect(_warning, findsNothing);
    expect(_make, findsNothing);
    // The sheet has finished opening.
    await _wait(tester, 600);
    final look = tester.getTopLeft(_in('Look'));

    auth.states.add(RecoveryKeyState.unknown);
    await _wait(tester, 300);
    expect(_set, findsNothing);
    expect(_warning, findsNothing);

    auth.states.add(RecoveryKeyState.enabled);
    await _wait(tester, 300);
    expect(_set, findsOneWidget);
    expect(tester.getTopLeft(_in('Look')), look);

    // The account lost its key (it was reset from another device).
    auth.states.add(RecoveryKeyState.disabled);
    await _wait(tester, 600);
    expect(_warning, findsOneWidget);
    expect(_make, findsOneWidget);
    expect(auth.made, 0);
    await _close(tester);
  });

  testWidgets('If the key cannot be made, Settings says why and the button is still there', (tester) async {
    final auth = DemoAuthBackend(delay: _fast, recoveryKey: RecoveryKeyState.disabled, recoveryKeyProblem: const AuthProblem('The server did not answer. Try again.'));
    await _open(tester, auth);
    await tester.tap(_make);
    await _wait(tester);
    expect(find.text('The server did not answer. Try again.'), findsOneWidget);
    expect(_warning, findsOneWidget);
    expect(_make, findsOneWidget);
    expect(find.text(_key), findsNothing);
    expect(_set, findsNothing);
    await _close(tester);
  });

  testWidgets('An account that already has a backup is not told to type a key into Settings', (tester) async {
    const core = AuthProblem('A backup already exists. Enter your recovery key instead.', code: 'BackupExists');
    await _open(tester, DemoAuthBackend(delay: _fast, recoveryKey: RecoveryKeyState.disabled, recoveryKeyProblem: core));
    await tester.tap(_make);
    await _wait(tester);
    expect(find.text('This account already has a backup, so a new key cannot be made here.'), findsOneWidget);
    expect(find.textContaining('Enter your recovery key'), findsNothing);
    await _close(tester);
  });

  testWidgets('Copy does not change size or move the key when it is clicked', (tester) async {
    _clipboard(tester);
    await _open(tester, DemoAuthBackend(delay: _fast, recoveryKey: RecoveryKeyState.disabled));
    await tester.tap(_make);
    await _wait(tester);

    final card = find.byType(RecoveryKeyCard);
    final before = tester.getRect(find.descendant(of: card, matching: find.widgetWithText(WButton, 'Copy')));
    final keyBefore = tester.getRect(find.text(_key));
    await tester.tap(find.widgetWithText(WButton, 'Copy'));
    await _wait(tester, 300);
    final after = tester.getRect(find.descendant(of: card, matching: find.widgetWithText(WButton, 'Copied')));
    expect(after, before);
    expect(tester.getRect(find.text(_key)), keyBefore);
    await _close(tester);
  });
}
