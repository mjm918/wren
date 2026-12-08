# flutter_riverpod 3.3.2, with one small fix

This is the published `flutter_riverpod` 3.3.2 (MIT, see LICENSE) with one change
in `lib/src/core/provider_scope.dart`, in `scheduleRefresh`.

## Why

In 3.3.2, when a widget starts to watch a provider that has to be worked out
again, and that provider tells other providers about its new value, the library
calls `setState` on its scope widget in the middle of a build. Flutter's debug
mode reports "setState() or markNeedsBuild() called during build" and the
refresh is left hanging. In Wren this happened on every sign-out followed by a
sign-in. `test/riverpod_refresh_test.dart` shows the case.

## The change

While widgets are building, the task is kept without `setState`. The timer the
library already starts marks the scope dirty right after the build, so the
refresh still runs, one moment later.

## When to delete this folder

Newer versions (3.4.1 and up) need Dart 3.12. When the project moves to a
Flutter with Dart 3.12 or newer: delete this folder and the
`flutter_riverpod` entry under `dependency_overrides` in `pubspec.yaml`,
then run `flutter test test/riverpod_refresh_test.dart`. If it passes, the
fix is in the library itself.
