import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/surfaces.dart';
import 'contact_models.dart';
import 'contacts_ai_panel.dart';
import 'contacts_list.dart';
import 'contacts_logic.dart';
import 'contacts_state.dart';
import 'group_page.dart';
import 'person_page.dart';

/// Contacts: the list of people and groups, the open person or group, and
/// the Ask AI panel.
///
/// In a wide window the AI panel sits beside the page. In a narrow window it
/// floats over the page instead, so the page keeps its room.
class ContactsScreen extends ConsumerWidget {
  const ContactsScreen({super.key});

  static const _list = 280.0;
  static const _panel = 308.0;
  static const _minPage = 480.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = ref.watch(contactPeopleProvider);
    final groups = ref.watch(contactGroupsProvider).value ?? const <ContactGroup>[];
    final groupId = ref.watch(openGroupProvider);
    final group = groups.firstWhereOrNull((g) => g.id == groupId);
    final person = currentPerson(people, ref.watch(selectedPersonProvider));
    final picked = ref.watch(contactsAiOpenProvider);
    final aiReady = ref.watch(contactsAiProvider) != null;

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= _list + 1 + _minPage + _panel;
        final ai = picked ?? (wide && aiReady);
        void toggle() => ref.set(contactsAiOpenProvider, !ai);

        Widget panel({required bool floating}) => Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
              child: SizedBox(width: _panel - 8, child: ContactsAiPanel(floating: floating, onClose: toggle)),
            );

        final Widget page;
        if (group != null) {
          page = GroupPage(group: group, groups: groups, people: people, aiOpen: ai, onToggleAi: toggle);
        } else if (person != null) {
          page = PersonPage(entry: person, people: people, groups: groups, aiOpen: ai, onToggleAi: toggle);
        } else {
          page = const _NoOne();
        }

        return Stack(
          children: [
            Row(
              children: [
                const SizedBox(width: _list, child: ContactsList()),
                const Hairline(vertical: true),
                Expanded(child: page),
                if (wide)
                  AnimatedSize(
                    duration: const Duration(milliseconds: 320),
                    curve: WMotion.easeOut,
                    alignment: Alignment.centerLeft,
                    child: ai ? panel(floating: false) : const SizedBox(width: 0, height: double.infinity),
                  ),
              ],
            ),
            if (!wide && ai)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                child: panel(floating: true)
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 180))
                    .moveX(begin: 24, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
              ),
          ],
        );
      },
    );
  }
}

class _NoOne extends StatelessWidget {
  const _NoOne();

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text('No people yet. Add a guest with the plus button.', textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
      ),
    );
  }
}
