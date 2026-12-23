// Search, drawn to PNG files: the search window, opening what was found,
// Ask AI about everything, and Settings › Search. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/search_shots_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_chat.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/search/found_row.dart';
import 'package:wren/features/search/search_index.dart';
import 'package:wren/features/search/search_settings.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';

import '../support/demo_ai.dart';
import '../support/search_fakes.dart';
import 'shot_helper.dart';

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() => shotGroup(() {
      /// The whole window. [act] does what the picture is about. The picture
      /// is taken right after it.
      Future<void> shot(
        WidgetTester t,
        String name, {
        required bool dark,
        Size size = const Size(1440, 900),
        IndexStatus? status,
        SearchChats? chats,
        AiService? ai,
        bool withAi = true,
        bool withIndex = true,
        List<Override> more = const [],
        Future<void> Function(ProviderContainer app)? act,
      }) async {
        final key = GlobalKey();
        t.view.devicePixelRatio = 2;
        t.view.physicalSize = size * 2;
        addTearDown(t.view.reset);
        debugDisableShadows = false;
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              ...searchSetup(chats: chats, status: status).take(withIndex ? 3 : 2),
              if (withAi) ...demoAi(ai: ai, voiceMode: false),
              themeModeProvider.overrideWith(() => Val(dark ? ThemeMode.dark : ThemeMode.light)),
              fakeTrafficLightsProvider.overrideWith(() => Val(true)),
              ...more,
            ],
            child: RepaintBoundary(key: key, child: const WrenApp(home: AppShell())),
          ),
        );
        await _wait(t, 3000);
        final app = ProviderScope.containerOf(t.element(find.byType(AppShell)));
        await act?.call(app);
        final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await box.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$shotsDir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        });
        debugDisableShadows = true;
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 8));
      }

      Future<void> open(WidgetTester t, ProviderContainer app, [String? words]) async {
        app.read(paletteOpenProvider.notifier).set(true);
        await _wait(t, 600);
        if (words != null) {
          await t.enterText(find.widgetWithText(TextField, 'Search or ask AI'), words);
          await _wait(t, 800);
        }
      }

      Future<void> askAi(WidgetTester t) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await _wait(t, 5000);
      }

      /// Settings, scrolled down to the Search part.
      Future<void> settings(WidgetTester t, ProviderContainer app) async {
        app.read(settingsOpenProvider.notifier).set(true);
        await _wait(t, 800);
        await t.ensureVisible(find.byType(SearchSettings));
        final view = t.state<ScrollableState>(find.ancestor(of: find.byType(SearchSettings), matching: find.byType(Scrollable)).first);
        view.position.jumpTo(view.position.maxScrollExtent);
        await _wait(t, 400);
      }

      final settingsSetup = <Override>[
        aiProbeProvider.overrideWithValue(FakeProbe(local: FakeProbe.llama)),
        sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
      ];

      for (final dark in [false, true]) {
        final look = dark ? 'dark' : 'light';

        // ---- the search window -------------------------------------------
        testWidgets('window, nothing typed $look', (t) => shot(t, '1-window-empty-$look', dark: dark, act: (app) => open(t, app)));
        testWidgets('window, results $look', (t) => shot(t, '1-window-results-$look', dark: dark, act: (app) => open(t, app, 'pricing')));
        testWidgets(
          'window, results, a row picked with the keys $look',
          (t) => shot(t, '1-window-picked-$look', dark: dark, act: (app) async {
            await open(t, app, 'yearly price');
            await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await _wait(t, 300);
          }),
        );
        testWidgets(
          'window, the people box open $look',
          (t) => shot(t, '2-window-people-$look', dark: dark, act: (app) async {
            await open(t, app, 'pricing');
            await t.tap(find.text('Anyone'));
            await _wait(t, 600);
          }),
        );
        testWidgets(
          'window, narrowed down $look',
          (t) => shot(t, '2-window-narrowed-$look', dark: dark, act: (app) async {
            await open(t, app, 'pricing');
            await t.tap(find.text('Anyone'));
            await _wait(t, 600);
            await t.tap(find.text('Mei Tanaka').last);
            await _wait(t, 600);
            await t.tap(find.text('Any kind'));
            await _wait(t, 600);
            await t.tap(find.text('Messages').last);
            await _wait(t, 600);
          }),
        );
        testWidgets('window, nothing found $look', (t) => shot(t, '3-window-nothing-$look', dark: dark, act: (app) => open(t, app, 'holiday rota')));
        testWidgets(
          'window, old messages still being read $look',
          (t) => shot(t, '3-window-reading-$look', dark: dark, status: indexWith(chatsDone: 14), act: (app) => open(t, app, 'yearly price')),
        );
        testWidgets('window, no index (as before) $look', (t) => shot(t, '3-window-no-index-$look', dark: dark, withIndex: false, act: (app) => open(t, app, 'de')));
        testWidgets('window, smallest window $look', (t) => shot(t, '3-window-small-$look', dark: dark, size: const Size(1080, 680), act: (app) => open(t, app, 'pricing')));

        // ---- ask AI -------------------------------------------------------
        testWidgets(
          'window, the answer $look',
          (t) => shot(t, '4-answer-$look', dark: dark, act: (app) async {
            await open(t, app, 'What is still open on the yearly price?');
            await askAi(t);
          }),
        );
        testWidgets(
          'window, the answer of a service on the internet $look',
          (t) => shot(t, '4-answer-cloud-$look', dark: dark, ai: DemoAiService(modelName: 'gpt-4o-mini', local: false), act: (app) async {
            await open(t, app, 'What is still open on the yearly price?');
            await askAi(t);
          }),
        );
        testWidgets(
          'window, nothing found for the question $look',
          (t) => shot(t, '4-answer-nothing-$look', dark: dark, act: (app) async {
            await open(t, app, 'Who has the holiday rota?');
            await askAi(t);
          }),
        );
        testWidgets(
          'panel, everything $look',
          (t) => shot(t, '5-panel-everything-$look', dark: dark, act: (app) async {
            app.read(aiEverythingProvider.notifier).set(true);
            await _wait(t, 300);
            await t.enterText(find.widgetWithText(TextField, 'Ask about everything'), 'What is still open on the yearly price?');
            await t.testTextInput.receiveAction(TextInputAction.done);
            await _wait(t, 5000);
            FocusManager.instance.primaryFocus?.unfocus();
            await _wait(t, 300);
          }),
        );
        testWidgets(
          'panel, everything, nothing asked $look',
          (t) => shot(t, '5-panel-everything-empty-$look', dark: dark, act: (app) async {
            app.read(aiEverythingProvider.notifier).set(true);
            await _wait(t, 300);
          }),
        );

        // ---- opening what was found ----------------------------------------
        testWidgets(
          'a found message, far up in a long chat $look',
          (t) => shot(t, '6-open-message-$look', dark: dark, act: (app) async {
            await open(t, app, 'budget');
            await t.tap(find.byType(FoundRow).first);
            await _wait(t, 800);
          }),
        );
        testWidgets(
          'a found part of a doc $look',
          (t) => shot(t, '6-open-doc-$look', dark: dark, act: (app) async {
            await open(t, app, 'two months free');
            await t.tap(find.byType(FoundRow).first);
            await _wait(t, 900);
          }),
        );
        testWidgets(
          'a found message that is gone $look',
          (t) => shot(t, '6-open-gone-$look', dark: dark, chats: SearchChats()..gone.add('w0'), act: (app) async {
            await open(t, app, 'budget');
            await t.tap(find.byType(FoundRow).first);
            await _wait(t, 600);
          }),
        );

        // ---- Settings › Search ---------------------------------------------
        Future<void> set(WidgetTester t, String name, IndexStatus status) => shot(t, '7-settings-$name-$look', dark: dark, status: status, more: settingsSetup, act: (app) => settings(t, app));

        testWidgets('settings, all read, smart search off $look', (t) => set(t, 'on', indexWith()));
        testWidgets('settings, reading old messages $look', (t) => set(t, 'reading', indexWith(chatsDone: 14, unreadable: 312)));
        testWidgets('settings, paused $look', (t) => set(t, 'paused', indexWith(chatsDone: 14, paused: true)));
        testWidgets('settings, search off $look', (t) => set(t, 'off', const IndexStatus(on: false)));
        testWidgets(
          'settings, smart search downloading $look',
          (t) => set(t, 'smart-downloading', indexWith(smart: const SmartSearch(step: SmartStep.downloading, bytesDone: 212 * 1024 * 1024))),
        );
        testWidgets(
          'settings, smart search working $look',
          (t) => set(t, 'smart-working', indexWith(smart: const SmartSearch(step: SmartStep.working, bytesDone: SmartSearch.downloadBytes, done: 8200, waiting: 4200))),
        );
        testWidgets(
          'settings, smart search ready $look',
          (t) => set(t, 'smart-ready', indexWith(smart: const SmartSearch(step: SmartStep.ready, bytesDone: SmartSearch.downloadBytes, done: 12400))),
        );
        testWidgets(
          'settings, smart search failed $look',
          (t) => set(
            t,
            'smart-failed',
            indexWith(smart: const SmartSearch(step: SmartStep.failed, bytesDone: 212 * 1024 * 1024, problem: 'The download stopped. Check your connection.')),
          ),
        );
        testWidgets(
          'settings, turn off search asks first $look',
          (t) => shot(t, '7-settings-turn-off-$look', dark: dark, status: indexWith(), more: settingsSetup, act: (app) async {
            await settings(t, app);
            await t.tap(find.text('Turn off search'));
            await _wait(t, 800);
          }),
        );
      }
    });
