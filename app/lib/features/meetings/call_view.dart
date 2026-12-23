import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'call_chat.dart';
import 'call_models.dart';
import 'call_more.dart';
import 'call_stage.dart';
import 'call_together.dart';
import 'guests_state.dart';
import 'guests_ui.dart';
import 'leave_call.dart';
import 'meetings_state.dart';
import 'notes_panel.dart';
import 'recording_signs.dart';
import 'remote_control.dart';
import 'screen_picker.dart';
import 'together_view.dart';

/// The live call: tiles, captions, the round controls and the AI notes.
///
/// The notes sit beside the stage. Only when there is too little room for
/// both do they float over it instead.
class CallView extends ConsumerWidget {
  const CallView({super.key, required this.call});
  final ActiveCall call;

  static const _panel = 308.0;

  /// With this much room for the stage the notes are open from the start.
  static const _roomyStage = 600.0;

  /// With less room than this for the stage the notes float over it.
  static const _minStage = 440.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picked = ref.watch(callNotesOpenProvider);
    final chat = ref.watch(callChatOpenProvider);

    return ValueListenableBuilder<CallSnapshot>(
      valueListenable: call.session.state,
      builder: (context, snap, _) => LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= _minStage + _panel;
          // One panel at a time: the chat takes the place of the notes.
          final notes = !chat && (picked ?? box.maxWidth >= _roomyStage + _panel);
          void toggle() {
            ref.set(callChatOpenProvider, false);
            ref.set(callNotesOpenProvider, !notes);
          }

          void toggleChat() => ref.set(callChatOpenProvider, !chat);

          Widget panel({required bool floating}) => Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
            child: SizedBox(
              width: _panel - 8,
              child: chat
                  ? CallChatPanel(floating: floating, onClose: toggleChat)
                  : Watched(
                      watched: callNotesWatchedProvider,
                      child: NotesPanel(call: call, snapshot: snap, floating: floating, onClose: toggle),
                    ),
            ),
          );

          return Stack(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _Main(call: call, snap: snap, notesOpen: notes, onToggleNotes: toggle, chatOpen: chat, onToggleChat: toggleChat),
                  ),
                  if (wide)
                    AnimatedSize(
                      duration: const Duration(milliseconds: 320),
                      curve: WMotion.easeOut,
                      alignment: Alignment.centerLeft,
                      child: notes || chat ? KeyedSubtree(key: ValueKey(chat), child: panel(floating: false)) : const SizedBox(width: 0, height: double.infinity),
                    ),
                ],
              ),
              if (!wide && (notes || chat))
                Positioned(
                  key: ValueKey(chat),
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: panel(
                    floating: true,
                  ).animate().fadeIn(duration: const Duration(milliseconds: 90)).moveX(begin: 24, end: 0, duration: WMotion.open, curve: WMotion.easeOut),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Main extends ConsumerWidget {
  const _Main({required this.call, required this.snap, required this.notesOpen, required this.onToggleNotes, required this.chatOpen, required this.onToggleChat});
  final ActiveCall call;
  final CallSnapshot snap;
  final bool notesOpen, chatOpen;
  final VoidCallback onToggleNotes, onToggleChat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = ref.watch(callLayoutProvider);
    final captions = ref.watch(callCaptionsOnProvider);
    final ai = ref.watch(callAiProvider);
    final together = ref.watch(callTogetherProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(call: call, snap: snap, layout: layout, notesOpen: notesOpen, onToggleNotes: onToggleNotes),
        const Hairline(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: CallStage(
              session: call.session,
              snapshot: snap,
              speakerView: layout == 1,
              aiTile: notesOpen && (ai?.hasNotes ?? false) && (ai?.hasCaptions ?? false),
              onCopyInvite: call.meeting == null ? null : () => copyCallInvitation(ref),
              together: together == null || together.hidden ? null : TogetherView(key: ValueKey(together.id), together: together, session: call.session),
              overScreen: (screen) => screen.mine ? null : ControlOverlay(screen: screen),
              backCount: ref.watch(callStageBackProvider),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: captions
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: _CaptionsBar(meId: snap.me?.id),
                )
              : const SizedBox(width: double.infinity),
        ),
        if (snap.problem ?? ref.watch(callGuestsProvider.select((g) => g.problem)) case final problem?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: _Problem(text: problem),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Center(
            child: _Controls(call: call, snap: snap, captions: captions, chatOpen: chatOpen, onToggleChat: onToggleChat),
          ),
        ),
      ],
    );
  }
}

String _elapsed(Duration d) {
  final s = math.max(0, d.inSeconds);
  String two(int n) => n.toString().padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${two(s % 3600 ~/ 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
}

class _Header extends ConsumerWidget {
  const _Header({required this.call, required this.snap, required this.layout, required this.notesOpen, required this.onToggleNotes});
  final ActiveCall call;
  final CallSnapshot snap;
  final int layout;
  final bool notesOpen;
  final VoidCallback onToggleNotes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final n = snap.participants.length;
    final who = n == 1 ? 'Only you' : '$n people';
    // Somebody else reads captions: then what I say is turned into text too.
    final heard = ref.watch(callCaptionsRunningProvider) && !ref.watch(callCaptionsOnProvider) ? ', captions on' : '';
    return DragToMoveArea(
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          // In a narrow header the "Leave" word goes, so the title and the
          // time keep their room. The red button below still leaves.
          child: LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                const GlyphTile(icon: WIcons.video, size: 30, iconSize: 16),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(call.target.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                      Row(
                        children: [
                          const RecordingSign(),
                          Icon(snap.encrypted ? WIcons.lock : WIcons.lockOpen, size: 11, color: snap.encrypted ? t.t2 : t.warn),
                          const SizedBox(width: 5),
                          Flexible(
                            child: snap.phase == CallPhase.reconnecting
                                ? ShimmerText('Reconnecting…', style: t.caption)
                                : _Since(
                                    startedAt: snap.startedAt,
                                    lead: '$who, ${snap.encrypted ? 'encrypted' : 'not encrypted'}$heard',
                                    style: t.caption.copyWith(color: snap.encrypted ? t.t2 : t.warn),
                                  ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 148,
                  child: Segmented(items: const ['Grid', 'Speaker'], index: layout, onChanged: (i) => ref.set(callLayoutProvider, i)),
                ),
                const SizedBox(width: 14),
                if (call.meeting case final meeting?) ...[InviteButton(code: meeting.code, small: box.maxWidth < 700), const SizedBox(width: 10)],
                WButton(label: 'AI notes', icon: WIcons.sparkle, primary: notesOpen, onTap: onToggleNotes),
                if (box.maxWidth >= 560) ...[const SizedBox(width: 10), WButton(label: 'Leave', danger: true, onTap: () => unawaited(askToLeave(context, ref)))],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "4 people, encrypted · 12:46". The time counts up every second.
class _Since extends ConsumerStatefulWidget {
  const _Since({required this.startedAt, required this.lead, required this.style});
  final DateTime startedAt;
  final String lead;
  final TextStyle style;

  @override
  ConsumerState<_Since> createState() => _SinceState();
}

class _SinceState extends ConsumerState<_Since> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = _elapsed(ref.watch(clockProvider)().difference(widget.startedAt));
    return Text('${widget.lead} · $time', maxLines: 1, overflow: TextOverflow.ellipsis, style: widget.style, semanticsLabel: '${widget.lead}. Time in meeting $time');
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(WIcons.triangleAlert, size: 14, color: t.warn),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.small.copyWith(color: t.warn, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }
}

/// What is being said, as text. When it cannot, it says calmly why.
class _CaptionsBar extends ConsumerWidget {
  const _CaptionsBar({this.meId});
  final String? meId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final ai = ref.watch(callAiProvider);
    final line = ref.watch(callLiveAiProvider.select((s) => s.caption));
    final problem = ref.watch(callLiveAiProvider.select((s) => s.problem));
    // A teammate's device may write the captions when this one has no key.
    final running = ref.watch(callCaptionsRunningProvider);
    final missing = !(ai?.hasCaptions ?? false) && line == null && !running;
    if (missing || problem != null) {
      return GlassPanel(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          children: [
            const GlyphTile(icon: WIcons.captions, size: 28, iconSize: 15),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        'Live captions',
                        style: t.small.copyWith(color: t.tx, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(missing ? 'Needs a voice key' : 'Not working right now', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                      ),
                    ],
                  ),
                  Text(
                    missing ? 'Add a voice key in Settings and what people say shows up here as text.' : problem!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(color: t.t2),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // The name comes from the AI that is set up, never from this screen.
    final by = ai?.captionsBy.trim() ?? '';
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Row(
        children: [
          if (line == null)
            const GlyphTile(icon: WIcons.captions, size: 28, iconSize: 15)
          else
            Avatar(
              name: line.speakerName,
              color: callFaceColor(isMe: line.speakerId == meId),
              size: 28,
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    if (line != null) ...[
                      Flexible(
                        child: Text(
                          line.speakerName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.small.copyWith(color: t.tx, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(by.isEmpty ? 'Live captions' : 'Live captions by $by', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                    ),
                  ],
                ),
                // Two lines at most. A longer line keeps its newest words in view.
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 21, maxHeight: 42),
                  child: line == null
                      ? Text(
                          'Listening…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.body.copyWith(fontSize: 15, color: t.t3),
                        )
                      : SingleChildScrollView(
                          reverse: true,
                          physics: const NeverScrollableScrollPhysics(),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: line.text),
                                const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                              ],
                            ),
                            style: TextStyle(fontSize: 15, height: 1.4, fontWeight: FontWeight.w500, color: t.tx, letterSpacing: sfTracking(15)),
                          ),
                        ),
                ),
              ],
            ),
          ),
          // Another language needs an AI to translate.
          if (ai?.hasNotes ?? false) ...[const SizedBox(width: 12), const _LanguageButton()],
        ],
      ),
    );
  }
}

/// Picks the language captions are shown in. Opens a small menu above it.
class _LanguageButton extends ConsumerStatefulWidget {
  const _LanguageButton();

  @override
  ConsumerState<_LanguageButton> createState() => _LanguageButtonState();
}

class _LanguageButtonState extends ConsumerState<_LanguageButton> {
  final _menu = OverlayPortalController();
  final _link = LayerLink();

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final language = ref.watch(callCaptionLanguageProvider);
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _menu,
        overlayChildBuilder: (context) => Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _menu.hide),
            ),
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: Alignment.topRight,
                followerAnchor: Alignment.bottomRight,
                offset: const Offset(0, -6),
                child:
                    SizedBox(
                          width: 168,
                          child: PopPanel(
                            radius: 12,
                            child: Padding(
                              padding: const EdgeInsets.all(5),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final l in callCaptionLanguages)
                                    Pressable(
                                      onTap: () {
                                        ref.set(callCaptionLanguageProvider, l);
                                        _menu.hide();
                                      },
                                      selected: l == language,
                                      builder: (context, s) => AnimatedContainer(
                                        duration: WMotion.fast,
                                        height: 30,
                                        padding: const EdgeInsets.symmetric(horizontal: 9),
                                        decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(7)),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                                            ),
                                            if (l == language) Icon(WIcons.check, size: 14, color: t.accentText),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        )
                        .animate()
                        .fadeIn(duration: const Duration(milliseconds: 90))
                        .scaleXY(begin: .94, end: 1, duration: WMotion.open, curve: WMotion.spring, alignment: Alignment.bottomRight),
              ),
            ),
          ],
        ),
        child: Semantics(
          label: 'Caption language: $language',
          child: WButton(
            label: language,
            trailing: Icon(WIcons.chevronsUpDown, size: 11, color: t.t2),
            onTap: _menu.toggle,
          ),
        ),
      ),
    );
  }
}

/// The round buttons at the bottom.
class _Controls extends ConsumerWidget {
  const _Controls({required this.call, required this.snap, required this.captions, required this.chatOpen, required this.onToggleChat});
  final ActiveCall call;
  final CallSnapshot snap;
  final bool captions, chatOpen;
  final VoidCallback onToggleChat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final me = snap.me;
    final mic = me?.micOn ?? false;
    final cam = me?.cameraOn ?? false;
    final sharing = me?.screenSharing ?? false;
    final hand = me?.handRaised ?? false;
    final s = call.session;
    return GlassPanel(
      radius: 20,
      padding: const EdgeInsets.all(8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _RoundButton(icon: mic ? WIcons.mic : WIcons.micOff, label: mic ? 'Mute' : 'Unmute', look: mic ? _Look.plain : _Look.off, onTap: () => s.setMic(!mic)),
          const SizedBox(width: 10),
          _RoundButton(icon: cam ? WIcons.video : WIcons.videoOff, label: cam ? 'Turn camera off' : 'Turn camera on', look: cam ? _Look.plain : _Look.off, onTap: () => s.setCamera(!cam)),
          const SizedBox(width: 10),
          _RoundButton(
            icon: WIcons.screenShare,
            label: sharing ? 'You are sharing' : 'Share your screen',
            look: sharing ? _Look.active : _Look.plain,
            onTapAt: (at) => unawaited(sharing ? screenMenu(context, at, s) : pickScreens(context, s)),
          ),
          const SizedBox(width: 10),
          _RoundButton(
            icon: WIcons.captions,
            label: captions ? 'Turn live captions off' : 'Turn live captions on',
            look: captions ? _Look.active : _Look.plain,
            onTap: () => ref.set(callCaptionsOnProvider, !captions),
          ),
          const SizedBox(width: 10),
          _RoundButton(icon: WIcons.hand, label: hand ? 'Lower your hand' : 'Raise your hand', look: hand ? _Look.active : _Look.plain, onTap: () => s.setHandRaised(!hand)),
          const SizedBox(width: 10),
          _RoundButton(icon: WIcons.messageSquare, label: chatOpen ? 'Close chat' : 'Chat', look: chatOpen ? _Look.active : _Look.plain, count: ref.watch(callChatProvider.select((c) => c.unread)), onTap: onToggleChat),
          const SizedBox(width: 10),
          _RoundButton(icon: WIcons.ellipsis, label: 'More', look: _Look.plain, onTapAt: (at) => unawaited(callMoreMenu(context, ref, at))),
          Container(width: 1, height: 24, margin: const EdgeInsets.symmetric(horizontal: 12), color: t.line2),
          _RoundButton(icon: WIcons.phone, label: 'Leave the meeting', look: _Look.end, turn: .375, onTap: () => unawaited(askToLeave(context, ref))),
        ],
      ),
    );
  }
}

enum _Look { plain, off, active, end }

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, required this.look, this.onTap, this.onTapAt, this.turn = 0, this.count = 0});
  final IconData icon;
  final String label;
  final _Look look;
  final VoidCallback? onTap;

  /// Like [onTap], with the place of the button, to open a menu there.
  final void Function(Rect at)? onTapAt;

  /// How many things wait behind this button. 0 shows nothing.
  final int count;

  /// Turns the glyph, in full turns. The hang-up glyph is a phone on its side.
  final double turn;

  // The red of the leave button comes from the design board.
  static const _red = Color(0xFFE5484D);
  static const _redHover = Color(0xFFF05A5F);

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final button = Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap:
            onTap ??
            () {
              final box = context.findRenderObject()! as RenderBox;
              onTapAt?.call(box.localToGlobal(Offset.zero) & box.size);
            },
        pressScale: .9,
        radius: 22,
        label: label,
        builder: (context, s) {
          final (bg, fg) = switch (look) {
            _Look.plain => (s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2), t.tx),
            _Look.off => (t.tx, t.windowBase),
            _Look.active => (s.hovered ? Color.lerp(t.accent, Colors.white, .1)! : t.accent, Colors.white),
            _Look.end => (s.hovered ? _redHover : _red, Colors.white),
          };
          return AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: RotationTransition(
              turns: AlwaysStoppedAnimation(turn),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, a) => ScaleTransition(
                  scale: Tween(begin: .7, end: 1.0).animate(a),
                  child: FadeTransition(opacity: a, child: child),
                ),
                child: Icon(icon, key: ValueKey(icon), size: 20, color: fg),
              ),
            ),
          );
        },
      ),
    );
    if (count == 0) return button;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        Positioned(right: -3, top: -3, child: IgnorePointer(child: CountMark(count))),
      ],
    );
  }
}

/// A small number for things that are new, like unread messages.
class CountMark extends StatelessWidget {
  const CountMark(this.count, {super.key});
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 18,
      constraints: const BoxConstraints(minWidth: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(9)),
      child: Text(count > 99 ? '99+' : '$count', style: const TextStyle(fontSize: 11, height: 1.1, fontWeight: FontWeight.w600, color: Colors.white)),
    );
  }
}
