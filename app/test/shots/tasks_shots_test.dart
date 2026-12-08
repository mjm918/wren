// The Tasks screen, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/tasks_shots_test.dart
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/tasks/tasks_logic.dart';
import 'package:wren/features/tasks/tasks_screen.dart';
import 'package:wren/features/tasks/tasks_state.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import 'shot_helper.dart';

/// The date and time on the design board: Monday 7 December 2026, 10:42.
final boardNow = DateTime(2026, 12, 7, 10, 42);

/// The board is drawn with every part of the app in place, so the hooks to
/// other parts are filled with stand-ins here.
List<Override> wired({Future<TaskBreakdown> Function()? breakDown}) => [
      clockProvider.overrideWithValue(() => boardNow),
      tasksInSyncProvider.overrideWithValue(true),
      tasksAskAiProvider.overrideWithValue((_) {}),
      tasksShareListProvider.overrideWithValue((_) {}),
      tasksOpenSourceProvider.overrideWithValue((_) {}),
      tasksBreakDownProvider.overrideWithValue(
        (_) => breakDown?.call() ?? Future.value(const TaskBreakdown(['Check it against last year', 'Fix the number in the doc'], onDevice: true)),
      ),
    ];

void main() => shotGroup(() {
      const s = TasksScreen();
      const small = Size(1080, 680);

      testWidgets('tasks dark', (t) => shotScreen(t, 'tasks-dark', dark: true, screen: s, section: Section.tasks, overrides: wired()));
      testWidgets('tasks light', (t) => shotScreen(t, 'tasks-light', dark: false, screen: s, section: Section.tasks, overrides: wired()));
      testWidgets(
        'tasks small dark',
        (t) => shotScreen(t, 'tasks-small-dark', dark: true, screen: s, section: Section.tasks, size: small, overrides: wired()),
      );
      testWidgets(
        'tasks small with details',
        (t) => shotScreen(t, 'tasks-small-details-dark', dark: true, screen: s, section: Section.tasks, size: small, overrides: wired(), act: (t) async {
          await t.tap(find.text('Write the launch post'));
        }),
      );
      testWidgets(
        'hooks not wired',
        (t) => shotScreen(t, 'tasks-unwired-light', dark: false, screen: s, section: Section.tasks, overrides: [
          clockProvider.overrideWithValue(() => boardNow),
        ]),
      );
      testWidgets(
        'a new task, two ideas added and a task checked',
        (t) => shotScreen(t, 'tasks-added-light', dark: false, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.text('Add').first);
          await t.pump(const Duration(milliseconds: 300));
          await t.tap(find.text('Add').first);
          await t.pump(const Duration(milliseconds: 300));
          await t.enterText(find.widgetWithText(TextField, 'New task'), 'Book the room for Thursday');
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pump(const Duration(milliseconds: 300));
          await t.tap(find.bySemanticsLabel('Mark done: Check the yearly price').first);
          await t.pump(const Duration(milliseconds: 300));
          await t.tap(find.text('Break it down with AI'));
        }),
      );
      testWidgets(
        'typing a new task',
        (t) => shotScreen(t, 'tasks-typing-dark', dark: true, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.enterText(find.widgetWithText(TextField, 'New task'), 'Book the room for Thursday');
        }),
      );
      testWidgets(
        'ai is thinking of steps',
        (t) => shotScreen(t, 'tasks-busy-dark', dark: true, screen: s, section: Section.tasks, overrides: wired(breakDown: () => Completer<TaskBreakdown>().future), act: (t) async {
          await t.tap(find.text('Break it down with AI'));
        }),
      );
      testWidgets(
        'board',
        (t) => shotScreen(t, 'tasks-board-dark', dark: true, screen: s, section: Section.tasks, overrides: [
          ...wired(),
          tasksLayoutProvider.overrideWith(() => Val(1)),
        ]),
      );
      testWidgets(
        'today from all lists',
        (t) => shotScreen(t, 'tasks-today-light', dark: false, screen: s, section: Section.tasks, overrides: [
          ...wired(),
          tasksViewProvider.overrideWith(() => Val<TasksView?>(const TasksView.smart(SmartKind.today))),
        ]),
      );
      testWidgets(
        'due date picker',
        (t) => shotScreen(t, 'tasks-due-dark', dark: true, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.text('Today, 17:00'));
        }),
      );
      testWidgets(
        'more menu',
        (t) => shotScreen(t, 'tasks-menu-light', dark: false, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.byTooltip('More'));
        }),
      );
      testWidgets(
        'search and older done tasks',
        (t) => shotScreen(t, 'tasks-search-dark', dark: true, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.byTooltip('Search tasks'));
          await t.pump(const Duration(milliseconds: 300));
          await t.enterText(find.widgetWithText(TextField, 'Search tasks'), 'price');
        }),
      );
      testWidgets(
        'older done tasks open',
        (t) => shotScreen(t, 'tasks-older-light', dark: false, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.text('6 more done tasks'));
        }),
      );
      testWidgets(
        'list menu',
        (t) => shotScreen(t, 'tasks-list-menu-dark', dark: true, screen: s, section: Section.tasks, overrides: wired(), act: (t) async {
          await t.tap(find.text('Website'), buttons: kSecondaryButton);
        }),
      );
    });
