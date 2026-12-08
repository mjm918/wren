// The message box and the "New chat" window, with a chat source that writes
// down what it is asked to do.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/chat_repository.dart';
import 'package:wren/features/messenger/chat_media.dart';
import 'package:wren/features/messenger/new_chat_sheet.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';

class _Repo extends DemoChatRepository {
  final calls = <String>[];
  bool failFiles = false;

  @override
  Future<void> markRead(String chatId) async => calls.add('read $chatId');
  @override
  Future<void> setTyping(String chatId, bool typing) async => calls.add('typing $chatId $typing');
  @override
  Future<void> sendFile(String chatId, String path) async {
    if (failFiles) throw Exception('offline');
    calls.add('file $chatId $path');
  }

  @override
  Future<void> sendVoice(String chatId, String path, {required int durationMs, List<int> waveform = const []}) async =>
      calls.add('voice $chatId $path $durationMs ${waveform.length}');
  @override
  Future<void> toggleThumb(String chatId, String messageId) async => calls.add('thumb $chatId $messageId');
  @override
  Future<String> startChat(String userId) async {
    calls.add('start $userId');
    return userId;
  }

  @override
  Future<String> createChannel(String name, List<String> inviteUserIds) async {
    calls.add('channel $name ${inviteUserIds.join(',')}');
    return 'design';
  }
}

class _Recorder implements VoiceRecorder {
  bool allowed = true;
  int cancels = 0;
  @override
  Stream<double> get level => const Stream.empty();
  @override
  Future<void> start() async {
    if (!allowed) throw const MediaProblem('Wren may not use the microphone. Allow it in System Settings.');
  }

  @override
  Future<Recording?> stop() async => const Recording(path: '/tmp/v.m4a', durationMs: 2400, waveform: [1, 2, 3]);
  @override
  Future<void> cancel() async => cancels++;
}

Future<void> _wait(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<ProviderContainer> _open(WidgetTester tester, _Repo repo, [List<Override> more = const []]) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(overrides: [chatRepositoryProvider.overrideWithValue(repo), ...more], child: const WrenApp(home: AppShell())));
  await tester.pump(const Duration(seconds: 3));
  return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
}

Finder _box() => find.widgetWithText(TextField, 'Message launch');

void main() {
  test('squeeze keeps a waveform short', () {
    expect(squeeze([1, 2, 3], 10), [1, 2, 3]);
    expect(squeeze([0, 10, 20, 30, 40, 50], 3), [5, 25, 45]);
    expect(squeeze(List.filled(600, 512), 60), List.filled(60, 512));
    expect(clock(0), '0:00');
    expect(clock(75), '1:15');
  });

  testWidgets('Opening a chat marks it read; typing tells the others and stops', (tester) async {
    final repo = _Repo();
    await _open(tester, repo);
    expect(repo.calls, contains('read launch'));

    await tester.enterText(_box(), 'Hel');
    await tester.pump();
    await tester.enterText(_box(), 'Hello');
    await tester.pump();
    expect(repo.calls.where((c) => c.startsWith('typing')), ['typing launch true'], reason: 'said once, not on every key');

    await tester.pump(const Duration(seconds: 6));
    expect(repo.calls.last, 'typing launch false');

    await tester.enterText(_box(), 'Hello again');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _wait(tester, 1500);
    expect(find.text('Hello again'), findsOneWidget);
    expect(repo.calls.where((c) => c.startsWith('typing')).last, 'typing launch false', reason: 'sending ends typing');
    expect(repo.calls.where((c) => c == 'read launch').length, greaterThan(1), reason: 'a new message is marked read too');
  });

  testWidgets('The plus button sends the picked file and says so when it fails', (tester) async {
    final repo = _Repo();
    String? pick = '/tmp/plan.pdf';
    await _open(tester, repo, [pickFileProvider.overrideWithValue(() async => pick)]);

    await tester.tap(find.bySemanticsLabel('Add a file'));
    await _wait(tester, 200);
    expect(repo.calls, contains('file launch /tmp/plan.pdf'));

    pick = null; // the person closed the file window
    final before = repo.calls.length;
    await tester.tap(find.bySemanticsLabel('Add a file'));
    await _wait(tester, 200);
    expect(repo.calls.length, before);

    pick = '/tmp/plan.pdf';
    repo.failFiles = true;
    await tester.tap(find.bySemanticsLabel('Add a file'));
    await _wait(tester, 200);
    expect(find.text('The file was not sent. Try again.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('The file was not sent. Try again.'), findsNothing);
  });

  testWidgets('Voice messages: record, send, throw away, and no microphone', (tester) async {
    final repo = _Repo();
    final rec = _Recorder();
    await _open(tester, repo, [voiceRecorderProvider.overrideWithValue(rec)]);

    await tester.tap(find.bySemanticsLabel('Record a voice message'));
    await _wait(tester, 200);
    expect(find.text('Recording 0:00'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Recording 0:02'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Send voice message'));
    await _wait(tester, 200);
    expect(repo.calls, contains('voice launch /tmp/v.m4a 2400 3'));
    expect(_box(), findsOneWidget, reason: 'the message box is back');

    await tester.tap(find.bySemanticsLabel('Record a voice message'));
    await _wait(tester, 200);
    await tester.tap(find.bySemanticsLabel('Throw the recording away'));
    await _wait(tester, 200);
    expect(rec.cancels, 1);
    expect(repo.calls.where((c) => c.startsWith('voice')).length, 1);

    rec.allowed = false;
    await tester.tap(find.bySemanticsLabel('Record a voice message'));
    await _wait(tester, 200);
    expect(find.textContaining('may not use the microphone'), findsOneWidget);
    expect(find.textContaining('Recording'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets("A thumbs-up on someone's message goes to the chat", (tester) async {
    final repo = _Repo();
    await _open(tester, repo);
    await tester.tap(find.bySemanticsLabel('Thumbs up').first);
    await _wait(tester, 1000);
    expect(repo.calls.where((c) => c.startsWith('thumb launch ')), hasLength(1));
  });

  testWidgets('New chat: pick a person, or make a channel with people', (tester) async {
    final repo = _Repo();
    final c = await _open(tester, repo);

    await tester.tap(find.bySemanticsLabel('New chat'));
    await _wait(tester);
    expect(find.byType(NewChatSheet), findsOneWidget);
    final field = find.descendant(of: find.byType(NewChatSheet), matching: find.byType(TextField));
    await tester.enterText(field.first, 'dan');
    await _wait(tester);
    final rows = find.descendant(of: find.byType(NewChatSheet), matching: find.text('Daniel Okafor'));
    expect(rows, findsOneWidget);
    expect(find.descendant(of: find.byType(NewChatSheet), matching: find.text('Mei Tanaka')), findsNothing);
    await tester.tap(rows);
    await _wait(tester);
    expect(repo.calls, contains('start daniel'));
    expect(c.read(selectedChatProvider), 'daniel');
    expect(find.byType(NewChatSheet), findsNothing);

    await tester.tap(find.bySemanticsLabel('New chat'));
    await _wait(tester);
    await tester.tap(find.descendant(of: find.byType(NewChatSheet), matching: find.text('Channel')));
    await _wait(tester);
    await tester.tap(find.text('Create channel'));
    await _wait(tester, 200);
    expect(find.text('Give the channel a name.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Channel name'), 'pricing');
    await tester.tap(find.descendant(of: find.byType(NewChatSheet), matching: find.text('Mei Tanaka')));
    await tester.tap(find.descendant(of: find.byType(NewChatSheet), matching: find.text('Ravi Patel')));
    await _wait(tester, 300);
    expect(find.text('2 people picked'), findsOneWidget);
    await tester.tap(find.text('Create channel'));
    await _wait(tester);
    expect(repo.calls, contains('channel pricing mei,ravi'));
    expect(c.read(selectedChatProvider), 'design');
    expect(find.byType(NewChatSheet), findsNothing);
  });
}
