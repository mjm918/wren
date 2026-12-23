import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/select.dart';
import '../../widgets/surfaces.dart';
import '../contacts/people.dart';
import 'ai_providers.dart';
import 'ai_setup.dart';

/// The three ways to connect AI: a model on this computer, a service picked
/// from a list, and ElevenLabs voice. Used in sign-in and in Settings.
///
/// The first person who saves a key sets it up for the whole team.
class AiSetupCard extends ConsumerStatefulWidget {
  const AiSetupCard({super.key, this.onError, this.canRemove = false});

  /// Gets the problem to show, or null when it is gone.
  final ValueChanged<String?>? onError;

  /// Settings lets you change a key or take it out. Sign-in does not need that.
  final bool canRemove;

  @override
  ConsumerState<AiSetupCard> createState() => _AiSetupCardState();
}

enum _Form { service, voice }

class _AiSetupCardState extends ConsumerState<AiSetupCard> {
  final _voice = TextEditingController();
  _Form? _open;
  bool _busy = false;

  @override
  void dispose() {
    _voice.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() run) async {
    if (_busy) return;
    setState(() => _busy = true);
    widget.onError?.call(null);
    try {
      await run();
      if (mounted) {
        setState(() => _open = null);
        _voice.clear();
      }
    } on Object catch (e) {
      if (mounted) widget.onError?.call(e is AiSetupProblem ? e.message : 'Could not save. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(_Form what) {
    widget.onError?.call(null);
    setState(() => _open = _open == what ? null : what);
  }

  /// "Aina", or a name made from the id when the list does not have them.
  String _name(String id, List<Person> people) =>
      people.where((p) => p.id == id).firstOrNull?.name ?? (id.startsWith('@') ? id.substring(1).split(':').first : id);

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(aiSetupProvider);
    final setup = ref.read(aiSetupProvider.notifier);
    final kept = ref.watch(secretsNoteProvider);
    final people = ref.watch(teamPeopleProvider).value ?? const <Person>[];
    final me = ref.watch(teamAiStoreProvider)?.me;
    final offer = ai.offer;

    String from(String? by) => by == null || by == me ? '' : ', from ${_name(by, people)}';

    // As wide as its longest word, so it stays put when the word changes.
    Widget toggle(_Form what, String closed) => SizedBox(
          width: 76,
          child: WButton(label: _open == what ? 'Close' : closed, expand: true, onTap: _busy ? null : () => _toggle(what)),
        );

    Widget added(_Form what, String? by) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.canRemove && setup.mayChange(by)) ...[toggle(what, 'Change'), const SizedBox(width: 10)] else ...[Text('Added', style: t.label), const SizedBox(width: 8)],
            const SetupTick(),
          ],
        );

    final shareNote = ai.hasTeam ? 'Everyone in your team can use this key, and their devices hold a copy. The server cannot read it.' : kept;

    return WCard(
      child: Column(
        children: [
          _AiRow(
            icon: WIcons.laptop,
            title: 'On this $deviceWord',
            sub: switch (ai.local) {
              LocalState.looking => 'Looking for a model on this $deviceWord.',
              LocalState.found => 'Found. Nothing leaves this $deviceWord.',
              LocalState.none => 'No model found. Start Ollama or LM Studio.',
            },
            trailing: switch (ai.local) {
              LocalState.looking => const ShimmerText('Looking…'),
              LocalState.found => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(ai.localModel!.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
                    ),
                    const SizedBox(width: 8),
                    const SetupTick(),
                  ],
                ),
              LocalState.none => WButton(label: 'Look again', onTap: setup.lookForLocal),
            },
          ),
          const Hairline(indent: 56),
          _AiRow(
            icon: WIcons.cloud,
            title: ai.serviceAdded ? serviceNameFor(ai.serviceUrl ?? '') : 'AI service',
            sub: ai.serviceAdded
                ? '${ai.serviceModel}${from(ai.serviceBy)}'
                : offer != null
                    ? '${serviceNameFor(offer.url)}${from(offer.by)}'
                    : ai.looking
                        ? 'Checking if your team has one.'
                        : 'Pick a provider and paste a key.',
            trailing: ai.serviceAdded
                ? added(_Form.service, ai.serviceBy)
                : offer != null
                    ? WButton(label: 'Use it', primary: true, onTap: _busy ? null : () => _run(setup.acceptOffer))
                    : ai.looking
                        ? const ShimmerText('Looking…')
                        : toggle(_Form.service, 'Add key'),
          ),
          if (offer != null) _NoteRow('What you ask the AI will go to this address.'),
          if (ai.serviceAdded && ai.serviceBy == null && ai.hasTeam && widget.canRemove)
            if (ai.teamHasService)
              _NoteRow('Only you use this key. Your team has one too.', label: 'Use the team\'s', onTap: _busy ? null : () => _run(setup.useTeamService))
            else if (setup.canShareService)
              _NoteRow('Only you can use this key.', label: 'Share with team', onTap: _busy ? null : () => _run(setup.shareService)),
          _Expand(
            open: _open == _Form.service && (!ai.serviceAdded || setup.mayChange(ai.serviceBy)) && offer == null && !(ai.looking && !ai.serviceAdded),
            child: _ServiceForm(
              busy: _busy,
              note: shareNote,
              onError: widget.onError,
              onSave: (url, key, model) => _run(() => setup.addService(baseUrl: url, key: key, model: model)),
              onRemove: ai.serviceAdded ? () => _run(setup.removeService) : null,
            ),
          ),
          const Hairline(indent: 56),
          _AiRow(
            icon: WIcons.audioLines,
            title: 'ElevenLabs voice',
            sub: 'Live captions, read aloud, voice chat${ai.voiceAdded ? from(ai.voiceBy) : ''}.',
            trailing: ai.voiceAdded
                ? added(_Form.voice, ai.voiceBy)
                : ai.looking
                    ? const ShimmerText('Looking…')
                    : toggle(_Form.voice, 'Add key'),
          ),
          if (ai.voiceAdded && ai.voiceBy == null && ai.hasTeam && !ai.teamHasVoice && widget.canRemove)
            _NoteRow('Only you can use this key.', label: 'Share with team', onTap: _busy ? null : () => _run(setup.shareVoice)),
          _Expand(
            open: _open == _Form.voice && (!ai.voiceAdded || setup.mayChange(ai.voiceBy)) && !(ai.looking && !ai.voiceAdded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WField(
                    controller: _voice,
                    height: 32,
                    radius: 9,
                    obscure: true,
                    hint: ai.voiceAdded ? 'New ElevenLabs key' : 'ElevenLabs key',
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onChanged: (_) => setState(() {}),
                  ),
                  if (shareNote != null) ...[const SizedBox(height: 6), _KeptNote(shareNote)],
                  const SizedBox(height: 10),
                  _FormButtons(
                    onRemove: ai.voiceAdded && !_busy ? () => _run(setup.removeVoice) : null,
                    label: _busy ? 'Checking…' : 'Save',
                    onTap: _busy || _voice.text.trim().isEmpty ? null : () => _run(() => setup.addVoice(_voice.text)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Provider, then key, then a model from the provider's own list.
class _ServiceForm extends ConsumerStatefulWidget {
  const _ServiceForm({required this.busy, required this.note, required this.onError, required this.onSave, required this.onRemove});
  final bool busy;
  final String? note;
  final ValueChanged<String?>? onError;
  final void Function(String url, String key, String model) onSave;
  final VoidCallback? onRemove;

  @override
  ConsumerState<_ServiceForm> createState() => _ServiceFormState();
}

class _ServiceFormState extends ConsumerState<_ServiceForm> {
  final _url = TextEditingController();
  final _key = TextEditingController();
  final _typed = TextEditingController();
  AiProvider? _provider;
  String? _model;
  List<String>? _models;
  bool _loading = false;

  /// The service gives no list, so the model's name is typed.
  bool _noList = false;
  Timer? _soon;
  int _ask = 0;

  /// The address in use now, whose saved key can be used again.
  String? _savedUrl;

  @override
  void initState() {
    super.initState();
    final ai = ref.read(aiSetupProvider);
    if (ai.serviceAdded) {
      _savedUrl = ai.serviceUrl;
      _provider = providerForUrl(ai.serviceUrl!);
      if (_provider!.isOther) _url.text = ai.serviceUrl!;
      _model = ai.serviceModel;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  @override
  void dispose() {
    _soon?.cancel();
    _url.dispose();
    _key.dispose();
    _typed.dispose();
    super.dispose();
  }

  String get _address => cleanBaseUrl(_provider?.isOther ?? true ? _url.text : _provider!.baseUrl);
  bool get _hasKey => _key.text.trim().isNotEmpty || (_savedUrl != null && _address == _savedUrl);
  bool get _canLoad => _provider != null && _address.isNotEmpty && (_hasKey || _provider!.isOther);

  void _forgetModels() {
    _soon?.cancel();
    _ask++;
    _models = null;
    _model = null;
    _noList = false;
    _loading = false;
    _typed.clear();
    widget.onError?.call(null);
  }

  void _pickProvider(AiProvider p) {
    if (p == _provider) return;
    setState(() {
      _provider = p;
      // A key typed for one company must not go to another one.
      _key.clear();
      _forgetModels();
    });
    if (_canLoad && !p.isOther) _load();
  }

  void _keyChanged(String _) {
    setState(_forgetModels);
    // A typed web address is only asked after a click: half an address could
    // be somebody else's, and the key would go there.
    if (_provider!.isOther || _key.text.trim().length < 8) return;
    _soon = Timer(const Duration(milliseconds: 600), _load);
  }

  Future<void> _load() async {
    if (!mounted || !_canLoad) return;
    _soon?.cancel();
    final ask = ++_ask;
    widget.onError?.call(null);
    setState(() => _loading = true);
    try {
      final models = await ref.read(aiSetupProvider.notifier).models(baseUrl: _address, key: _key.text);
      if (!mounted || ask != _ask) return;
      setState(() {
        _models = models;
        _noList = models.isEmpty;
        // The model in use stays picked, also when the list left it out.
        if (_model != null && !models.contains(_model)) _models = [_model!, ...models];
      });
    } on AiSetupProblem catch (e) {
      if (!mounted || ask != _ask) return;
      widget.onError?.call(e.message);
      // Some small services have no list. Their model's name can be typed.
      if (_provider!.isOther && e.noList) setState(() => _noList = true);
    } finally {
      if (mounted && ask == _ask) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider;
    final ready = _models != null || _noList;
    final model = _noList ? _typed.text.trim() : (_model ?? '');
    const pad = EdgeInsets.symmetric(horizontal: 10);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WSelect<AiProvider>(hint: 'Provider', items: aiProviders, value: provider, labelOf: (p) => p.name, enabled: !widget.busy, onPick: _pickProvider),
          if (provider != null) ...[
            if (provider.isOther) ...[
              const SizedBox(height: 8),
              WField(controller: _url, height: 32, radius: 9, hint: 'Web address, like https://ai.example.com/v1', padding: pad, onChanged: (_) => setState(_forgetModels), onSubmitted: (_) => _load()),
            ],
            const SizedBox(height: 8),
            WField(
              key: ValueKey(provider.id),
              controller: _key,
              height: 32,
              radius: 9,
              obscure: true,
              autofocus: !provider.isOther && _savedUrl == null,
              hint: _savedUrl != null && _address == _savedUrl ? 'Key (saved)' : 'Key',
              padding: pad,
              onChanged: _keyChanged,
              onSubmitted: (_) => _load(),
            ),
            if (widget.note case final note? when !isThisComputer(_address)) ...[const SizedBox(height: 6), _KeptNote(note)],
            const SizedBox(height: 8),
            if (_noList)
              WField(controller: _typed, height: 32, radius: 9, hint: 'Model name', padding: pad, onChanged: (_) => setState(() {}))
            else
              WSelect<String>(
                hint: _loading ? 'Getting the models…' : 'Model',
                items: _models ?? const [],
                value: _model,
                labelOf: (m) => m,
                enabled: !widget.busy && _models != null,
                onPick: (m) => setState(() => _model = m),
              ),
          ],
          const SizedBox(height: 10),
          _FormButtons(
            onRemove: widget.busy ? null : widget.onRemove,
            label: widget.busy
                ? 'Checking…'
                : _loading
                    ? 'Loading…'
                    : ready
                        ? 'Save'
                        : 'Get models',
            onTap: widget.busy || _loading
                ? null
                : ready
                    ? (model.isEmpty ? null : () => widget.onSave(_address, _key.text, model))
                    : (_canLoad ? _load : null),
          ),
        ],
      ),
    );
  }
}

/// Remove on the left, the main button last, on the right.
class _FormButtons extends StatelessWidget {
  const _FormButtons({required this.label, required this.onTap, this.onRemove});
  final String label;
  final VoidCallback? onTap, onRemove;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          if (onRemove != null) WButton(label: 'Remove', height: 32, radius: 8, onTap: onRemove),
          const Spacer(),
          Opacity(
            opacity: onTap == null ? .5 : 1,
            child: SizedBox(width: 104, child: WButton(label: label, primary: true, height: 32, radius: 8, expand: true, onTap: onTap)),
          ),
        ],
      );
}

/// A line under a row, with one button at its end.
class _NoteRow extends StatelessWidget {
  const _NoteRow(this.text, {this.label, this.onTap});
  final String text;
  final String? label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(56, 0, 12, 10),
        child: Row(
          children: [
            Expanded(child: Text(text, style: context.wt.caption)),
            if (label != null) ...[const SizedBox(width: 10), WButton(label: label!, onTap: onTap)],
          ],
        ),
      );
}

class _Expand extends StatelessWidget {
  const _Expand({required this.open, required this.child});
  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: const Duration(milliseconds: 260),
        curve: WMotion.easeOut,
        alignment: Alignment.topCenter,
        child: open ? child.animate().fadeIn(duration: const Duration(milliseconds: 90)) : const SizedBox(width: double.infinity),
      );
}

/// The small green tick for "this is set up".
class SetupTick extends StatelessWidget {
  const SetupTick({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(color: context.wt.ok, shape: BoxShape.circle),
        child: const Icon(WIcons.check, size: 12, color: Colors.white),
      ).pop(origin: Alignment.center);
}

class _AiRow extends StatelessWidget {
  const _AiRow({required this.icon, required this.title, required this.sub, required this.trailing});
  final IconData icon;
  final String title;
  final String sub;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(11, 10, 12, 10),
      child: Row(
        children: [
          GlyphTile(icon: icon, size: 34),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ],
            ),
          ),
          const SizedBox(width: 10),
          trailing,
        ],
      ),
    );
  }
}

/// Where the key will be kept, under the key field.
class _KeptNote extends StatelessWidget {
  const _KeptNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 1, left: 2), child: Icon(WIcons.lock, size: 12, color: t.t2)),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: t.caption)),
      ],
    );
  }
}
