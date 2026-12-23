import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/icons.dart';
import '../contacts/kit.dart';
import 'call_together.dart';
import 'recording_signs.dart';
import 'together_view.dart';

/// "More" in a call: the things that are not needed every minute.
Future<void> callMoreMenu(BuildContext context, WidgetRef ref, Rect at) {
  final together = ref.read(callTogetherProvider);
  final hidden = together != null && together.hidden;
  return showWMenu(
    context,
    anchor: at,
    width: 230,
    items: [
      if (hidden) WMenuItem(label: 'Show the ${together.kind.what} again', icon: together.kind.icon, onTap: ref.read(callTogetherProvider.notifier).showAgain),
      WMenuItem(label: 'Mind map', icon: WIcons.mindMap, onTap: () => unawaited(openTogether(context, ref, TogetherKind.board))),
      WMenuItem(label: 'Write a doc', icon: WIcons.fileText, onTap: () => unawaited(openTogether(context, ref, TogetherKind.doc))),
      ?recordMenuItem(ref),
    ],
  );
}
