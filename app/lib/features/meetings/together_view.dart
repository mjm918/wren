import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../board/board_link.dart';
import '../board/board_models.dart';
import '../board/board_state.dart';
import '../board/board_view.dart';
import '../contacts/kit.dart';
import '../docs/doc_editor.dart';
import '../docs/docs_models.dart';
import '../docs/docs_state.dart';
import 'call_models.dart';
import 'call_stage.dart' show ResizeButton, StageResize;
import 'call_together.dart';
import 'call_wire.dart';
import 'meetings_state.dart';

/// Something everyone in the call can work on.
typedef TogetherItem = ({String id, String title, DateTime changedAt});

extension TogetherWords on TogetherKind {
  String get what => switch (this) {
    TogetherKind.doc => 'doc',
    TogetherKind.board => 'mind map',
  };
  IconData get icon => switch (this) {
    TogetherKind.doc => WIcons.fileText,
    TogetherKind.board => WIcons.mindMap,
  };
}

/// The docs or mind maps I can open, the newest first.
final togetherItemsProvider = Provider.family<List<TogetherItem>, TogetherKind>((ref, kind) {
  final items = switch (kind) {
    TogetherKind.doc => <TogetherItem>[for (final d in ref.watch(docsProvider).value ?? const <Doc>[]) (id: d.id, title: d.title.trim().isEmpty ? 'Untitled doc' : d.title, changedAt: d.updatedAt)],
    TogetherKind.board => <TogetherItem>[for (final b in ref.watch(boardsProvider).value ?? const <Board>[]) (id: b.id, title: b.shownTitle, changedAt: b.updatedAt)],
  };
  return items..sort((a, b) => b.changedAt.compareTo(a.changedAt));
});

Future<String> _make(WidgetRef ref, TogetherKind kind, String title) async => switch (kind) {
  TogetherKind.doc => (await ref.read(docsRepositoryProvider).createDoc(title: title)).id,
  TogetherKind.board => (await ref.read(boardRepositoryProvider).createBoard(title: title)).id,
};

/// Asks which doc or mind map to open for everyone, or makes a new one.
Future<void> openTogether(BuildContext context, WidgetRef ref, TogetherKind kind) async {
  final call = ref.read(activeCallProvider);
  if (call == null) return;
  final together = ref.read(callTogetherProvider.notifier);
  final picked = await showWSheet<String>(
    context,
    width: 420,
    builder: (context) => _Pick(kind: kind, meeting: call.target.title),
  );
  if (picked != null) await together.open(kind, picked);
}

class _Pick extends ConsumerStatefulWidget {
  const _Pick({required this.kind, required this.meeting});
  final TogetherKind kind;
  final String meeting;

  @override
  ConsumerState<_Pick> createState() => _PickState();
}

class _PickState extends ConsumerState<_Pick> {
  bool _making = false;
  String? _problem;

  Future<void> _new() async {
    if (_making) return;
    setState(() {
      _making = true;
      _problem = null;
    });
    try {
      final id = await _make(ref, widget.kind, widget.meeting);
      if (mounted) Navigator.of(context).pop(id);
    } on Object {
      if (mounted) {
        setState(() {
          _making = false;
          _problem = 'Could not make it. Check your connection.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final kind = widget.kind;
    final items = ref.watch(togetherItemsProvider(kind));
    final guests = ref.watch(activeCallProvider.select((c) => c?.session))?.state.value.others.any((p) => p.guest) ?? false;
    return WSheetBody(
      title: kind == TogetherKind.doc ? 'Write a doc together' : 'Draw a mind map together',
      note: 'It opens for everyone of the team in this call, and they keep it after the call.${guests ? ' Guests cannot see it.' : ''}',
      actions: [
        WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
        WButton(label: _making ? 'Making it…' : 'New ${kind.what}', height: 30, primary: true, onTap: _new),
      ],
      children: [
        if (_problem != null) ...[Text(_problem!, style: t.small.copyWith(color: t.bad)), const SizedBox(height: 10)],
        if (items.isNotEmpty) ...[
          Text('Or open one you have', style: t.captionStrong),
          const SizedBox(height: 7),
          WCard(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 232),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.all(5),
                itemCount: items.length,
                itemBuilder: (context, i) => Pressable(
                  onTap: () => Navigator.of(context).pop(items[i].id),
                  label: items[i].title,
                  builder: (context, s) => Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    decoration: BoxDecoration(color: s.hovered || s.focused ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
                    child: Row(
                      children: [
                        Icon(kind.icon, size: 15, color: t.t2),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(items[i].title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The doc or mind map everyone works on, in the large place of the call.
class TogetherView extends ConsumerWidget {
  const TogetherView({super.key, required this.together, required this.session});
  final CallTogether together;
  final CallSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final close = ref.read(callTogetherProvider.notifier).close;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ColoredBox(
        color: t.windowBase,
        child: DecoratedBox(
          decoration: BoxDecoration(color: t.card),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 40,
                color: t.f1,
                padding: const EdgeInsets.only(left: 13, right: 7),
                child: Row(
                  children: [
                    Icon(together.kind.icon, size: 15, color: t.t2),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Everyone of the team here can ${together.kind == TogetherKind.doc ? 'write in this doc' : 'draw on this mind map'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.small.copyWith(color: t.t2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Next to shown screens the stage lets this be made large, and put back.
                    if (StageResize.maybeOf(context) case StageResize(:final enlarged?, :final onTap?)) ...[
                      ResizeButton(enlarged: enlarged, onTap: onTap, onPicture: false),
                      const SizedBox(width: 6),
                    ],
                    WButton(label: together.mine ? 'Close for everyone' : 'Hide', onTap: () => unawaited(close())),
                  ],
                ),
              ),
              Expanded(
                child: switch (together.kind) {
                  TogetherKind.doc => _SharedDoc(id: together.id),
                  TogetherKind.board => _SharedBoard(id: together.id, session: session),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What was opened for me a moment ago is still on its way to this device.
class _OnItsWay extends StatefulWidget {
  const _OnItsWay({required this.what});
  final String what;

  @override
  State<_OnItsWay> createState() => _OnItsWayState();
}

class _OnItsWayState extends State<_OnItsWay> {
  bool _long = false;
  late final Timer _timer = Timer(const Duration(seconds: 25), () => setState(() => _long = true));

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: _long
            ? Text(
                'This ${widget.what} did not open. Ask the person who opened it to share it with you.',
                textAlign: TextAlign.center,
                style: t.body.copyWith(color: t.t2),
              )
            : ShimmerText('Opening the ${widget.what}…'),
      ),
    );
  }
}

class _SharedDoc extends ConsumerWidget {
  const _SharedDoc({required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final doc = (ref.watch(docsProvider).value ?? const <Doc>[]).where((d) => d.id == id).firstOrNull;
    if (doc == null) return const _OnItsWay(what: 'doc');
    // The comments need the room of the Docs screen.
    return DocEditor(key: ValueKey(id), doc: doc, commentsOpen: false, onToggleComments: null);
  }
}

class _SharedBoard extends ConsumerStatefulWidget {
  const _SharedBoard({required this.id, required this.session});
  final String id;
  final CallSession session;

  @override
  ConsumerState<_SharedBoard> createState() => _SharedBoardState();
}

class _SharedBoardState extends ConsumerState<_SharedBoard> {
  late final _link = CallBoardLink(widget.session, widget.id, secret: () => ref.read(boardProvider(widget.id))?.secret);

  @override
  Widget build(BuildContext context) {
    if (ref.watch(boardProvider(widget.id)) == null) return const _OnItsWay(what: 'mind map');
    return BoardView(key: ValueKey(widget.id), boardId: widget.id, link: _link);
  }
}

/// The call's messages as the quick line of one mind map. Sealed with the
/// mind map's own secret: only people it is shared with can read them.
class CallBoardLink implements BoardLink {
  CallBoardLink(this.session, this.boardId, {required String? Function() secret}) : _secret = secret;
  final String? Function() _secret;
  SealedBox? _made;
  SealedBox? get _box {
    if (_made != null) return _made;
    final s = _secret();
    return s == null || s.isEmpty ? null : _made = SealedBox(utf8.encode(s), 'board/$boardId');
  }
  final CallSession session;
  final String boardId;
  static const topic = 'board';

  @override
  late final Stream<BoardMessage> messages = session.messages.where((m) => m.topic == topic && m.data['board'] == boardId).expand((m) {
    final who = session.state.value.participants.where((p) => p.id == m.from).firstOrNull;
    final data = _box?.open(m.from, m.data['x']);
    if (who == null || who.guest || data == null) return const [];
    return [(from: m.from, name: who.name, data: data)];
  });

  @override
  Future<void> send(Map<String, dynamic> data, {bool fast = false}) async {
    final me = session.state.value.me, box = _box;
    if (me != null && box != null) await session.send(topic, {'board': boardId, 'x': box.lock(me.id, data)}, fast: fast);
  }
}
