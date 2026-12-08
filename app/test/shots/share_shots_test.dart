// The Share window over Tasks, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/share_shots_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/features/sharing/share_sheet.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/features/tasks/tasks_screen.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import '../fake_spaces.dart';
import 'shot_helper.dart';

void main() => shotGroup(() {
      Future<SpaceSharing> sharing(WidgetTester t, {bool everyone = false}) async {
        late SpaceSharing s;
        await t.runAsync(() async {
          final server = Server();
          final team = server.make(SpaceKind.team, 'aina')..add('mei')..add('daniel')..add('ravi');
          final rooms = PersonRooms(server, 'aina', team.id);
          final hub = SpacesHub(me: 'aina', rooms: rooms, roomFor: rooms.room, loadWait: const Duration(milliseconds: 200));
          await hub.put(TaskKinds.list, 'launch', {'id': 'launch', 'name': 'Launch'});
          s = fakeSharing(server, hub);
          if (everyone) {
            await s.setEveryone(TaskKinds.list, 'launch', true);
          } else {
            await s.add(TaskKinds.list, 'launch', ['mei', 'daniel']);
          }
        });
        return s;
      }

      Future<void> open(WidgetTester t) async {
        // The window's work runs on the in-memory server's real timers.
        await t.runAsync(() async {
          await t.tap(find.byTooltip('Share this list'));
          for (var i = 0; i < 10; i++) {
            await t.pump(const Duration(milliseconds: 60));
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        });
      }

      for (final dark in [false, true]) {
        final mode = dark ? 'dark' : 'light';
        testWidgets('share $mode', (t) async {
          final s = await sharing(t);
          await shotScreen(t, 'share-people-$mode', dark: dark, screen: const TasksScreen(), section: Section.tasks, overrides: [
            clockProvider.overrideWithValue(() => DateTime(2026, 12, 7, 10, 42)),
            shareSheetSharingProvider.overrideWithValue(s),
          ], act: open);
        });
      }
      testWidgets('share with everyone', (t) async {
        final s = await sharing(t, everyone: true);
        await shotScreen(t, 'share-everyone-light', dark: false, screen: const TasksScreen(), section: Section.tasks, overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 7, 10, 42)),
          shareSheetSharingProvider.overrideWithValue(s),
        ], act: open);
      });
    });
