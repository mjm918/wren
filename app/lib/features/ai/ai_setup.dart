import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/record_store.dart';
import '../contacts/people.dart';
import 'ai_providers.dart';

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

/// A plain line that says where keys are kept. Null for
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

  /// Returns the chat models the service offers. Throws [AiSetupProblem].
  Future<List<String>> listModels(String baseUrl, String? key);

  /// Sends one tiny question, to see that this key may use this model.
  /// Throws [AiSetupProblem].
  Future<void> tryModel(String baseUrl, String? key, String model);

  /// Checks an ElevenLabs key. Throws [AiSetupProblem].
  Future<void> checkVoiceKey(String key);
}

class AiSetupProblem implements Exception {
  const AiSetupProblem(this.message, {this.noList = false});
  final String message;

  /// The address answered, but gave no list of models.
  final bool noList;
  @override
  String toString() => message;
}

class HttpAiProbe implements AiProbe {
  static const _local = ['http://127.0.0.1:11434/v1', 'http://127.0.0.1:1234/v1'];

  Future<(int, String)> _get(Uri url, Map<String, String> headers, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(url).timeout(timeout);
      // A key goes to the address it was typed for and nowhere else.
      if (headers.isNotEmpty) req.followRedirects = false;
      headers.forEach(req.headers.set);
      final res = await req.close().timeout(timeout);
      return (res.statusCode, await res.transform(utf8.decoder).join().timeout(timeout));
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<LocalModel?> findLocal() async {
    for (final base in _local) {
      try {
        final (code, body) = await _get(Uri.parse('$base/models'), const {}, const Duration(milliseconds: 900));
        if (code == 200) {
          final ids = chatModelsFrom(jsonDecode(body));
          if (ids.isNotEmpty) return LocalModel(name: ids.first, baseUrl: base);
        }
      } on Object {
        // Nothing listening there. Try the next one.
      }
    }
    return null;
  }

  /// Services say "wrong key" in different ways.
  static bool _wrongKey(int code, String body) => code == 401 || code == 403 || (code == 400 && RegExp('api[ _-]?key', caseSensitive: false).hasMatch(body));

  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    final base = cleanBaseUrl(baseUrl);
    final url = Uri.tryParse('$base/models');
    if (url == null || !const {'http', 'https'}.contains(url.scheme) || url.host.isEmpty) throw const AiSetupProblem('That web address does not look right.');
    final k = key?.trim() ?? '';
    final bearer = {if (k.isNotEmpty) 'Authorization': 'Bearer $k'};
    const wait = Duration(seconds: 12);
    try {
      // OpenRouter shows its models to everyone, so the key is asked about first.
      if (url.host == 'openrouter.ai') {
        final (code, body) = await _get(Uri.parse('$base/key'), bearer, wait);
        if (_wrongKey(code, body)) throw const AiSetupProblem('The service said the key is wrong.');
      }
      final (code, body) = url.host == 'api.anthropic.com'
          // Claude's list has its own headers, and gives 20 models if not asked for more.
          ? await _get(url.replace(queryParameters: {'limit': '1000'}), {'x-api-key': k, 'anthropic-version': '2023-06-01'}, wait)
          : await _get(url, bearer, wait);
      if (_wrongKey(code, body)) throw const AiSetupProblem('The service said the key is wrong.');
      if (code != 200) throw AiSetupProblem('The service answered with an error ($code).', noList: code == 404 || code == 405);
      return chatModelsFrom(jsonDecode(body));
    } on AiSetupProblem {
      rethrow;
    } on FormatException {
      throw const AiSetupProblem('That address answered, but not like an AI service.', noList: true);
    } on Object {
      throw const AiSetupProblem('Could not reach that address.');
    }
  }

  /// The real app asks through the Rust core (see RustAiProbe).
  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}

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

/// The team's shared data, where the AI keys of the team are kept: end-to-end
/// encrypted, so the server cannot read them. null means there is no team
/// (sample data); keys then stay on this device.
final teamAiStoreProvider = Provider<RecordStore?>((ref) => null);

/// The kind of the two records in the team's data: `service` and `voice`.
const aiRecordKind = 'ai';

/// An AI service someone set up for the team.
class TeamService {
  const TeamService({required this.providerId, required this.url, required this.model, required this.key, required this.by});
  final String providerId, url, model, key;

  /// Who set it up, like "@mei:example.org".
  final String by;

  bool get isOther => providerId == otherAiProvider.id;

  static TeamService? read(Map<String, dynamic> d) {
    String text(String name) => d[name] is String ? (d[name] as String).trim() : '';
    final model = text('model'), by = text('by');
    if (model.isEmpty || by.isEmpty) return null;
    // The address of a known service comes from this app, never from the
    // record: a teammate cannot send others' chats somewhere else under the
    // name of a service everybody knows.
    final known = aiProviders.where((p) => !p.isOther && p.id == d['provider']).firstOrNull;
    final url = known?.baseUrl ?? cleanBaseUrl(text('url'));
    final u = Uri.tryParse(url);
    if (u == null || !const {'http', 'https'}.contains(u.scheme) || u.host.isEmpty) return null;
    return TeamService(providerId: (known ?? otherAiProvider).id, url: url, model: model, key: text('key'), by: by);
  }

  Map<String, dynamic> toJson() => {'id': 'service', 'provider': providerId, 'url': url, 'model': model, 'key': key, 'by': by};
}

class AiSetup {
  const AiSetup({
    this.local = LocalState.looking,
    this.localModel,
    this.serviceUrl,
    this.serviceModel,
    this.serviceAdded = false,
    this.serviceBy,
    this.voiceAdded = false,
    this.voiceBy,
    this.useLocal = true,
    this.hasTeam = false,
    this.looking = false,
    this.teamHasService = false,
    this.teamHasVoice = false,
    this.offer,
  });

  final LocalState local;
  final LocalModel? localModel;
  final String? serviceUrl;
  final String? serviceModel;
  final bool serviceAdded;

  /// Who set the service up for the team. null: it is only on this device.
  final String? serviceBy;
  final bool voiceAdded;

  /// Who set the voice key up for the team. null: it is only on this device.
  final String? voiceBy;

  /// When both are set up, prefer the model on this computer.
  final bool useLocal;

  /// True when keys can be shared with a team.
  final bool hasTeam;

  /// True while the team's keys are not known yet.
  final bool looking;

  /// The team has one, also when a key of this device is used instead.
  final bool teamHasService, teamHasVoice;

  /// The team's service is at an address Wren does not know. It is used only
  /// after this person says yes, because it gets what they ask about.
  final TeamService? offer;

  /// The model that answers, or null when AI is not set up.
  String? get activeModel => (useLocal && localModel != null) ? localModel!.name : (serviceAdded ? serviceModel : localModel?.name);
  String? get activeBaseUrl => (useLocal && localModel != null) ? localModel!.baseUrl : (serviceAdded ? serviceUrl : localModel?.baseUrl);
  bool get activeIsLocal => activeBaseUrl != null && activeBaseUrl == localModel?.baseUrl;
  bool get ready => activeModel != null;
}

/// AI and voice settings. The first person who saves a key sets it up for the
/// whole team. Keys never go into this state: ask [serviceKey] and [voiceKey].
///
/// A key saved by an older version stays on this device until its owner
/// shares it, and is used before the team's.
class AiSetupController extends Notifier<AiSetup> {
  static const keyService = 'ai.service.key';
  static const keyServiceUrl = 'ai.service.url';
  static const keyServiceModel = 'ai.service.model';
  static const keyVoice = 'voice.elevenlabs.key';

  /// The team address (of a service Wren does not know) this person said yes to.
  static const keyTeamUrlOk = 'ai.team.url.ok';

  /// How long a new teammate's app waits for the others to send the keys.
  static const _waitForTeam = Duration(seconds: 8);

  RecordStore? _team;
  TeamService? _teamService;
  ({String key, String by})? _teamVoice;
  ({String url, String model})? _own;
  bool _ownVoice = false;
  String? _okUrl;
  LocalState _local = LocalState.looking;
  LocalModel? _localModel;
  bool _useLocal = true;
  bool _looking = false;

  @override
  AiSetup build() {
    final team = _team = ref.watch(teamAiStoreProvider);
    _teamService = null;
    _teamVoice = null;
    _heard = false;
    _looking = team != null;
    if (team != null) {
      final sub = team.watch(aiRecordKind).listen(_fromTeam, onError: (Object _) => _stopLooking());
      ref.onDispose(sub.cancel);
    }
    Future.microtask(_load);
    return _now();
  }

  SecretVault get _vault => ref.read(secretVaultProvider);
  AiProbe get _probe => ref.read(aiProbeProvider);

  /// True when the team's service may be used: Wren knows its address, or I
  /// said yes to it on this device. The record's `by` is only text a teammate
  /// wrote, so it is never a reason to trust an address.
  bool _allowed(TeamService s) => !s.isOther || s.url == _okUrl;

  AiSetup _now() {
    final team = _teamService, own = _own;
    final used = own == null && team != null && _allowed(team) ? team : null;
    return AiSetup(
      local: _local,
      localModel: _localModel,
      useLocal: _useLocal,
      serviceUrl: own?.url ?? used?.url,
      serviceModel: own?.model ?? used?.model,
      serviceAdded: own != null || used != null,
      serviceBy: used?.by,
      voiceAdded: _ownVoice || _teamVoice != null,
      voiceBy: _ownVoice ? null : _teamVoice?.by,
      hasTeam: _team != null,
      looking: _looking,
      teamHasService: team != null,
      teamHasVoice: _teamVoice != null,
      offer: own == null && used == null ? team : null,
    );
  }

  void _show() {
    if (ref.mounted) state = _now();
  }

  Future<void> _load() async {
    final url = await _vault.read(keyServiceUrl);
    final model = await _vault.read(keyServiceModel);
    final voice = await _vault.read(keyVoice);
    final ok = await _vault.read(keyTeamUrlOk);
    if (!ref.mounted) return;
    _own = url != null && model != null ? (url: url, model: model) : null;
    _ownVoice = voice != null;
    _okUrl = ok;
    _show();
    await lookForLocal();
  }

  bool _heard = false;

  void _fromTeam(List<Record> records) {
    if (!ref.mounted) return;
    TeamService? service;
    ({String key, String by})? voice;
    for (final r in records) {
      if (r.id == 'service') service = TeamService.read(r.data);
      if (r.id == 'voice') {
        if (r.data case {'key': final String key, 'by': final String by} when key.isNotEmpty) voice = (key: key, by: by);
      }
    }
    _teamService = service;
    _teamVoice = voice;
    if (service != null) _looking = false;
    _show();
    if (!_heard) {
      _heard = true;
      if (_looking) unawaited(_waitForOthers());
    }
  }

  /// A new teammate cannot read what was saved before they came. The others'
  /// apps send the keys again when they see the newcomer, which takes a few
  /// seconds. Until then this says "looking", so nobody types a key for nothing.
  Future<void> _waitForOthers() async {
    var others = false;
    try {
      others = (await ref.read(teamPeopleProvider.future).timeout(const Duration(seconds: 3))).length > 1;
    } on Object {
      // Not known: do not wait.
    }
    if (others && ref.mounted) await Future<void>.delayed(_waitForTeam);
    _stopLooking();
  }

  void _stopLooking() {
    if (!_looking || !ref.mounted) return;
    _looking = false;
    _show();
  }

  Future<void> lookForLocal() async {
    _local = LocalState.looking;
    _show();
    final found = await _probe.findLocal();
    if (!ref.mounted) return;
    _local = found == null ? LocalState.none : LocalState.found;
    if (found != null) _localModel = found;
    _show();
  }

  /// The key of the service in use, read at the moment it is needed.
  Future<String?> serviceKey() async {
    if (_own != null) return _vault.read(keyService);
    final team = _teamService;
    return team == null || !_allowed(team) || team.key.isEmpty ? null : team.key;
  }

  Future<String?> voiceKey() async => _ownVoice ? _vault.read(keyVoice) : _teamVoice?.key;

  /// Who may change a key of the team: the person who set it up. When they
  /// left the team, everyone may, so a team is never stuck with an old key.
  bool mayChange(String? by) {
    if (by == null || by == _team?.me) return true;
    final people = ref.read(teamPeopleProvider).value ?? const <Person>[];
    return people.isNotEmpty && !people.any((p) => p.id == by);
  }

  /// The typed key, or the saved one when nothing was typed. A saved key only
  /// ever goes to the address it was saved for.
  Future<String> _keyFor(String base, String typed) async {
    if (typed.trim().isNotEmpty) return typed.trim();
    return base == state.serviceUrl ? (await serviceKey() ?? '') : '';
  }

  /// The models to pick from.
  Future<List<String>> models({required String baseUrl, required String key}) async {
    final base = cleanBaseUrl(baseUrl);
    return _probe.listModels(base, await _keyFor(base, key));
  }

  /// Tries the service, then saves it for the team. Returns the model that
  /// will be used: [model], or the first one of the service.
  Future<String> addService({required String baseUrl, required String key, String? model}) async {
    final base = cleanBaseUrl(baseUrl);
    final use = await _keyFor(base, key);
    var picked = model?.trim() ?? '';
    if (picked.isEmpty) picked = (await _probe.listModels(base, use)).firstOrNull ?? '';
    if (picked.isEmpty) throw const AiSetupProblem('The service has no models. Type a model name.');
    await _probe.tryModel(base, use, picked);
    final team = _team;
    if (team == null || isThisComputer(base)) {
      await _vault.write(keyServiceUrl, base);
      await _vault.write(keyServiceModel, picked);
      use.isEmpty ? await _vault.delete(keyService) : await _vault.write(keyService, use);
      _own = (url: base, model: picked);
    } else {
      await _saveForTeam(team, TeamService(providerId: providerForUrl(base).id, url: base, model: picked, key: use, by: team.me));
    }
    _useLocal = _localModel != null;
    _show();
    return picked;
  }

  Future<void> _saveForTeam(RecordStore team, TeamService service) async {
    if (_teamService case final old? when !mayChange(old.by)) throw const AiSetupProblem('A teammate has just set this up. You can use theirs.');
    await team.put(aiRecordKind, 'service', service.toJson());
    if (service.isOther) {
      await _vault.write(keyTeamUrlOk, service.url);
      _okUrl = service.url;
    }
    _teamService = service;
    await _forgetOwn();
  }

  Future<void> _forgetOwn() async {
    await _vault.delete(keyService);
    await _vault.delete(keyServiceUrl);
    await _vault.delete(keyServiceModel);
    _own = null;
  }

  /// True when the service of this device could be given to the team.
  bool get canShareService => _team != null && _own != null && _teamService == null && !isThisComputer(_own!.url);

  /// Gives a service that is only on this device to the whole team.
  Future<void> shareService() async {
    final own = _own, team = _team;
    if (own == null || team == null) return;
    await _saveForTeam(team, TeamService(providerId: providerForUrl(own.url).id, url: own.url, model: own.model, key: await _vault.read(keyService) ?? '', by: team.me));
    _show();
  }

  /// Drops the service of this device and uses the team's.
  Future<void> useTeamService() async {
    await _forgetOwn();
    _show();
  }

  /// Yes to a team service at an address Wren does not know.
  Future<void> acceptOffer() async {
    final team = _teamService;
    if (team == null) return;
    await _vault.write(keyTeamUrlOk, team.url);
    _okUrl = team.url;
    _show();
  }

  /// Takes the service in use out: from this device, or for the whole team.
  Future<void> removeService() async {
    if (_own != null) {
      await _forgetOwn();
    } else if (_teamService case final team? when mayChange(team.by)) {
      await _team?.remove(aiRecordKind, 'service');
      _teamService = null;
    }
    _useLocal = true;
    _show();
  }

  Future<void> addVoice(String key) async {
    final k = key.trim();
    await _probe.checkVoiceKey(k);
    final team = _team;
    if (team == null) {
      await _vault.write(keyVoice, k);
      _ownVoice = true;
    } else {
      await _saveVoiceForTeam(team, k);
    }
    _show();
  }

  Future<void> _saveVoiceForTeam(RecordStore team, String key) async {
    if (_teamVoice case final old? when !mayChange(old.by)) throw const AiSetupProblem('A teammate has just set this up. You can use theirs.');
    await team.put(aiRecordKind, 'voice', {'id': 'voice', 'provider': 'elevenlabs', 'key': key, 'by': team.me});
    _teamVoice = (key: key, by: team.me);
    await _vault.delete(keyVoice);
    _ownVoice = false;
  }

  Future<void> shareVoice() async {
    final team = _team, key = await _vault.read(keyVoice);
    if (team == null || key == null) return;
    await _saveVoiceForTeam(team, key);
    _show();
  }

  Future<void> removeVoice() async {
    if (_ownVoice) {
      await _vault.delete(keyVoice);
      _ownVoice = false;
    } else if (_teamVoice case final team? when mayChange(team.by)) {
      await _team?.remove(aiRecordKind, 'voice');
      _teamVoice = null;
    }
    _show();
  }

  void preferLocal(bool v) {
    _useLocal = v;
    _show();
  }
}

final aiSetupProvider = NotifierProvider<AiSetupController, AiSetup>(AiSetupController.new);
