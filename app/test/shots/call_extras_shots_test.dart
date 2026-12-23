// What people do together in a call, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/call_extras_shots_test.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/board/board_seed.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/call_together.dart';
import 'package:wren/features/meetings/call_wire.dart';
import 'package:wren/features/meetings/leave_call.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/remote_control.dart';
import 'package:wren/features/meetings/together_view.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import '../fakes/fake_call.dart';
import 'shot_helper.dart';

final _now = DateTime(2026, 12, 7, 11, 12, 41);

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

class _Drawn extends FakeCall {
  _Drawn() : super(startedAt: DateTime(2026, 12, 7, 11));
}

class _Hands implements HandsDriver {
  @override
  bool get supported => true;
  @override
  bool allowed({bool ask = false}) => true;
  @override
  ScreenHands open(String screenId) => throw UnimplementedError();
}

const _screen = ScreenSource(id: '1', name: 'Built-in display', whole: true);
const _window = ScreenSource(id: '7', name: 'Price sheet', whole: false);

/// A made-up picture of a shown screen: a white page or a black one. With
/// [fill] it reaches the edges of its tile, like a screen of just that shape,
/// so what lies over the tile is seen on the picture itself.
Widget _picture({required bool light, bool fill = true}) {
  final ink = light ? const Color(0xFF1D1D1F) : const Color(0xFFE8E8EA);
  final page = Container(
    color: light ? Colors.white : Colors.black,
    padding: const EdgeInsets.fromLTRB(56, 52, 56, 0),
    child: SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(width: 200, height: 14, color: ink.withValues(alpha: .8)),
          const SizedBox(height: 18),
          for (final w in [.92, .8, .86, .58, .76, .9, .42, .7, .84, .5])
            Padding(
              padding: const EdgeInsets.only(bottom: 11),
              child: FractionallySizedBox(
                widthFactor: w,
                child: Container(height: 7, color: ink.withValues(alpha: .26)),
              ),
            ),
        ],
      ),
    ),
  );
  return fill ? page : Center(child: AspectRatio(aspectRatio: 1.6, child: page));
}

void main() => shotGroup(() {
  const small = Size(1080, 680);

  Future<void> shot(
    WidgetTester t,
    String name, {
    required bool dark,
    Size size = const Size(1440, 900),
    List<Override> more = const [],
    required Future<void> Function(ProviderContainer c, FakeDevice me, FakeDevice mei, FakeDevice dan) act,
  }) async {
    final call = _Drawn();
    final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka'), dan = call.join('dan', 'Daniel Okafor');
    call.join('guest-1', 'Ann Berg', guest: true, mic: false);
    await shotScreen(
      t,
      name,
      dark: dark,
      bare: true,
      size: size,
      section: Section.meetings,
      screen: const AppShell(),
      overrides: [
        clockProvider.overrideWithValue(() => _now),
        callConnectorProvider.overrideWithValue(FakeCallConnector(me)),
        handsDriverProvider.overrideWithValue(_Hands()),
        showAppProvider.overrideWithValue(() async {}),
        ...more,
      ],
      act: (t) async {
        final c = ProviderScope.containerOf(t.element(find.byType(AppShell)));
        await c.read(activeCallProvider.notifier).join(const CallTarget(roomId: 'r', title: 'Pricing review'));
        await _wait(t, 900);
        await act(c, me, mei, dan);
        await _wait(t, 500);
      },
    );
  }

  Future<void> chat(FakeDevice mei, FakeDevice dan) async {
    var n = 0;
    Future<void> say(FakeDevice d, String text) => d.send('chat', {'id': '${d.id}-${n++}', 'text': text, 'at': _now.subtract(Duration(minutes: 9 - n)).millisecondsSinceEpoch});
    await say(mei, 'Morning! The price sheet is at https://example.com/prices');
    await say(dan, 'Thanks, I have it open.');
    await say(dan, 'Can we start with the yearly plan? That one changed the most since last week.');
    await say(mei, 'Yes.');
  }

  for (final dark in [true, false]) {
    final look = dark ? 'dark' : 'light';
    testWidgets('chat and screens $look', (t) => shot(t, 'call-chat-$look', dark: dark, act: (c, me, mei, dan) async {
      await chat(mei, dan);
      await dan.shareScreens([_window]);
      await mei.shareScreens([_screen]);
      await _wait(t, 700);
      await t.tap(find.byTooltip('Chat'));
      await _wait(t, 600);
      await t.enterText(find.byType(TextField).last, 'I take notes.');
      await t.testTextInput.receiveAction(TextInputAction.done);
    }));
    testWidgets('picker $look', (t) => shot(t, 'call-picker-$look', dark: dark, act: (c, me, mei, dan) async {
      await t.tap(find.byTooltip('Share your screen'));
      await _wait(t, 600);
      await t.tap(find.text('Built-in display').last);
    }));
    testWidgets('floating $look', (t) => shot(t, 'call-floating-$look', dark: dark, act: (c, me, mei, dan) async {
      await mei.shareScreens([_screen]);
      c.read(sectionProvider.notifier).set(Section.messenger);
    }));
    testWidgets('floating doc $look', (t) => shot(t, 'call-doc-$look', dark: dark, act: (c, me, mei, dan) async {
      c.listen(docsProvider, (_, _) {});
      await _wait(t, 300);
      await c.read(callTogetherProvider.notifier).open(TogetherKind.doc, c.read(togetherItemsProvider(TogetherKind.doc)).first.id);
      await _wait(t, 800);
    }));
    testWidgets('board $look', (t) => shot(t, 'call-board-$look', dark: dark, act: (c, me, mei, dan) async {
      await mei.send('together', {'kind': 'board', 'id': demoBoardId, 'open': true});
      await _wait(t, 900);
    }));
    testWidgets('leave $look', (t) => shot(t, 'call-leave-$look', dark: dark, size: small, act: (c, me, mei, dan) async {
      await t.tap(find.text('Leave').first);
    }));
    testWidgets('control asked $look', (t) => shot(t, 'call-control-asked-$look', dark: dark, act: (c, me, mei, dan) async {
      await me.shareScreens([_screen]);
      c.read(sectionProvider.notifier).set(Section.messenger);
      await mei.send('control', {'type': 'ask', 'screen': me.shown.keys.single, 'key': PairKey().public}, to: 'me');
    }));
    testWidgets('control $look', (t) => shot(t, 'call-control-$look', dark: dark, act: (c, me, mei, dan) async {
      await dan.shareScreens([_screen]);
      await _wait(t, 700);
      await t.tap(find.text('Ask to control'));
      await _wait(t, 300);
      await dan.send('control', {'type': 'yes', 'screen': dan.shown.keys.single, 'key': PairKey().public, 'mac': true}, to: 'me');
    }));

    // Several screens at once. Mei's is a white page and Daniel's a black one, to see the buttons on both.
    testWidgets('several screens: two at normal size $look', (t) {
      return shot(t, 'screens-two-$look', dark: dark, act: (c, me, mei, dan) async {
        me.drawScreen = (id) => _picture(light: id.startsWith('mei'));
        await mei.shareScreens([_screen]);
        await dan.shareScreens([_screen]);
      });
    });
    testWidgets('several screens: one enlarged $look', (t) {
      return shot(t, 'screens-enlarged-$look', dark: dark, act: (c, me, mei, dan) async {
        me.drawScreen = (id) => _picture(light: id.startsWith('mei'));
        await mei.shareScreens([_screen]);
        await dan.shareScreens([_screen]);
        await _wait(t, 700);
        await t.tap(find.byTooltip('Enlarge').first);
      });
    });
    testWidgets('several screens: three $look', (t) {
      return shot(t, 'screens-three-$look', dark: dark, act: (c, me, mei, dan) async {
        me.drawScreen = (id) => _picture(light: !id.startsWith('dan/s'), fill: false);
        await mei.shareScreens([_screen]);
        await dan.shareScreens([_screen, _window]);
      });
    });
    testWidgets('several screens: a doc and a screen $look', (t) {
      return shot(t, 'screens-doc-$look', dark: dark, act: (c, me, mei, dan) async {
        me.drawScreen = (id) => _picture(light: !dark, fill: false);
        c.listen(docsProvider, (_, _) {});
        await _wait(t, 300);
        final doc = c.read(togetherItemsProvider(TogetherKind.doc)).first.id;
        await mei.send('together', {'kind': 'doc', 'id': doc, 'open': true});
        await mei.shareScreens([_screen]);
      });
    });
  }
  // Four in a small window, mine among them, while I control Daniel's: the longest bar on the smallest tile.
  testWidgets('several screens: four small', (t) {
    return shot(t, 'screens-four-small-dark', dark: true, size: small, act: (c, me, mei, dan) async {
      me.drawScreen = (id) => _picture(light: id.startsWith('mei'));
      await mei.shareScreens([_screen]);
      await dan.shareScreens([_screen, _window]);
      await me.shareScreens([_screen]);
      await _wait(t, 700);
      await t.tap(find.text('Ask to control').last);
      await _wait(t, 300);
      final yes = {'type': 'yes', 'screen': dan.shown.keys.first, 'key': PairKey().public, 'mac': true};
      await dan.send('control', yes, to: 'me');
    });
  });
  testWidgets('more menu', (t) => shot(t, 'call-more-light', dark: false, size: small, act: (c, me, mei, dan) async {
    await t.tap(find.byTooltip('More'));
  }));
  testWidgets('pick a mind map', (t) => shot(t, 'call-pick-dark', dark: true, size: small, act: (c, me, mei, dan) async {
    await t.tap(find.byTooltip('More'));
    await _wait(t, 400);
    await t.tap(find.text('Mind map'));
  }));
  testWidgets('chat small', (t) => shot(t, 'call-chat-small-dark', dark: true, size: small, act: (c, me, mei, dan) async {
    await chat(mei, dan);
    await mei.shareScreens([_screen]);
    await _wait(t, 700);
    await t.tap(find.byTooltip('Chat'));
  }));
  testWidgets('captions without a key', (t) => shot(t, 'call-captions-nokey-dark', dark: true, size: small, act: (c, me, mei, dan) async {
    await _wait(t, 300);
  }));
  testWidgets('switch question', (t) => shot(t, 'call-switch-light', dark: false, size: small, act: (c, me, mei, dan) async {
    c.read(sectionProvider.notifier).set(Section.messenger);
    unawaited(c.read(askToSwitchCallProvider)(c.read(activeCallProvider)!));
  }));
});
