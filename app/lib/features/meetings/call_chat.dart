import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import 'call_models.dart';
import 'call_stage.dart' show callFaceColor;
import 'call_together.dart';
import 'meetings_state.dart';

/// One line in the meeting's chat.
@immutable
class CallChatLine {
  const CallChatLine({required this.id, required this.from, required this.name, required this.text, required this.at, this.mine = false, this.guest = false, this.failed = false});

  /// The sender's device and its own number for the line.
  final String id;
  final String from;
  final String name;
  final String text;
  final DateTime at;
  final bool mine, guest;

  /// It could not be sent.
  final bool failed;
}

@immutable
class CallChat {
  const CallChat({this.lines = const [], this.unread = 0});
  final List<CallChatLine> lines;

  /// Lines of the others that came while the chat was not on the screen.
  final int unread;
}

/// The chat of the call that is on. It lives in the call only: the lines go
/// from device to device, and are gone when the call is over.
class CallChatController extends Notifier<CallChat> with CallNewcomers {
  static const topic = 'chat';
  static const longest = 4000;

  /// More than this of one sender is not kept, so nobody can fill the memory.
  static const _most = 500;

  CallSession? _session;
  int _n = 0;
  String _run = '';

  @override
  CallChat build() {
    final session = _session = ref.watch(activeCallProvider.select((c) => c?.session));
    forgetNewcomers();
    if (session == null) return const CallChat();
    _n = 0;
    // Numbers start again when I come back; this keeps the ids apart.
    _run = Random().nextInt(1 << 32).toRadixString(36);
    final sub = session.messages.where((m) => m.topic == topic).listen(_heard);
    newcomers(session.state.value);
    void look() => _catchUp(session);
    session.state.addListener(look);
    ref.listen(callChatWatchedProvider, (_, on) {
      if (on && state.unread > 0) state = CallChat(lines: state.lines);
    });
    ref.onDispose(() {
      sub.cancel();
      session.state.removeListener(look);
    });
    return const CallChat();
  }

  static Map<String, dynamic> _wire(CallChatLine l) => {'id': l.id, 'text': l.text, 'at': l.at.millisecondsSinceEpoch};

  /// Whoever comes in later gets my own lines from me.
  void _catchUp(CallSession session) {
    final fresh = newcomers(session.state.value);
    if (fresh.isEmpty) return;
    final mine = state.lines.where((l) => l.mine && !l.failed).toList();
    for (final to in fresh) {
      unawaited(() async {
        for (final l in mine) {
          await session.send(topic, _wire(l), to: to);
        }
      }().catchError((Object _) {}));
    }
  }

  void _heard(CallMessage m) {
    final who = _session?.state.value.participants.where((p) => p.id == m.from).firstOrNull;
    final id = m.data['id'], text = m.data['text'], at = m.data['at'];
    if (who == null || who.isMe || id is! String || text is! String || at is! int) return;
    if (id.length > 64 || text.trim().isEmpty || text.length > longest) return;
    if (state.lines.any((l) => l.from == m.from && l.id == id)) return;
    if (state.lines.where((l) => l.from == m.from).length >= _most) return;
    final line = CallChatLine(id: id, from: m.from, name: who.name, guest: who.guest, text: text, at: DateTime.fromMillisecondsSinceEpoch(at));
    final lines = [...state.lines, line];
    // Lines from before I came in go where they belong.
    final now = ref.read(clockProvider)();
    if (now.difference(line.at) > const Duration(seconds: 20)) lines.sort((a, b) => a.at.compareTo(b.at));
    state = CallChat(lines: lines, unread: ref.read(callChatWatchedProvider) ? 0 : state.unread + 1);
  }

  Future<void> send(String text) async {
    final session = _session;
    final me = session?.state.value.me;
    var t = text.trim();
    if (session == null || me == null || t.isEmpty) return;
    if (t.length > longest) t = t.substring(0, longest);
    final line = CallChatLine(id: '$_run-${_n++}', from: me.id, name: me.name, text: t, at: ref.read(clockProvider)(), mine: true);
    state = CallChat(lines: [...state.lines, line], unread: state.unread);
    try {
      await session.send(topic, _wire(line));
    } on Object {
      if (!ref.mounted) return;
      state = CallChat(
        unread: state.unread,
        lines: [for (final l in state.lines) identical(l, line) ? CallChatLine(id: l.id, from: l.from, name: l.name, text: l.text, at: l.at, mine: true, failed: true) : l],
      );
    }
  }
}

final callChatProvider = NotifierProvider<CallChatController, CallChat>(CallChatController.new);

/// The chat at the side of the call.
class CallChatPanel extends ConsumerStatefulWidget {
  const CallChatPanel({super.key, required this.onClose, this.floating = false});
  final VoidCallback onClose;
  final bool floating;

  @override
  ConsumerState<CallChatPanel> createState() => _CallChatPanelState();
}

class _CallChatPanelState extends ConsumerState<CallChatPanel> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send() {
    if (_text.text.trim().isEmpty) return;
    unawaited(ref.read(callChatProvider.notifier).send(_text.text));
    _text.clear();
    _focus.requestFocus();
    if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 220), curve: WMotion.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final lines = ref.watch(callChatProvider.select((c) => c.lines));
    return Watched(
      watched: callChatWatchedProvider,
      child: GlassPanel(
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
                    Icon(WIcons.messageSquare, size: 16, color: t.t2),
                    const SizedBox(width: 8),
                    Expanded(child: Text('Chat', style: t.bodyStrong)),
                    WIconButton(icon: WIcons.x, label: 'Close chat', onTap: widget.onClose),
                  ],
                ),
              ),
            ),
            Expanded(
              child: lines.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
                      child: Column(
                        children: [
                          const GlyphTile(icon: WIcons.messageSquare, size: 40),
                          const SizedBox(height: 12),
                          Text('No messages yet', textAlign: TextAlign.center, style: t.bodyStrong),
                          const SizedBox(height: 4),
                          Text(
                            'Everyone in this call can read what you write here. It is gone when the call is over.',
                            textAlign: TextAlign.center,
                            style: t.body.copyWith(color: t.t2),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                      itemCount: lines.length,
                      itemBuilder: (context, i) {
                        final at = lines.length - 1 - i;
                        final line = lines[at];
                        final before = at == 0 ? null : lines[at - 1];
                        final goesOn = before != null && before.from == line.from && line.at.difference(before.at) < const Duration(minutes: 4);
                        return _Line(key: ValueKey('${line.from}/${line.id}'), line: line, first: !goesOn);
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: CallbackShortcuts(
                bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send, const SingleActivator(LogicalKeyboardKey.numpadEnter): _send},
                child: WField(
                  controller: _text,
                  focusNode: _focus,
                  autofocus: true,
                  hint: 'Message everyone',
                  onSubmitted: (_) => _send(),
                  trailing: [WIconButton(icon: WIcons.send, label: 'Send', onTap: _send)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({super.key, required this.line, required this.first});
  final CallChatLine line;

  /// The first of several lines of the same person.
  final bool first;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(line.at.hour)}:${two(line.at.minute)}';
    return Padding(
      padding: EdgeInsets.only(top: first ? 12 : 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            child: first ? Avatar(name: line.name, color: callFaceColor(isMe: line.mine), size: 24) : null,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (first)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 1),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: Text(line.mine ? 'You' : (line.guest ? '${line.name} (guest)' : line.name), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong.copyWith(color: t.tx)),
                        ),
                        const SizedBox(width: 6),
                        Text(time, style: t.caption),
                      ],
                    ),
                  ),
                LinkedText(line.text, style: t.body),
                if (line.failed) Text('Not sent. Check your connection.', style: t.caption.copyWith(color: t.bad)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Text that can be selected, with web addresses that open in the browser.
class LinkedText extends StatefulWidget {
  const LinkedText(this.text, {super.key, required this.style});
  final String text;
  final TextStyle style;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  static final _link = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
  static final _tail = RegExp(r'[.,;:!?)\]}]+$');
  final _taps = <TapGestureRecognizer>[];
  late List<InlineSpan> _spans;

  @override
  void initState() {
    super.initState();
    _spans = _read();
  }

  @override
  void didUpdateWidget(LinkedText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _spans = _read();
  }

  void _clear() {
    for (final r in _taps) {
      r.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  List<InlineSpan> _read() {
    _clear();
    final out = <InlineSpan>[];
    var at = 0;
    for (final m in _link.allMatches(widget.text)) {
      final address = m.group(0)!.replaceFirst(_tail, '');
      final uri = Uri.tryParse(address);
      if (uri == null || uri.host.isEmpty) continue;
      if (m.start > at) out.add(TextSpan(text: widget.text.substring(at, m.start)));
      final tap = TapGestureRecognizer()..onTap = () => unawaited(launchUrl(uri).then<void>((_) {}, onError: (Object _) {}));
      _taps.add(tap);
      out.add(TextSpan(text: address, recognizer: tap, mouseCursor: SystemMouseCursors.click, style: const TextStyle(decoration: TextDecoration.underline)));
      at = m.start + address.length;
    }
    if (at < widget.text.length) out.add(TextSpan(text: widget.text.substring(at)));
    return out;
  }

  @override
  Widget build(BuildContext context) => SelectableText.rich(TextSpan(children: _spans), style: widget.style);
}
