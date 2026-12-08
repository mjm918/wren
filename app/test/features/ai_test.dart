import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_chat.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/messenger/messenger_screen.dart';
import 'package:wren/main.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/widgets/surfaces.dart';

import '../support/demo_ai.dart';

Future<void> _open(WidgetTester tester, List<Override> overrides) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: overrides,
    child: const WrenApp(home: Scaffold(body: WindowGround(child: MessengerScreen()))),
  ));
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _wait(WidgetTester tester, [int tenths = 40]) async {
  for (var i = 0; i < tenths; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('reading an answer', () {
    test('text, then numbered points with where they come from', () {
      final blocks = parseAnswer(DemoAiService.answer);
      expect(blocks, hasLength(2));
      expect((blocks[0] as AnswerText).text, 'Two things are still open.');
      final points = (blocks[1] as AnswerPoints).points;
      expect(points.map((p) => p.text), ['The yearly price needs a second look.', 'Ravi left two comments on the doc.']);
      expect(points.map((p) => p.source), ['Daniel, 10:33', 'Pricing page']);
    });

    test('dashes, bold marks and lines without a source', () {
      final blocks = parseAnswer('Here you go:\n\n- **Ship** on Thursday\n* Check `prices`\n\nThat is all.');
      expect(blocks.whereType<AnswerText>().map((b) => b.text), ['Here you go:', 'That is all.']);
      final points = blocks.whereType<AnswerPoints>().single.points;
      expect(points.map((p) => p.text), ['Ship on Thursday', 'Check prices']);
      expect(points.every((p) => p.source == null), isTrue);
    });

    test('number marks like [1] turn into the name of what was read', () {
      final blocks = parseAnswer('Two things are open [1].\n1. Check the yearly price [1]\n2. Fix the comments [2]\n3. Ship [9]', sources: ['launch', 'Pricing page']);
      expect((blocks[0] as AnswerText).text, 'Two things are open.');
      final points = (blocks[1] as AnswerPoints).points;
      expect(points.map((p) => p.text), ['Check the yearly price', 'Fix the comments', 'Ship']);
      expect(points.map((p) => p.source), ['launch', 'Pricing page', null]);
      expect(spokenText('Done [1].\n- One [1]'), 'Done. One');
    });

    test('points become task titles', () {
      expect(pointsOf(DemoAiService.answer), ['The yearly price needs a second look.', 'Ravi left two comments on the doc.']);
      expect(pointsOf('Nothing is open.'), isEmpty);
    });
  });

  testWidgets('Without AI the app says so and makes nothing up', (tester) async {
    await _open(tester, const []);
    expect(find.text('AI is not set up yet'), findsOneWidget);
    expect(find.text('Set up AI to get a short summary of what you missed.'), findsOneWidget);
    expect(find.text('Sounds good'), findsNothing);
    expect(find.text('Needs an ElevenLabs key'), findsOneWidget);
    expect(find.textContaining('Two things are still open'), findsNothing);

    await tester.tap(find.widgetWithText(GestureDetector, 'Set up AI').first);
    await tester.pump();
    final scope = ProviderScope.containerOf(tester.element(find.byType(MessengerScreen)));
    expect(scope.read(settingsOpenProvider), isTrue);
    await _close(tester);
  });

  testWidgets('A model on this computer sums up and suggests replies by itself', (tester) async {
    final ai = CountingAi();
    await _open(tester, demoAi(ai: ai));
    expect(ai.catchUps, 1);
    expect(find.text('You agreed to ship on Thursday.'), findsOneWidget);
    expect(find.text('Make 2 tasks'), findsOneWidget);
    expect(find.textContaining('Made on this'), findsOneWidget);
    expect(ai.replies, 1);
    expect(find.text('I will check the yearly price'), findsOneWidget);
    expect(ai.asks, 0);

    await tester.tap(find.text('I will check the yearly price'));
    await tester.pump();
    expect(find.widgetWithText(TextField, 'I will check the yearly price'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('Asking a question shows the answer and can turn it into tasks', (tester) async {
    final made = <List<String>>[];
    final speaker = QuietSpeaker();
    await _open(tester, demoAi(speaker: speaker, madeTasks: made));
    expect(find.text('Try asking'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Ask about this chat'), 'What is still open before Thursday?');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('What is still open before Thursday?'), findsOneWidget);
    expect(find.text('Thinking…'), findsOneWidget);

    await _wait(tester);
    expect(find.text('Two things are still open.'), findsOneWidget);
    expect(find.textContaining('The yearly price needs a second look.'), findsOneWidget);
    expect(find.textContaining('Daniel, 10:33'), findsOneWidget);
    // Voice mode is on, so the answer is read out, without the source notes.
    expect(speaker.said.single, 'Two things are still open. The yearly price needs a second look. Ravi left two comments on the doc.');

    // The catch-up card has its own "Make 2 tasks"; the answer's one comes last.
    await tester.tap(find.text('Make 2 tasks').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(made.single, ['The yearly price needs a second look.', 'Ravi left two comments on the doc.']);
    expect(find.text('Added 2 tasks'), findsOneWidget);

    await tester.tap(find.text('Start over'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Try asking'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('A service on the internet gets nothing until you ask', (tester) async {
    final ai = CountingAi(modelName: 'gpt-4o-mini', local: false);
    await _open(tester, demoAi(ai: ai));
    expect(ai.catchUps + ai.replies + ai.asks, 0);
    expect(find.text('Ask gpt-4o-mini to sum up these 14 messages.'), findsOneWidget);
    expect(find.textContaining('It goes to gpt-4o-mini with your own key.'), findsOneWidget);

    await tester.tap(find.text('Sum up'));
    await _wait(tester);
    expect(ai.catchUps, 1);
    expect(find.text('You agreed to ship on Thursday.'), findsOneWidget);
    expect(find.text('Made by gpt-4o-mini'), findsOneWidget);

    await tester.tap(find.text('Suggest replies'));
    await _wait(tester, 5);
    expect(ai.replies, 1);
    expect(find.text('Sounds good'), findsOneWidget);
    await _close(tester);
  });
}
