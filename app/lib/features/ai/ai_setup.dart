import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Where secrets (AI keys) are kept on this device.
abstract class SecretVault {
  Future<String?> read(String name);
  Future<void> write(String name, String value);
  Future<void> delete(String name);
}

class MemoryVault implements SecretVault {
  final _m = <String, String>{};
  @override
  Future<String?> read(String name) async => _m[name];
  @override
  Future<void> write(String name, String value) async => _m[name] = value;
  @override
  Future<void> delete(String name) async => _m.remove(name);
}

final secretVaultProvider = Provider<SecretVault>((ref) => MemoryVault());

/// A plain line that says where keys and passwords are kept. Null for
/// sample data, where nothing is saved.
final secretsNoteProvider = Provider<String?>((ref) => null);

class LocalModel {
  const LocalModel({required this.name, required this.baseUrl});
  final String name;
  final String baseUrl;
}

/// Talks to AI servers during setup. Swapped for a fake in tests.
abstract class AiProbe {
  /// Looks for a model server running on this computer.
  Future<LocalModel?> findLocal();

  /// Returns the model names the service offers. Throws [AiSetupProblem].
  Future<List<String>> listModels(String baseUrl, String? key);

  /// Checks an ElevenLabs key. Throws [AiSetupProblem].
  Future<void> checkVoiceKey(String key);
}

class AiSetupProblem implements Exception {
  const AiSetupProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

class HttpAiProbe implements AiProbe {
  static const _local = ['http://127.0.0.1:11434/v1', 'http://127.0.0.1:1234/v1'];

  Future<(int, String)> _get(Uri url, Map<String, String> headers, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(url).timeout(timeout);
      headers.forEach(req.headers.set);
      final res = await req.close().timeout(timeout);
      return (res.statusCode, await res.transform(utf8.decoder).join().timeout(timeout));
    } finally {
      client.close(force: true);
    }
  }

  List<String> _ids(String body) {
    final data = (jsonDecode(body) as Map<String, dynamic>)['data'];
    return [for (final m in (data as List? ?? const [])) (m as Map)['id'].toString()];
  }

  @override
  Future<LocalModel?> findLocal() async {
    for (final base in _local) {
      try {
        final (code, body) = await _get(Uri.parse('$base/models'), const {}, const Duration(milliseconds: 900));
        if (code == 200) {
          final ids = _ids(body);
          if (ids.isNotEmpty) return LocalModel(name: ids.first, baseUrl: base);
        }
      } on Object {
        // Nothing listening there. Try the next one.
      }
    }
    return null;
  }

  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final Uri url;
    try {
      url = Uri.parse('$base/models');
      if (!url.hasScheme || url.host.isEmpty) throw const FormatException();
    } on FormatException {
      throw const AiSetupProblem('That web address does not look right.');
    }
    try {
      final (code, body) = await _get(url, {if (key != null && key.isNotEmpty) 'Authorization': 'Bearer $key'}, const Duration(seconds: 12));
      if (code == 401 || code == 403) throw const AiSetupProblem('The service said the key is wrong.');
      if (code != 200) throw AiSetupProblem('The service answered with an error ($code).');
      return _ids(body);
    } on AiSetupProblem {
      rethrow;
    } on Object {
      throw const AiSetupProblem('Could not reach that address.');
    }
  }

  @override
  Future<void> checkVoiceKey(String key) async {
    try {
      final (code, _) = await _get(Uri.parse('https://api.elevenlabs.io/v1/voices'), {'xi-api-key': key}, const Duration(seconds: 12));
      if (code == 401 || code == 403) throw const AiSetupProblem('ElevenLabs said the key is wrong.');
      if (code != 200) throw AiSetupProblem('ElevenLabs answered with an error ($code).');
    } on AiSetupProblem {
      rethrow;
    } on Object {
      throw const AiSetupProblem('Could not reach ElevenLabs.');
    }
  }
}

final aiProbeProvider = Provider<AiProbe>((ref) => HttpAiProbe());

enum LocalState { looking, found, none }

class AiSetup {
  const AiSetup({
    this.local = LocalState.looking,
    this.localModel,
    this.serviceUrl,
    this.serviceModel,
    this.serviceAdded = false,
    this.voiceAdded = false,
    this.useLocal = true,
  });

  final LocalState local;
  final LocalModel? localModel;
  final String? serviceUrl;
  final String? serviceModel;
  final bool serviceAdded;
  final bool voiceAdded;

  /// When both are set up, prefer the model on this computer.
  final bool useLocal;

  /// The model that answers, or null when AI is not set up.
  String? get activeModel => (useLocal && localModel != null) ? localModel!.name : (serviceAdded ? serviceModel : localModel?.name);
  String? get activeBaseUrl => (useLocal && localModel != null) ? localModel!.baseUrl : (serviceAdded ? serviceUrl : localModel?.baseUrl);
  bool get activeIsLocal => activeBaseUrl != null && activeBaseUrl == localModel?.baseUrl;
  bool get ready => activeModel != null;

  AiSetup copyWith({
    LocalState? local,
    LocalModel? localModel,
    String? serviceUrl,
    String? serviceModel,
    bool? serviceAdded,
    bool? voiceAdded,
    bool? useLocal,
  }) =>
      AiSetup(
        local: local ?? this.local,
        localModel: localModel ?? this.localModel,
        serviceUrl: serviceUrl ?? this.serviceUrl,
        serviceModel: serviceModel ?? this.serviceModel,
        serviceAdded: serviceAdded ?? this.serviceAdded,
        voiceAdded: voiceAdded ?? this.voiceAdded,
        useLocal: useLocal ?? this.useLocal,
      );
}

/// AI and voice settings. Keys stay in the vault and never go into this state.
class AiSetupController extends Notifier<AiSetup> {
  static const keyService = 'ai.service.key';
  static const keyServiceUrl = 'ai.service.url';
  static const keyServiceModel = 'ai.service.model';
  static const keyVoice = 'voice.elevenlabs.key';

  @override
  AiSetup build() {
    Future.microtask(_load);
    return const AiSetup();
  }

  SecretVault get _vault => ref.read(secretVaultProvider);
  AiProbe get _probe => ref.read(aiProbeProvider);

  Future<void> _load() async {
    final url = await _vault.read(keyServiceUrl);
    final model = await _vault.read(keyServiceModel);
    final voice = await _vault.read(keyVoice);
    if (!ref.mounted) return;
    state = state.copyWith(serviceUrl: url, serviceModel: model, serviceAdded: url != null && model != null, voiceAdded: voice != null);
    await lookForLocal();
  }

  Future<void> lookForLocal() async {
    state = state.copyWith(local: LocalState.looking);
    final found = await _probe.findLocal();
    if (!ref.mounted) return;
    state = found == null ? state.copyWith(local: LocalState.none) : state.copyWith(local: LocalState.found, localModel: found);
  }

  /// Checks the service, then saves it. Returns the model that will be used.
  Future<String> addService({required String baseUrl, required String key, String? model}) async {
    final models = await _probe.listModels(baseUrl, key);
    final picked = (model != null && model.trim().isNotEmpty) ? model.trim() : (models.isEmpty ? null : models.first);
    if (picked == null) throw const AiSetupProblem('The service has no models. Type a model name.');
    final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    await _vault.write(keyServiceUrl, base);
    await _vault.write(keyServiceModel, picked);
    if (key.isNotEmpty) await _vault.write(keyService, key);
    state = state.copyWith(serviceUrl: base, serviceModel: picked, serviceAdded: true, useLocal: state.localModel != null);
    return picked;
  }

  Future<void> addVoice(String key) async {
    await _probe.checkVoiceKey(key.trim());
    await _vault.write(keyVoice, key.trim());
    state = state.copyWith(voiceAdded: true);
  }

  void preferLocal(bool v) => state = state.copyWith(useLocal: v);

  Future<void> removeService() async {
    await _vault.delete(keyService);
    await _vault.delete(keyServiceUrl);
    await _vault.delete(keyServiceModel);
    final s = state;
    state = AiSetup(local: s.local, localModel: s.localModel, voiceAdded: s.voiceAdded, useLocal: true);
  }

  Future<void> removeVoice() async {
    await _vault.delete(keyVoice);
    state = state.copyWith(voiceAdded: false);
  }
}

final aiSetupProvider = NotifierProvider<AiSetupController, AiSetup>(AiSetupController.new);
