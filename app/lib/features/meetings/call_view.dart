import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'call_models.dart';
import 'call_stage.dart';
import 'guests_state.dart';
import 'guests_ui.dart';
import 'meetings_state.dart';
import 'notes_panel.dart';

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

    return ValueListenableBuilder<CallSnapshot>(
      valueListenable: call.session.state,
      builder: (context, snap, _) => LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= _minStage + _panel;
          final notes = picked ?? box.maxWidth >= _roomyStage + _panel;
          void toggle() => ref.set(callNotesOpenProvider, !notes);

          Widget panel({required bool floating}) => Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
            child: SizedBox(
              width: _panel - 8,
              child: NotesPanel(call: call, snapshot: snap, floating: floating, onClose: toggle),
            ),
          );

          return Stack(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _Main(call: call, snap: snap, notesOpen: notes, onToggleNotes: toggle),
                  ),
                  if (wide)
                    AnimatedSize(
                      duration: const Duration(milliseconds: 320),
                      curve: WMotion.easeOut,
                      alignment: Alignment.centerLeft,
                      child: notes ? panel(floating: false).rise() : const SizedBox(width: 0, height: double.infinity),
                    ),
                ],
              ),
              if (!wide && notes)
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: panel(
                    floating: true,
                  ).animate().fadeIn(duration: const Duration(milliseconds: 180)).moveX(begin: 24, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Main extends ConsumerWidget {
  const _Main({required this.call, required this.snap, required this.notesOpen, required this.onToggleNotes});
  final ActiveCall call;
  final CallSnapshot snap;
  final bool notesOpen;
  final VoidCallback onToggleNotes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = ref.watch(callLayoutProvider);
    final captions = ref.watch(callCaptionsOnProvider);
    final ai = ref.watch(callAiProvider);
    final code = call.meeting?.code;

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
              aiTile: ai != null,
              inviteCode: code,
              onCopyInvite: code == null ? null : () => Clipboard.setData(ClipboardData(text: code)).then((_) => true),
              onCopyGuestLink: ref.watch(callGuestsProvider.select((g) => g.possible)) ? () => copyGuestLink(ref) : null,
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
                  child: _CaptionsBar(hasAi: ai != null, meId: snap.me?.id).rise(),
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
            child: _Controls(call: call, snap: snap, captions: captions).rise(9),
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
                          Icon(snap.encrypted ? WIcons.lock : WIcons.lockOpen, size: 11, color: snap.encrypted ? t.t2 : t.warn),
                          const SizedBox(width: 5),
                          Flexible(
                            child: snap.phase == CallPhase.reconnecting
                                ? ShimmerText('Reconnecting…', style: t.caption)
                                : _Since(
                                    startedAt: snap.startedAt,
                                    lead: snap.encrypted ? '$who, encrypted' : '$who, not encrypted',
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
                if (box.maxWidth >= 560) ...[const SizedBox(width: 10), WButton(label: 'Leave', danger: true, onTap: () => ref.read(activeCallProvider.notifier).leave())],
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
    ).rise();
  }
}

/// What is being said, as text. Without AI it says calmly what is missing.
class _CaptionsBar extends ConsumerWidget {
  const _CaptionsBar({required this.hasAi, this.meId});
  final bool hasAi;
  final String? meId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    if (!hasAi) {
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
                        child: Text('Needs a voice key', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                      ),
                    ],
                  ),
                  Text(
                    'Add a voice key in Settings and what people say shows up here as text.',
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

    final line = ref.watch(callLiveAiProvider.select((s) => s.caption));
    // The name comes from the AI that is set up, never from this screen.
    final by = ref.watch(callAiProvider)?.captionsBy.trim() ?? '';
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
          const SizedBox(width: 12),
          const _LanguageButton(),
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
                                        duration: const Duration(milliseconds: 120),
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
                        .fadeIn(duration: const Duration(milliseconds: 140))
                        .scaleXY(begin: .94, end: 1, duration: const Duration(milliseconds: 300), curve: WMotion.spring, alignment: Alignment.bottomRight),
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
  const _Controls({required this.call, required this.snap, required this.captions});
  final ActiveCall call;
  final CallSnapshot snap;
  final bool captions;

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
            label: sharing ? 'Stop sharing your screen' : 'Share your screen',
            look: sharing ? _Look.active : _Look.plain,
            onTap: () => s.setScreenShare(!sharing),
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
          Container(width: 1, height: 24, margin: const EdgeInsets.symmetric(horizontal: 12), color: t.line2),
          _RoundButton(icon: WIcons.phone, label: 'Leave the meeting', look: _Look.end, turn: .375, onTap: () => ref.read(activeCallProvider.notifier).leave()),
        ],
      ),
    );
  }
}

enum _Look { plain, off, active, end }

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, required this.look, required this.onTap, this.turn = 0});
  final IconData icon;
  final String label;
  final _Look look;
  final VoidCallback onTap;

  /// Turns the glyph, in full turns. The hang-up glyph is a phone on its side.
  final double turn;

  // The red of the leave button comes from the design board.
  static const _red = Color(0xFFE5484D);
  static const _redHover = Color(0xFFF05A5F);

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: onTap,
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
  }
}
