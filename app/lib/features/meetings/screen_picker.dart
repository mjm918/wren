import 'dart:async';

import 'package:flutter/material.dart';

import '../../platform/platform_info.dart' as os;
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../contacts/kit.dart';
import 'call_models.dart';

/// Lets me pick screens and windows to show, more than one at a time.
Future<void> pickScreens(BuildContext context, CallSession session) async {
  final picked = await showWSheet<List<ScreenSource>>(context, width: 640, builder: (context) => _Picker(session: session));
  if (picked != null && picked.isNotEmpty) await session.shareScreens(picked);
}

/// What the share button does while I show something already.
Future<void> screenMenu(BuildContext context, Rect anchor, CallSession session) {
  final mine = [
    for (final s in session.state.value.screens)
      if (s.mine) s,
  ];
  String nameOf(SharedScreen s) => session.sourceOf(s.id)?.name ?? s.label;
  return showWMenu(
    context,
    anchor: anchor,
    width: 280,
    items: [
      WMenuItem(label: 'Share something else', icon: WIcons.screenShare, onTap: () => unawaited(pickScreens(context, session))),
      const WMenuItem.divider(),
      if (mine.length > 1)
        for (final s in mine) WMenuItem(label: 'Stop sharing ${nameOf(s)}', icon: WIcons.x, onTap: () => unawaited(session.stopSharing(s.id))),
      WMenuItem(label: mine.length > 1 ? 'Stop sharing everything' : 'Stop sharing', icon: WIcons.stop, onTap: () => unawaited(session.stopSharing())),
    ],
  );
}

class _Picker extends StatefulWidget {
  const _Picker({required this.session});
  final CallSession session;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  List<ScreenSource>? _all;
  bool _failed = false;
  int _tab = 0;
  final _picked = <String>{};
  Timer? _again;

  static String _key(ScreenSource s) => '${s.whole ? 's' : 'w'}/${s.id}';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // New windows show up while the sheet is open.
    _again = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final shown = [
        for (final s in widget.session.state.value.screens)
          if (s.mine) widget.session.sourceOf(s.id),
      ].nonNulls.map(_key).toSet();
      final found = await widget.session.screenSources();
      if (!mounted) return;
      setState(() {
        _failed = false;
        _all = [
          for (final s in found)
            if (!shown.contains(_key(s))) s,
        ];
      });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final all = _all;
    final here = [
      for (final s in all ?? const <ScreenSource>[])
        if (s.whole == (_tab == 0)) s,
    ];
    final picked = [
      for (final s in all ?? const <ScreenSource>[])
        if (_picked.contains(_key(s))) s,
    ];
    final why = _failed || (all != null && all.isEmpty)
        ? 'Wren cannot see your screen. Allow it under Screen Recording in ${os.privacySettingsName}, then start Wren again.'
        : (all != null && here.isEmpty ? (_tab == 0 ? 'You already share every screen.' : 'There is no other window to share.') : null);

    return WSheetBody(
      title: 'What do you want to share?',
      note: 'Pick one or more. Everyone in the call sees them.',
      actions: [
        WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
        Opacity(
          opacity: picked.isEmpty ? .45 : 1,
          child: WButton(
            label: picked.length > 1 ? 'Share ${picked.length}' : 'Share',
            height: 30,
            primary: true,
            onTap: picked.isEmpty ? null : () => Navigator.of(context).pop(picked),
          ),
        ),
      ],
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 200,
            child: Segmented(items: const ['Screens', 'Windows'], index: _tab, onChanged: (i) => setState(() => _tab = i)),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 300,
          child: why != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Text(
                      why,
                      textAlign: TextAlign.center,
                      style: t.body.copyWith(color: t.t2),
                    ),
                  ),
                )
              : (all == null
                    ? const Center(child: ShimmerText('Looking for screens…'))
                    : GridView.builder(
                        padding: EdgeInsets.zero,
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 200, mainAxisExtent: 142, crossAxisSpacing: 12, mainAxisSpacing: 12),
                        itemCount: here.length,
                        itemBuilder: (context, i) {
                          final s = here[i];
                          final key = _key(s);
                          final on = _picked.contains(key);
                          return _Source(source: s, picked: on, onTap: () => setState(() => on ? _picked.remove(key) : _picked.add(key)));
                        },
                      )),
        ),
      ],
    );
  }
}

class _Source extends StatelessWidget {
  const _Source({required this.source, required this.picked, required this.onTap});
  final ScreenSource source;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final picture = source.picture;
    return Pressable(
      onTap: onTap,
      radius: 12,
      pressScale: .98,
      selected: picked,
      label: source.name,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: picked ? t.accent : (s.hovered ? t.f3 : t.f2), borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: ColoredBox(
                  color: const Color(0xFF202124),
                  child: picture == null || picture.isEmpty
                      ? Icon(source.whole ? WIcons.laptop : WIcons.panelRight, size: 28, color: const Color(0xB3FFFFFF))
                      : Image.memory(picture, fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox()),
                ),
              ),
            ),
            const SizedBox(height: 7),
            Row(
              children: [
                Expanded(
                  child: Text(
                    source.name.isEmpty ? (source.whole ? 'Screen' : 'Window') : source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.small.copyWith(color: picked ? Colors.white : t.tx, fontWeight: FontWeight.w500),
                  ),
                ),
                if (picked) const Icon(WIcons.check, size: 14, color: Colors.white),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
