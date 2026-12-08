import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'chat_media.dart';

/// A chat bubble. Grey for others, blue for me.
class Bubble extends StatelessWidget {
  const Bubble({super.key, required this.child, this.mine = false, this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 7)});

  final Widget child;
  final bool mine;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      constraints: const BoxConstraints(maxWidth: 460),
      padding: padding,
      decoration: BoxDecoration(color: mine ? t.accent : t.bubble, borderRadius: BorderRadius.circular(18)),
      child: DefaultTextStyle.merge(
        style: t.body.copyWith(color: mine ? Colors.white : t.tx, height: 1.38),
        child: child,
      ),
    );
  }
}

/// One message with its name line, bubble and extras.
class MessageView extends StatelessWidget {
  const MessageView({super.key, required this.message, this.animate = false, this.delayMs = 0, this.onThumb});

  final Message message;
  final bool animate;
  final int delayMs;

  /// Adds or takes back my thumbs-up. null hides the button.
  final VoidCallback? onThumb;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final m = message;
    Widget anim(Widget w, {Alignment origin = Alignment.bottomLeft}) => animate ? w.pop(delayMs: delayMs, origin: origin) : w;

    if (m.mine) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (m.text != null || (m.doc == null && m.voice == null)) anim(Bubble(mine: true, child: Text(m.text ?? '')), origin: Alignment.bottomRight),
          if (m.voice != null) anim(_VoiceBubble(voice: m.voice!), origin: Alignment.bottomRight),
          if (m.doc != null)
            Padding(
              padding: EdgeInsets.only(top: m.text != null ? 5 : 0),
              child: anim(_DocCard(doc: m.doc!), origin: Alignment.bottomRight),
            ),
          if (m.status != null)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 6),
              child: Text(m.status!, style: t.caption),
            ),
        ],
      );
    }

    return _Hover(
      builder: (context, hovered) => Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: m.voice?.transcribedBy != null ? 18 : 0),
            child: Avatar(name: m.senderName),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 3),
                  child: Text('${m.senderName} · ${m.timeLabel}', style: t.caption),
                ),
                if (m.text != null)
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      anim(Bubble(child: Text(m.text!))),
                      if (m.thumbs > 0)
                        Positioned(
                          right: -14,
                          top: -10,
                          child: _Reaction(count: m.thumbs).pop(delayMs: delayMs + 400, origin: Alignment.center),
                        ),
                    ],
                  ),
                if (m.voice != null) anim(_VoiceBubble(voice: m.voice!)),
                if (m.translatedFrom != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 3),
                    child: Wrap(
                      spacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(LucideIcons.languages, size: 12, color: t.t2),
                        Text('Translated from ${m.translatedFrom}', style: t.caption),
                        Pressable(
                          onTap: () {},
                          radius: 4,
                          builder: (context, s) => Text('Show original', style: t.caption.copyWith(color: t.accentText)),
                        ),
                      ],
                    ),
                  ),
                if (m.doc != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: _DocCard(doc: m.doc!),
                  ),
                if (m.voice?.transcribedBy != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 3),
                    child: Text('Voice turned into text by ${m.voice!.transcribedBy}', style: t.caption),
                  ),
              ],
            ),
          ),
          if (onThumb != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: AnimatedOpacity(
                duration: WMotion.fast,
                opacity: hovered ? 1 : 0,
              alwaysIncludeSemantics: true,
                child: WIconButton(icon: LucideIcons.thumbsUp, label: 'Thumbs up', size: 26, iconSize: 14, onTap: onThumb),
              ),
            ),
        ],
      ),
    );
  }
}

/// Tells its child whether the mouse is over it.
class _Hover extends StatefulWidget {
  const _Hover({required this.builder});
  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<_Hover> createState() => _HoverState();
}

class _HoverState extends State<_Hover> {
  bool _over = false;

  @override
  Widget build(BuildContext context) => MouseRegion(onEnter: (_) => setState(() => _over = true), onExit: (_) => setState(() => _over = false), child: widget.builder(context, _over));
}

class _Reaction extends StatelessWidget {
  const _Reaction({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: t.accent,
        borderRadius: BorderRadius.circular(7),
        boxShadow: [BoxShadow(color: t.windowBase, spreadRadius: 2)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(LucideIcons.thumbsUp, size: 11, color: Colors.white),
          const SizedBox(width: 3),
          Text(
            '$count',
            style: const TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w600, color: Colors.white),
          ),
        ],
      ),
    );
  }
}

class _DocCard extends ConsumerStatefulWidget {
  const _DocCard({required this.doc});
  final DocRef doc;

  @override
  ConsumerState<_DocCard> createState() => _DocCardState();
}

class _DocCardState extends ConsumerState<_DocCard> {
  bool _busy = false;
  String? _problem;

  /// Fetches the file (decrypted, onto this computer) and opens it.
  Future<void> _open() async {
    final source = widget.doc.source;
    if (source == null || _busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    String? problem;
    try {
      final path = await ref.read(chatRepositoryProvider).fetchFile(source, name: widget.doc.title);
      if (path == null) throw const MediaProblem('Could not get the file.');
      await ref.read(openFileProvider)(path);
    } on MediaProblem catch (e) {
      problem = e.message;
    } on Object {
      problem = 'Could not get the file.';
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _problem = problem;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final doc = widget.doc;
    return Pressable(
      onTap: _open,
      radius: 14,
      pressScale: .98,
      builder: (context, s) => SizedBox(
        width: 280,
        child: WCard(
          radius: 14,
          padding: const EdgeInsets.fromLTRB(9, 9, 12, 9),
          child: Row(
            children: [
              const GlyphTile(icon: LucideIcons.fileText, size: 34),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(doc.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                    Text(
                      _problem ?? (_busy ? 'Opening…' : doc.meta),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: _problem != null ? t.bad : null),
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 14, color: t.t3),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceBubble extends ConsumerStatefulWidget {
  const _VoiceBubble({required this.voice});
  final VoiceNote voice;

  @override
  ConsumerState<_VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends ConsumerState<_VoiceBubble> {
  bool _playing = false;
  bool _failed = false;

  Future<void> _toggle() async {
    final player = ref.read(voicePlayerProvider);
    final source = widget.voice.source;
    if (player == null || source == null) {
      // Sample data has no sound: only the bars move.
      setState(() => _playing = !_playing);
      return;
    }
    if (_playing) {
      await player.stop();
      return;
    }
    setState(() {
      _playing = true;
      _failed = false;
    });
    var failed = false;
    try {
      final path = await ref.read(chatRepositoryProvider).fetchFile(source, name: 'voice message');
      if (path == null) throw const MediaProblem('Could not get the sound.');
      await player.play(path);
    } on Object {
      failed = true;
    }
    if (mounted) {
      setState(() {
        _playing = false;
        _failed = failed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final v = widget.voice;
    final time = _failed ? 'Could not play' : clock(v.seconds);
    return Bubble(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Pressable(
                onTap: _toggle,
                radius: 15,
                pressScale: .9,
                label: _playing ? 'Pause voice message' : 'Play voice message',
                builder: (context, s) => Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                  child: Icon(_playing ? LucideIcons.pause : LucideIcons.play, size: 13, color: Colors.white),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(child: Waveform(playing: _playing)),
              const SizedBox(width: 10),
              Text(time, style: t.caption),
            ],
          ),
          if (v.transcript != null) ...[
            Container(height: 1, margin: const EdgeInsets.only(left: 4, top: 8, bottom: 7), color: t.line),
            Padding(padding: const EdgeInsets.only(left: 4), child: Text(v.transcript!)),
          ],
        ],
      ),
    );
  }
}

/// "Mei is typing": a grey bubble with three bouncing dots.
class TypingView extends StatelessWidget {
  const TypingView({super.key, required this.name});
  final String name;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$name is typing',
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Avatar(name: name),
        const SizedBox(width: 8),
        const Bubble(padding: EdgeInsets.fromLTRB(13, 12, 13, 12), child: TypingDots()).pop(delayMs: 300),
      ],
    ),
  );
}
