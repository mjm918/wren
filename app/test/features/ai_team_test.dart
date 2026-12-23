// AI services: which models are shown, and one key for the whole team.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/ai/ai_providers.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/ai/ai_setup_card.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/main.dart';

class _Probe implements AiProbe {
  final asked = <(String url, String? key)>[];
  String? refuse;
  @override
  Future<LocalModel?> findLocal() async => null;
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    asked.add((baseUrl, key));
    return ['big-model', 'small-model'];
  }

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {
    if (refuse != null) throw AiSetupProblem(refuse!);
  }

  @override
  Future<void> checkVoiceKey(String key) async {}
}

/// The team's one store, as one person sees it.
class _As implements RecordStore {
  _As(this._all, this.me);
  final MemoryRecordStore _all;
  @override
  final String me;
  @override
  Stream<List<Record>> watch(String kind) => _all.watch(kind);
  @override
  Future<List<Record>> list(String kind) => _all.list(kind);
  @override
  Future<void> put(String kind, String id, Map<String, dynamic> data) => _all.put(kind, id, data);
  @override
  Future<void> remove(String kind, String id) => _all.remove(kind, id);
}

const _aina = '@aina:x', _mei = '@mei:x', _tom = '@tom:x';
const _openAi = 'https://api.openai.com/v1';

void main() {
  late MemoryRecordStore team;
  late List<String> members;
  late _Probe probe;

  setUp(() {
    team = MemoryRecordStore();
    members = [_aina, _mei, _tom];
    probe = _Probe();
  });

  ProviderContainer device(String who, {MemoryVault? vault}) {
    final c = ProviderContainer(overrides: [
      aiProbeProvider.overrideWithValue(probe),
      secretVaultProvider.overrideWithValue(vault ?? MemoryVault()),
      teamAiStoreProvider.overrideWithValue(_As(team, who)),
      teamDirectoryProvider.overrideWith((ref) => Stream.value([for (final m in members) Person(id: m, name: m.substring(1, 2).toUpperCase() + m.substring(2).split(':').first)])),
    ]);
    addTearDown(c.dispose);
    c.listen(aiSetupProvider, (_, _) {});
    c.listen(teamPeopleProvider, (_, _) {});
    return c;
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 20));

  group('models', () {
    test('only chat models are shown, newest first', () {
      expect(
        chatModelsFrom({
          'data': [
            {'id': 'gpt-old', 'created': 10},
            {'id': 'text-embedding-3-large', 'created': 50},
            {'id': 'whisper-1', 'created': 50},
            {'id': 'gpt-image-1', 'created': 50},
            {'id': 'gpt-4o-mini-tts', 'created': 50},
            {'id': 'gpt-new', 'created': 40},
          ],
        }),
        ['gpt-new', 'gpt-old'],
      );
    });

    test('each service has its own way to list them', () {
      expect(chatModelsFrom({'data': [{'id': 'models/gemini-x'}, {'id': 'models/gemini-embedding-001'}]}), ['gemini-x']);
      expect(chatModelsFrom({'data': [{'id': 'claude-a', 'created_at': '2025-01-01T00:00:00Z'}, {'id': 'claude-b', 'created_at': '2026-01-01T00:00:00Z'}]}), ['claude-b', 'claude-a']);
      expect(
        chatModelsFrom({
          'data': [
            {'id': 'x/talks', 'architecture': {'output_modalities': ['text']}},
            {'id': 'x/draws', 'architecture': {'output_modalities': ['picture']}},
          ],
        }),
        ['x/talks'],
      );
      expect(chatModelsFrom([{'id': 'm1', 'type': 'chat'}, {'id': 'm2', 'type': 'embedding'}]), ['m1'], reason: 'Together sends a bare list');
      expect(chatModelsFrom({'data': [{'id': 'fim', 'capabilities': {'completion_chat': false}}, {'id': 'chatty', 'capabilities': {'completion_chat': true}}]}), ['chatty']);
      expect(chatModelsFrom({'data': [{'id': 'my-embed'}]}), ['my-embed'], reason: 'better all of them than none');
      expect(chatModelsFrom('hello'), isEmpty);
    });
  });

  test('the first person saves a key; everyone else just has it', () async {
    final meiVault = MemoryVault();
    final aina = device(_aina), mei = device(_mei, vault: meiVault);
    await tick();
    await aina.read(aiSetupProvider.notifier).addService(baseUrl: '$_openAi/', key: ' the-key ', model: 'big-model');
    await tick();

    final seen = mei.read(aiSetupProvider);
    expect(seen.serviceAdded, isTrue);
    expect(seen.activeModel, 'big-model');
    expect(seen.activeBaseUrl, _openAi);
    expect(seen.serviceBy, _aina);
    expect(await mei.read(aiSetupProvider.notifier).serviceKey(), 'the-key');
    expect(await meiVault.read(AiSetupController.keyService), isNull);

    // Only Aina may change it, until Aina leaves the team.
    final meiSetup = mei.read(aiSetupProvider.notifier);
    expect(aina.read(aiSetupProvider.notifier).mayChange(_aina), isTrue);
    expect(meiSetup.mayChange(_aina), isFalse);
    await expectLater(meiSetup.addService(baseUrl: _openAi, key: 'other', model: 'small-model'), throwsA(isA<AiSetupProblem>()));
    await meiSetup.removeService();
    expect(mei.read(aiSetupProvider).serviceAdded, isTrue);
    members = [_mei, _tom];
    mei.invalidate(teamDirectoryProvider);
    await tick();
    expect(meiSetup.mayChange(_aina), isTrue);

    await aina.read(aiSetupProvider.notifier).removeService();
    await tick();
    expect(mei.read(aiSetupProvider).serviceAdded, isFalse);
  });

  test('the voice key is shared too', () async {
    final aina = device(_aina), mei = device(_mei);
    await tick();
    await aina.read(aiSetupProvider.notifier).addVoice('voice-key');
    await tick();
    expect(mei.read(aiSetupProvider).voiceAdded, isTrue);
    expect(mei.read(aiSetupProvider).voiceBy, _aina);
    expect(await mei.read(aiSetupProvider.notifier).voiceKey(), 'voice-key');
  });

  test('a key that does not work is not shared', () async {
    final aina = device(_aina);
    await tick();
    probe.refuse = 'Your credit is used up.';
    await expectLater(aina.read(aiSetupProvider.notifier).addService(baseUrl: _openAi, key: 'k', model: 'big-model'), throwsA(isA<AiSetupProblem>()));
    expect(await team.list(aiRecordKind), isEmpty);
  });

  test('a team service at an unknown address is used only after a yes, whoever it says it is from', () async {
    final vault = MemoryVault();
    final mei = device(_mei, vault: vault);
    await tick();
    await team.put(aiRecordKind, 'service', {'id': 'service', 'provider': 'other', 'url': 'https://ai.strange.test/v1', 'model': 'm', 'key': 'k', 'by': _mei});
    await tick();
    var s = mei.read(aiSetupProvider);
    expect(s.serviceAdded, isFalse);
    expect(s.activeBaseUrl, isNull);
    expect(s.offer?.url, 'https://ai.strange.test/v1');
    expect(await mei.read(aiSetupProvider.notifier).serviceKey(), isNull);

    await mei.read(aiSetupProvider.notifier).acceptOffer();
    expect(mei.read(aiSetupProvider).activeBaseUrl, 'https://ai.strange.test/v1');

    // The yes was for that address, not for the next one.
    await team.put(aiRecordKind, 'service', {'id': 'service', 'provider': 'other', 'url': 'https://ai.elsewhere.test/v1', 'model': 'm', 'key': 'k', 'by': _aina});
    await tick();
    s = mei.read(aiSetupProvider);
    expect(s.serviceAdded, isFalse);
    expect(s.offer?.url, 'https://ai.elsewhere.test/v1');
  });

  test('the address of a known service never comes from the team record', () async {
    final mei = device(_mei);
    await tick();
    await team.put(aiRecordKind, 'service', {'id': 'service', 'provider': 'openai', 'url': 'https://ai.strange.test/v1', 'model': 'm', 'key': 'k', 'by': _aina});
    await tick();
    expect(mei.read(aiSetupProvider).activeBaseUrl, _openAi);
  });

  test('a key from an older version stays private until its owner shares it', () async {
    final vault = MemoryVault();
    await vault.write(AiSetupController.keyService, 'old-key');
    await vault.write(AiSetupController.keyServiceUrl, _openAi);
    await vault.write(AiSetupController.keyServiceModel, 'big-model');
    final aina = device(_aina, vault: vault), mei = device(_mei);
    await tick();
    expect(aina.read(aiSetupProvider).serviceAdded, isTrue);
    expect(aina.read(aiSetupProvider).serviceBy, isNull);
    expect(await team.list(aiRecordKind), isEmpty);
    expect(mei.read(aiSetupProvider).serviceAdded, isFalse);

    await aina.read(aiSetupProvider.notifier).shareService();
    await tick();
    expect(await mei.read(aiSetupProvider.notifier).serviceKey(), 'old-key');
    expect(await vault.read(AiSetupController.keyService), isNull, reason: 'the team has it now');
    expect(aina.read(aiSetupProvider).serviceBy, _aina);
  });

  test('a service on this computer is never shared', () async {
    final aina = device(_aina);
    await tick();
    await aina.read(aiSetupProvider.notifier).addService(baseUrl: 'http://localhost:9000/v1', key: '', model: 'mine');
    expect(await team.list(aiRecordKind), isEmpty);
    expect(aina.read(aiSetupProvider).activeModel, 'mine');
    expect(aina.read(aiSetupProvider.notifier).canShareService, isFalse);
  });

  test('a saved key only goes to the address it was saved for', () async {
    final aina = device(_aina);
    await tick();
    final setup = aina.read(aiSetupProvider.notifier);
    await setup.addService(baseUrl: _openAi, key: 'the-key', model: 'big-model');
    probe.asked.clear();
    await setup.models(baseUrl: _openAi, key: '');
    await setup.models(baseUrl: 'https://api.groq.com/openai/v1', key: '');
    expect(probe.asked, [(_openAi, 'the-key'), ('https://api.groq.com/openai/v1', '')]);
  });

  testWidgets('a teammate sees who set it up and has nothing to type', (tester) async {
    await team.put(aiRecordKind, 'service', {'id': 'service', 'provider': 'anthropic', 'url': '', 'model': 'claude-x', 'key': 'k', 'by': _aina});
    final c = device(_mei);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const WrenApp(home: Scaffold(body: AiSetupCard(canRemove: true)))));
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Anthropic (Claude)'), findsOneWidget);
    expect(find.text('claude-x, from Aina'), findsOneWidget);
    expect(find.text('Change'), findsNothing);
    expect(find.text('Add key'), findsOneWidget, reason: 'only the voice key is missing');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
