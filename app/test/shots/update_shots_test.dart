// Pictures of the updater: Settings while downloading and once ready, and
// the sidebar line. Run: WREN_SHOTS=/some/folder flutter test test/shots/update_shots_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/updates/release.dart';
import 'package:wren/updates/updates.dart';
import '../support/demo_ai.dart';
import 'shot_helper.dart';

class _Fixed extends UpdateController {
  _Fixed(this.fixed);
  final UpdateState fixed;
  @override
  UpdateState build() => fixed;
}

const _next = Release(version: '0.1.0', build: 12, page: '', files: {});

void main() => shotGroup(() {
      final states = {
        'downloading': const UpdateState(stage: UpdateStage.downloading, current: '0.1.0 (build 11)', release: _next, progress: .42),
        'ready': const UpdateState(stage: UpdateStage.ready, current: '0.1.0 (build 11)', release: _next, progress: 1),
        'manual': const UpdateState(
          stage: UpdateStage.manual,
          current: '0.1.0 (build 11)',
          release: _next,
          note: 'Only the AppImage updates itself. Get the new version from the download page.',
        ),
      };
      for (final MapEntry(key: name, value: s) in states.entries) {
        for (final dark in [false, true]) {
          testWidgets(
            'updates $name ${dark ? 'dark' : 'light'}',
            (t) => shotScreen(t, 'updates-$name-${dark ? 'dark' : 'light'}', dark: dark, bare: true, screen: const AppShell(), overrides: [
              ...demoAi(),
              sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
              settingsOpenProvider.overrideWith(() => Val(true)),
              updateProvider.overrideWith(() => _Fixed(s)),
            ]),
          );
        }
      }
      testWidgets(
        'sidebar line when ready',
        (t) => shotScreen(t, 'updates-sidebar-light', dark: false, bare: true, screen: const AppShell(), overrides: [
          ...demoAi(),
          sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
          updateProvider.overrideWith(() => _Fixed(states['ready']!)),
        ]),
      );
    });
