import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';

/// Start a chat with one person, or make a channel for a group.
class NewChatSheet extends ConsumerStatefulWidget {
  const NewChatSheet({super.key});

  @override
  ConsumerState<NewChatSheet> createState() => _NewChatSheetState();
}

class _NewChatSheetState extends ConsumerState<NewChatSheet> {
  final _search = TextEditingController();
  final _name = TextEditingController();
  Timer? _wait;
  int _run = 0;
  int _mode = 0; // 0 person, 1 channel
  bool _looking = false;
  bool _busy = false;
  String? _error;
  List<PersonRef> _found = const [];
  final _picked = <String, PersonRef>{};

  @override
  void initState() {
    super.initState();
    _find('');
  }

  @override
  void dispose() {
    _wait?.cancel();
    _search.dispose();
    _name.dispose();
    super.dispose();
  }

  void _close() => ref.set(newChatOpenProvider, false);

  void _onSearch(String q) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 250), () => _find(q));
  }

  Future<void> _find(String q) async {
    final run = ++_run;
    setState(() => _looking = true);
    List<PersonRef> found = const [];
    String? error;
    try {
      found = await ref.read(chatRepositoryProvider).findPeople(q);
    } on Object {
      error = 'Could not look for people. Try again.';
    }
    if (!mounted || run != _run) return;
    setState(() {
      _looking = false;
      _found = found;
      _error = error;
    });
  }

  Future<void> _go(Future<String> Function() make) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await make();
      if (!mounted) return;
      ref.set(selectedChatProvider, id);
      _close();
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'That did not work. Try again.';
        });
      }
    }
  }

  void _tapPerson(PersonRef p) {
    if (_mode == 0) {
      _go(() => ref.read(chatRepositoryProvider).startChat(p.id));
    } else {
      setState(() {
        _error = null;
        _picked.containsKey(p.id) ? _picked.remove(p.id) : _picked[p.id] = p;
      });
    }
  }

  void _create() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the channel a name.');
      return;
    }
    _go(() => ref.read(chatRepositoryProvider).createChannel(name, _picked.keys.toList()));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    // People already picked stay in view, even when the search no longer finds them.
    final rows = [
      if (_mode == 1)
        for (final p in _picked.values)
          if (!_found.any((f) => f.id == p.id)) p,
      ..._found,
    ];
    final typed = _search.text.trim().isNotEmpty;

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: _close,
            child: ColoredBox(color: t.scrim),
          ).animate().fadeIn(duration: const Duration(milliseconds: 200)),
        ),
        Align(
          alignment: const Alignment(0, -.35),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440, maxHeight: 520),
              child: PopPanel(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 48,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 18, right: 10),
                        child: Row(
                          children: [
                            Expanded(child: Text('New chat', style: t.title)),
                            WIconButton(icon: LucideIcons.x, label: 'Close', onTap: _close),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Segmented(
                        items: const ['Person', 'Channel'],
                        index: _mode,
                        onChanged: (i) => setState(() {
                          _mode = i;
                          _error = null;
                        }),
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: WMotion.easeOut,
                      alignment: Alignment.topCenter,
                      child: _mode == 1
                          ? Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              child: WField(
                                controller: _name,
                                hint: 'Channel name',
                                leading: Icon(LucideIcons.hash, size: 14, color: t.t3),
                                onChanged: (_) {
                                  if (_error != null) setState(() => _error = null);
                                },
                                onSubmitted: (_) => _create(),
                              ),
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: WField(
                        controller: _search,
                        autofocus: true,
                        hint: _mode == 0 ? 'Search people' : 'Add people',
                        leading: Icon(LucideIcons.search, size: 14, color: t.t3),
                        onChanged: _onSearch,
                      ),
                    ),
                    const Hairline(),
                    Flexible(
                      child: rows.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                              child: Text(
                                _looking ? 'Looking…' : (typed ? 'No one found with that name.' : 'Type a name to find someone on your team.'),
                                textAlign: TextAlign.center,
                                style: t.body.copyWith(color: t.t2),
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              itemCount: rows.length,
                              itemBuilder: (context, i) {
                                final p = rows[i];
                                return _PersonRow(
                                  person: p,
                                  index: i,
                                  picked: _mode == 1 ? _picked.containsKey(p.id) : null,
                                  onTap: _busy ? null : () => _tapPerson(p),
                                );
                              },
                            ),
                    ),
                    if (_error != null || _mode == 1) const Hairline(),
                    if (_error != null || _mode == 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _error ?? (_picked.isEmpty ? 'You can add people later too.' : '${_picked.length} ${_picked.length == 1 ? 'person' : 'people'} picked'),
                                style: t.caption.copyWith(color: _error != null ? t.bad : t.t2),
                              ),
                            ),
                            if (_mode == 1) WButton(label: _busy ? 'Creating…' : 'Create channel', primary: true, onTap: _busy ? null : _create),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ).animate().fadeIn(duration: const Duration(milliseconds: 180)).scaleXY(begin: .97, end: 1, duration: WMotion.rise, curve: WMotion.easeOut),
        ),
      ],
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person, required this.index, required this.picked, required this.onTap});
  final PersonRef person;
  final int index;

  /// null in "Person" mode. In "Channel" mode: is this person picked?
  final bool? picked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final showId = person.id != person.name && person.id.startsWith('@');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Pressable(
        onTap: onTap,
        label: person.name,
        selected: picked,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(color: s.pressed ? t.f3 : (s.hovered ? t.f2 : Colors.transparent), borderRadius: BorderRadius.circular(8)),
          child: Row(
            children: [
              Avatar(name: person.name, color: avatarColors[person.name.hashCode.abs() % avatarColors.length], size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.25)),
                    if (showId) Text(person.id, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(height: 1.25)),
                  ],
                ),
              ),
              if (picked != null)
                AnimatedSwitcher(
                  duration: WMotion.fast,
                  child: picked!
                      ? Icon(LucideIcons.circleCheck, key: const ValueKey(true), size: 17, color: t.accent)
                      : Icon(LucideIcons.circle, key: const ValueKey(false), size: 17, color: t.t3),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
