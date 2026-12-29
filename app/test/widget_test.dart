import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/contacts/contacts_screen.dart';
import 'package:wren/features/docs/docs_screen.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/theme/tokens.dart';

Future<void> _open(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const ProviderScope(child: WrenApp(home: AppShell())));
  await tester.pump(const Duration(seconds: 3));
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('Messenger opens with the chat list and the open chat', (tester) async {
    await _open(tester);
    expect(find.text('Messenger'), findsWidgets);
    expect(find.text('Mei Tanaka'), findsWidgets);
    expect(find.text("Looks good. Let's ship on Thursday."), findsOneWidget);
    await _close(tester);
  });

  testWidgets('Typing a message and pressing Enter sends it', (tester) async {
    await _open(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Message launch'), 'Hello team');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Hello team'), findsOneWidget);
    expect(find.text('Sending…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Delivered'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('The Unread filter only shows chats with unread messages', (tester) async {
    await _open(tester);
    await tester.tap(find.text('Unread'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Daniel Okafor'), findsNothing);
    expect(find.text('design'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('The icons of the sidebar have the colour of the main buttons', (tester) async {
    await _open(tester);
    final icons = tester.widgetList<Icon>(find.descendant(of: find.byType(Sidebar), matching: find.byType(Icon)));
    final accent = tester.element(find.byType(Sidebar)).wt.accent;
    for (final section in Section.values) {
      expect(icons.firstWhere((i) => i.icon == section.icon).color, accent, reason: section.label);
    }
    await _close(tester);
  });

  testWidgets('The sidebar opens Docs and Contacts', (tester) async {
    await _open(tester);
    await tester.tap(find.text('Docs'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(DocsScreen), findsOneWidget);
    expect(find.text('Search docs'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Contacts'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(ContactsScreen), findsOneWidget);
    expect(find.text('Search people'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _close(tester);
  });
}
