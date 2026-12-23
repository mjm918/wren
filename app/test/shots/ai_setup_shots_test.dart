// The AI part of Settings, drawn to PNG files. See shot_helper.dart.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/state/app_state.dart';

import '../support/demo_ai.dart';
import 'shot_helper.dart';

class _Probe extends FakeProbe {
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async => [for (var i = 1; i < 20; i++) 'claude-model-$i'];
}

Future<void> _wait(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Finder _in(String text) => find.descendant(of: find.byType(SettingsSheet), matching: find.text(text));

void main() => shotGroup(() {
      Future<void> shot(WidgetTester t, String name, bool dark, {String? from, String provider = 'anthropic', String url = '', Future<void> Function(WidgetTester)? act}) {
        final team = MemoryRecordStore(me: '@aina:x');
        if (from != null) team.seed(aiRecordKind, [{'id': 'service', 'provider': provider, 'url': url, 'model': 'claude-model-1', 'key': 'k', 'by': from}, {'id': 'voice', 'key': 'k', 'by': from}]);
        return shotScreen(t, name, dark: dark, bare: true, screen: const AppShell(), overrides: <Override>[
          aiProbeProvider.overrideWithValue(_Probe()),
          teamAiStoreProvider.overrideWithValue(team),
          teamDirectoryProvider.overrideWith((ref) => Stream.value(const [Person(id: '@mei:x', name: 'Mei Tanaka')])),
          sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
          settingsOpenProvider.overrideWith(() => Val(true)),
        ], act: act);
      }

      Future<void> form(WidgetTester t, {bool models = false, bool list = false}) async {
        await _wait(t, 90);
        await t.tap(_in('Add key').first);
        await _wait(t);
        await t.tap(_in('Provider'));
        await _wait(t);
        if (!list) {
          await t.tap(find.text('Anthropic (Claude)'));
          await _wait(t);
          await t.enterText(find.widgetWithText(TextField, 'Key'), 'a-long-made-up-key');
          await _wait(t);
          if (models) await t.tap(_in('Model'));
        }
        await _wait(t);
      }

      for (final dark in [true, false]) {
        final d = dark ? 'dark' : 'light';
        testWidgets('providers $d', (t) => shot(t, 'ai-1-providers-$d', dark, act: (t) => form(t, list: true)));
        testWidgets('key $d', (t) => shot(t, 'ai-2-key-$d', dark, act: form));
        testWidgets('models $d', (t) => shot(t, 'ai-3-models-$d', dark, act: (t) => form(t, models: true)));
        testWidgets('from a teammate $d', (t) => shot(t, 'ai-4-team-$d', dark, from: '@mei:x', act: (t) => _wait(t, 90)));
      }
      testWidgets('mine', (t) => shot(t, 'ai-5-mine-dark', true, from: '@aina:x', act: (t) async {
            await _wait(t, 20);
            await t.tap(_in('Change').first);
            await _wait(t);
          }));
      testWidgets('offer', (t) => shot(t, 'ai-6-offer-light', false, from: '@mei:x', provider: 'other', url: 'https://ai.example.com/v1', act: (t) => _wait(t, 20)));
    });
