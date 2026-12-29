// The sidebar beside the Meetings page. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/sidebar_shots_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/meetings_home.dart';
import 'package:wren/state/app_state.dart';

import 'shot_helper.dart';

void main() => shotGroup(() {
  for (final dark in [true, false]) {
    testWidgets('sidebar ${dark ? 'dark' : 'light'}', (t) async {
      await shotScreen(t, 'sidebar-${dark ? 'dark' : 'light'}', dark: dark, section: Section.meetings, size: const Size(900, 620), screen: const MeetingsHome());
    });
  }
});
