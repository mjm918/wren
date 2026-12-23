import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import '../ai/ai_setup.dart';
import 'call_models.dart';
import 'call_stage.dart';
import 'guests_state.dart';
import 'meetings_state.dart';
import '../../platform/platform_info.dart' as os;

String get _thisComputer => os.thisDevice;

/// The floating "AI notes" panel: a running summary, action items and who
/// talked. Without AI the notes and tasks say calmly what is missing.
class NotesPanel extends ConsumerStatefulWidget {
  const NotesPanel({super.key, required this.call, required this.snapshot, required this.onClose, this.floating = false});

  final ActiveCall call;
  final CallSnapshot snapshot;
  final VoidCallback onClose;

  /// True when the window is too narrow and the panel sits over the stage.
  final bool floating;

  @override
  ConsumerState<NotesPanel> createState() => _NotesPanelState();
}

class _NotesPanelState extends ConsumerState<NotesPanel> {
  bool _shared = false;

  /// The full name behind "Mei" or "You", so the face and colour match.
  String _fullName(String who) {
    final people = widget.snapshot.participants;
    if (who.toLowerCase() == 'you') return widget.snapshot.me?.name ?? who;
    final w = who.toLowerCase();
    return people.where((p) => p.name.toLowerCase().startsWith(w)).firstOrNull?.name ?? who;
  }

  Future<void> _add(CallActionItem item) async {
    final hook = ref.read(callAddTaskProvider);
    if (hook == null) return;
    await hook(item);
    if (!mounted) return;
    ref.set(callAddedTasksProvider, {...ref.read(callAddedTasksProvider), item});
  }

  Future<void> _addAll(List<CallActionItem> items) async {
    for (final item in items) {
      if (!ref.read(callAddedTasksProvider).contains(item)) await _add(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(callAiProvider);
    final setup = ref.watch(aiSetupProvider);
    final tab = ref.watch(callNotesTabProvider);
    final live = ref.watch(callLiveAiProvider);
    final notes = live.notes;
    final share = ref.watch(callShareNotesProvider);
    final model = setup.activeModel;

    return GlassPanel(
      solid: widget.floating,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                children: [
                  Icon(WIcons.sparkle, size: 16, color: t.accentText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('AI notes', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                  ),
                  if ((ai?.hasNotes ?? false) && model != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 132),
                      child: Semantics(
                        label: 'Model: $model${setup.activeIsLocal ? ', on $_thisComputer' : ''}',
                        child: WButton(
                          label: model,
                          height: 24,
                          trailing: Icon(WIcons.chevronsUpDown, size: 11, color: t.t2),
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  WIconButton(icon: WIcons.x, label: 'Close AI notes', onTap: widget.onClose),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: Segmented(items: const ['Notes', 'Tasks', 'People'], index: tab, onChanged: (i) => ref.set(callNotesTabProvider, i)),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              children: switch (tab) {
                2 => [_People(call: widget.call, snapshot: widget.snapshot)],
                _ when !(ai?.hasNotes ?? false) => const [_NeedsAi()],
                _ when !(ai?.hasCaptions ?? false) && live.lines.isEmpty => const [_NeedsAi(voice: true)],
                _ when notes.isEmpty => [_Listening(writing: live.writing)],
                1 => _tasks(t, notes),
                _ => _notes(t, notes),
              },
            ),
          ),
          if (ai?.hasNotes ?? false)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (share != null && !notes.isEmpty) ...[
                    if (_shared)
                      SizedBox(height: 29, child: Center(child: _Ok('Shared in ${share.chatName}')))
                    else
                      WButton(
                        label: 'Share notes in ${share.chatName}',
                        height: 29,
                        expand: true,
                        onTap: () async {
                          await share.send(live.notesText);
                          if (mounted) setState(() => _shared = true);
                        },
                      ),
                    const SizedBox(height: 12),
                  ],
                  Row(
                    children: [
                      Icon(WIcons.lock, size: 11, color: t.t2),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(setup.activeIsLocal ? 'Notes made on $_thisComputer. Nothing leaves it.' : 'Notes are made by the AI service you set up.', style: t.caption.copyWith(height: 1.4)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _notes(WrenTokens t, CallNotes notes) => [
    if (notes.notes.isNotEmpty) ...[
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 4, 2, 12),
        child: Row(
          children: [
            Text('Summary so far', style: t.captionStrong),
            const SizedBox(width: 7),
            const PulseDot(size: 6),
          ],
        ),
      ),
      for (final (i, n) in notes.notes.indexed)
        KeyedSubtree(
          key: ValueKey('note/$i'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (n.time.isNotEmpty) ...[
                  SizedBox(
                    width: 32,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(n.time, maxLines: 1, style: t.caption),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(child: Text(n.text, style: t.body)),
              ],
            ),
          ),
        ),
    ],
    if (notes.tasks.isNotEmpty) ..._tasks(t, notes, all: false),
  ];

  List<Widget> _tasks(WrenTokens t, CallNotes notes, {bool all = true}) {
    final added = ref.watch(callAddedTasksProvider);
    final canAdd = ref.watch(callAddTaskProvider) != null;
    if (notes.tasks.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 28),
          child: Text(
            'No action items yet.',
            textAlign: TextAlign.center,
            style: t.body.copyWith(color: t.t2),
          ),
        ),
      ];
    }
    final open = [
      for (final a in notes.tasks)
        if (!added.contains(a)) a,
    ];
    return [
      Padding(
        padding: EdgeInsets.fromLTRB(2, all ? 4 : 9, 2, 12),
        child: Text('Action items', style: t.captionStrong),
      ),
      WCard(
        child: Column(
          children: [
            for (var i = 0; i < notes.tasks.length; i++) ...[
              if (i > 0) const Hairline(),
              _ActionRow(
                item: notes.tasks[i],
                fullName: _fullName(notes.tasks[i].who),
                isMe: notes.tasks[i].who.toLowerCase() == 'you',
                added: added.contains(notes.tasks[i]),
                onAdd: canAdd ? () => _add(notes.tasks[i]) : null,
              ),
            ],
          ],
        ),
      ),
      if (all && canAdd && open.isNotEmpty) ...[const SizedBox(height: 12), WButton(label: 'Add all to Tasks', primary: true, height: 29, expand: true, onTap: () => _addAll(open))],
    ];
  }
}

/// The green "done" mark, like "In Tasks".
class _Ok extends StatelessWidget {
  const _Ok(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(WIcons.check, size: 14, color: t.ok),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w600, color: t.ok),
          ),
        ),
      ],
    ).pop(origin: Alignment.center);
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.item, required this.fullName, required this.isMe, required this.added, this.onAdd});
  final CallActionItem item;
  final String fullName;
  final bool isMe;
  final bool added;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final meta = [item.who, item.when].where((s) => s.isNotEmpty).join(', ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Avatar(
              name: fullName,
              color: callFaceColor(isMe: isMe),
              size: 22,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.title, style: t.body.copyWith(fontWeight: FontWeight.w500)),
                const SizedBox(height: 3),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 26),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                      ),
                      const SizedBox(width: 8),
                      if (added)
                        const Flexible(child: _Ok('In Tasks'))
                      else if (onAdd != null)
                        Flexible(
                          child: WButton(label: 'Add to Tasks', onTap: onAdd),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NeedsAi extends StatelessWidget {
  const _NeedsAi({this.voice = false});

  /// There is an AI, but nothing that turns speech into text for it.
  final bool voice;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 28, 6, 0),
      child: Column(
        children: [
          const GlyphTile(icon: WIcons.sparkle, size: 40),
          const SizedBox(height: 12),
          Text(voice ? 'Needs a voice key' : 'Needs AI set up', textAlign: TextAlign.center, style: t.bodyStrong),
          const SizedBox(height: 4),
          Text(
            voice
                ? 'Notes are written from what people say. Add a voice key in Settings so Wren can hear it.'
                : 'Set up AI in Settings and Wren writes notes and action items while you talk.',
            textAlign: TextAlign.center,
            style: t.body.copyWith(color: t.t2),
          ),
        ],
      ),
    );
  }
}

class _Listening extends StatelessWidget {
  const _Listening({required this.writing});
  final bool writing;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 28, 6, 0),
      child: Column(
        children: [
          ShimmerText(writing ? 'Writing notes…' : 'Listening…'),
          const SizedBox(height: 4),
          Text(
            'Notes show up here as people talk.',
            textAlign: TextAlign.center,
            style: t.body.copyWith(color: t.t2),
          ),
        ],
      ),
    );
  }
}

String _talkLabel(Duration d) {
  if (d.inMinutes >= 1) return '${d.inMinutes} min';
  if (d.inSeconds >= 1) return '${d.inSeconds} sec';
  return 'Not yet';
}

/// Who talked, and for how long, since I joined.
class _People extends ConsumerStatefulWidget {
  const _People({required this.call, required this.snapshot});
  final ActiveCall call;
  final CallSnapshot snapshot;

  @override
  ConsumerState<_People> createState() => _PeopleState();
}

class _PeopleState extends ConsumerState<_People> {
  /// The guest the user is about to take out.
  String? _asking;

  ActiveCall get call => widget.call;
  CallSnapshot get snapshot => widget.snapshot;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ValueListenableBuilder<Map<String, Duration>>(
      valueListenable: call.talk,
      builder: (context, talk, _) {
        Duration of(CallParticipant p) => talk[p.id] ?? Duration.zero;
        final people = [...snapshot.participants]..sort((a, b) => of(b).compareTo(of(a)));
        final most = people.isEmpty ? Duration.zero : of(people.first);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 12),
              child: Text('Who talked since you joined', style: t.captionStrong),
            ),
            WCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  for (var i = 0; i < people.length; i++)
                    Padding(
                      key: ValueKey(people[i].id),
                      padding: EdgeInsets.only(top: i == 0 ? 0 : 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Avatar(
                                name: people[i].name,
                                color: callFaceColor(isMe: people[i].isMe),
                                size: 28,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.baseline,
                                      textBaseline: TextBaseline.alphabetic,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            people[i].isMe ? 'You' : (people[i].guest ? '${people[i].name} (guest)' : people[i].name),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: t.body.copyWith(fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(_talkLabel(of(people[i])), style: t.caption),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    _Meter(part: most == Duration.zero ? 0 : of(people[i]).inMilliseconds / most.inMilliseconds),
                                  ],
                                ),
                              ),
                              if (people[i].guest) ...[
                                const SizedBox(width: 6),
                                WIconButton(
                                  icon: WIcons.userMinus,
                                  label: 'Take ${people[i].name} out of the call',
                                  active: _asking == people[i].id,
                                  onTap: () => setState(() => _asking = _asking == people[i].id ? null : people[i].id),
                                ),
                              ],
                            ],
                          ),
                          if (_asking == people[i].id)
                            _TakeOut(
                              name: people[i].name,
                              onNo: () => setState(() => _asking = null),
                              onYes: () {
                                setState(() => _asking = null);
                                unawaited(ref.read(callGuestsProvider.notifier).takeOut(people[i]));
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Asks once more before a guest is taken out. On its own line under the
/// person, so the name stays readable.
class _TakeOut extends StatelessWidget {
  const _TakeOut({required this.name, required this.onYes, required this.onNo});
  final String name;
  final VoidCallback onYes, onNo;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Take $name out of the call?', maxLines: 2, overflow: TextOverflow.ellipsis, style: t.caption),
          const SizedBox(height: 7),
          Row(
            children: [
              Expanded(
                child: WButton(label: 'Cancel', expand: true, onTap: onNo),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: WButton(label: 'Take out', danger: true, expand: true, onTap: onYes),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.part});
  final double part;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: Container(
        height: 4,
        color: t.f2,
        alignment: Alignment.centerLeft,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: part.clamp(0, 1)),
          duration: const Duration(milliseconds: 700),
          curve: WMotion.easeOut,
          builder: (context, v, _) => FractionallySizedBox(
            widthFactor: v,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(color: t.accentText, borderRadius: BorderRadius.circular(2)),
            ),
          ),
        ),
      ),
    );
  }
}
