// Pictures of the Contacts screen, to check the look by eye.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/contacts_shots_test.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/contacts/contact_models.dart';
import 'package:wren/features/contacts/contacts_list.dart';
import 'package:wren/features/contacts/contacts_screen.dart';
import 'package:wren/features/contacts/contacts_state.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import 'shot_helper.dart';

/// Wednesday 9 December 2026, 10:42, as on the design board.
final _now = DateTime(2026, 12, 9, 10, 42);

/// The "Groups" half of the switch (the person page also says "Groups").
final _groupsTab = find.descendant(of: find.byType(Segmented), matching: find.text('Groups'));

Finder _inList(String text) => find.descendant(of: find.byType(ContactsList), matching: find.text(text));

List<Override> get _clock => [clockProvider.overrideWithValue(() => _now)];

/// The answer drawn on the design board. It only lives here, for pictures:
/// the app itself never makes up an AI answer.
ContactsAi _boardAnswer() => ContactsAi(
      model: 'Llama 3.2',
      looking: const [AiSource('launch', isChat: true), AiSource('Pricing page')],
      question: 'Who knows about pricing?',
      intro: 'Three people. Best match first.',
      matches: [
        AiMatch(personId: 'mei', why: 'Wrote the pricing page draft.', source: 'Pricing page', onOpenSource: () {}),
        AiMatch(personId: 'daniel', why: 'Checked the numbers against the sheet.', source: 'launch, 10:33', onOpenSource: () {}),
        AiMatch(personId: 'ravi', why: 'Left two comments on the doc.', source: 'Pricing page, comments', onOpenSource: () {}),
      ],
      closing: 'Mei is online now, so ask Mei first.',
      typing: true,
      voice: true,
      onAsk: (_) {},
      onPickModel: () {},
      onReadAloud: () {},
    );

/// Every hook filled in, as it will be once the other parts are connected.
List<Override> _wired({Future<void> Function(Device device)? verify}) => [
      ..._clock,
      contactsMessageProvider.overrideWithValue((_) {}),
      contactsCallProvider.overrideWithValue((_) {}),
      contactsVideoProvider.overrideWithValue((_) {}),
      contactsMailProvider.overrideWithValue((_) {}),
      contactsInviteProvider.overrideWithValue(() {}),
      contactsMessageManyProvider.overrideWithValue((_, _) {}),
      contactsVerifyDeviceProvider.overrideWithValue((_, device) => verify?.call(device) ?? Future<void>.value()),
      contactsAiProvider.overrideWithValue(_boardAnswer()),
    ];

void main() => shotGroup(() {
      const screen = ContactsScreen();
      const section = Section.contacts;

      testWidgets('contacts dark', (t) => shotScreen(t, 'contacts-dark', dark: true, screen: screen, section: section, overrides: _clock));

      testWidgets('contacts light', (t) => shotScreen(t, 'contacts-light', dark: false, screen: screen, section: section, overrides: _clock));

      testWidgets(
        'contacts small dark',
        (t) => shotScreen(t, 'contacts-small-dark', dark: true, screen: screen, section: section, overrides: _clock, size: const Size(1080, 680)),
      );

      testWidgets(
        'contacts groups light',
        (t) => shotScreen(
          t,
          'contacts-groups-light',
          dark: false,
          screen: screen,
          section: section,
          overrides: [..._clock, selectedPersonProvider.overrideWith(() => Val('aina'))],
          act: (t) => t.tap(_groupsTab),
        ),
      );

      testWidgets(
        'contacts group page dark',
        (t) => shotScreen(
          t,
          'contacts-group-page-dark',
          dark: true,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) async {
            await t.tap(_groupsTab);
            await t.pump(const Duration(milliseconds: 600));
            await t.tap(_inList('Design'));
          },
        ),
      );

      testWidgets(
        'contacts members sheet light',
        (t) => shotScreen(
          t,
          'contacts-members-light',
          dark: false,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) async {
            await t.tap(_groupsTab);
            await t.pump(const Duration(milliseconds: 600));
            await t.tap(_inList('Design'));
            await t.pump(const Duration(milliseconds: 600));
            await t.tap(find.text('Add people').first);
          },
        ),
      );

      testWidgets(
        'contacts edit guest dark',
        (t) => shotScreen(
          t,
          'contacts-edit-dark',
          dark: true,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) async {
            await t.tap(_inList('Lena Hoff'));
            await t.pump(const Duration(milliseconds: 600));
            await t.tap(find.text('Edit'));
          },
        ),
      );

      testWidgets(
        'contacts add guest light',
        (t) => shotScreen(
          t,
          'contacts-add-light',
          dark: false,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) async {
            await t.tap(find.byTooltip('Add'));
            await t.pump(const Duration(milliseconds: 400));
            await t.tap(find.text('Add a guest'));
          },
        ),
      );

      testWidgets(
        'contacts add menu dark',
        (t) => shotScreen(
          t,
          'contacts-add-menu-dark',
          dark: true,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) => t.tap(find.byTooltip('Add')),
        ),
      );

      testWidgets(
        'contacts ai not set up dark',
        (t) => shotScreen(
          t,
          'contacts-ai-empty-dark',
          dark: true,
          screen: screen,
          section: section,
          overrides: _clock,
          act: (t) => t.tap(find.text('Ask AI').first),
        ),
      );

      testWidgets(
        'contacts wired dark',
        (t) => shotScreen(t, 'contacts-wired-dark', dark: true, screen: screen, section: section, overrides: _wired()),
      );

      testWidgets(
        'contacts wired light',
        (t) => shotScreen(t, 'contacts-wired-light', dark: false, screen: screen, section: section, overrides: _wired()),
      );

      testWidgets(
        'contacts wired small dark',
        (t) => shotScreen(
          t,
          'contacts-wired-small-dark',
          dark: true,
          screen: screen,
          section: section,
          overrides: _wired(),
          size: const Size(1080, 680),
          act: (t) => t.tap(find.text('Ask AI').first),
        ),
      );

      testWidgets('contacts checking keys light', (t) async {
        // A check that never ends, to draw the "Checking keys" state.
        final never = Completer<void>();
        await shotScreen(
          t,
          'contacts-checking-light',
          dark: false,
          screen: screen,
          section: section,
          overrides: [
            ..._wired(verify: (_) => never.future),
            selectedPersonProvider.overrideWith(() => Val('tomas')),
            contactsAiOpenProvider.overrideWith(() => Val<bool?>(false)),
          ],
          act: (t) => t.tap(find.text('Verify')),
        );
      });
    });
