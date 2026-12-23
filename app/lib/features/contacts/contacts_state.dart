import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/record_store.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import 'contact_models.dart';
import 'contacts_logic.dart';
import 'contacts_repository.dart';
import 'contacts_seed.dart';
import 'people.dart';

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/// Where Contacts keeps its records. Default: an in-memory store with the
/// guests and groups from the design board. The real app overrides this with
/// the team's encrypted store.
final contactsStoreProvider = Provider<RecordStore>((ref) {
  final clock = ref.watch(clockProvider);
  final store = MemoryRecordStore(me: 'aina', clock: () => clock().millisecondsSinceEpoch);
  seedContactsDemo(store, clock());
  ref.onDispose(store.dispose);
  return store;
});

final contactsRepositoryProvider = Provider<ContactsRepository>(
  (ref) => ContactsRepository(ref.watch(contactsStoreProvider), now: ref.watch(clockProvider)),
);

final contactRecordsProvider = StreamProvider<List<Contact>>((ref) => ref.watch(contactsRepositoryProvider).watchContacts());
final contactGroupsProvider = StreamProvider<List<ContactGroup>>((ref) => ref.watch(contactsRepositoryProvider).watchGroups());
final contactFavouritesProvider = StreamProvider<Set<String>>((ref) => ref.watch(contactsRepositoryProvider).watchFavourites());

/// Each person's devices, by person id, from the server and the key store.
/// Sends the full map on every change.
///
/// Default: the sample devices from the design board. The real app overrides
/// this, and sends a new map when a device was checked.
final deviceDirectoryProvider = Provider<Stream<Map<String, List<Device>>>>((ref) {
  final clock = ref.watch(clockProvider);
  return Stream<Map<String, List<Device>>>.multi((c) => c.add(sampleDevices(clock())));
});

final devicesProvider = StreamProvider<Map<String, List<Device>>>((ref) => ref.watch(deviceDirectoryProvider));

/// Everyone Contacts shows: the team from [teamDirectoryProvider] with the
/// team's own `contact` records on top, then the guests.
final contactPeopleProvider = Provider<List<PersonEntry>>((ref) {
  return mergePeople(
    team: ref.watch(teamPeopleProvider).value ?? const [],
    contacts: ref.watch(contactRecordsProvider).value ?? const [],
    favourites: ref.watch(contactFavouritesProvider).value ?? const {},
    devices: ref.watch(devicesProvider).value ?? const {},
    me: ref.watch(contactsRepositoryProvider).me,
  );
});

// ---------------------------------------------------------------------------
// What is on screen
// ---------------------------------------------------------------------------

/// 0 is People, 1 is Groups.
final contactsTabProvider = value<int>(0);

/// The text in the search field. Empty means no search.
final contactsSearchProvider = value<String>('');

/// The open person. Null opens the first favourite, else the first person.
final selectedPersonProvider = value<String?>(null);

/// The open group. While this is set, the page shows the group, not a person.
final openGroupProvider = value<String?>(null);

/// Is the Ask AI panel open? Null means the user has not picked yet: open
/// when the window is wide and AI is set up.
final contactsAiOpenProvider = value<bool?>(null);

// ---------------------------------------------------------------------------
// Hooks into other parts of the app. Each is null until that part is wired.
// While a hook is null its control is shown faded with a short line why.
// ---------------------------------------------------------------------------

/// "Message": opens a chat with this person.
final contactsMessageProvider = Provider<void Function(Person person)?>((ref) => null);

/// "Call": starts a voice call with this person.
final contactsCallProvider = Provider<void Function(Person person)?>((ref) => null);

/// "Video": starts a video call with this person.
final contactsVideoProvider = Provider<void Function(Person person)?>((ref) => null);

/// "Mail" and a click on the email address: starts an email to this person
/// in the computer's own mail app.
final contactsMailProvider = Provider<void Function(Person person)?>((ref) => null);

/// "Verify" on a device: checks its keys. When it is done, the device
/// directory must send that device again with `verified: true`.
final contactsVerifyDeviceProvider = Provider<Future<void> Function(Person person, Device device)?>((ref) => null);

/// "Invite a teammate": opens the invite flow of the sign-in server.
final contactsInviteProvider = Provider<void Function()?>((ref) => null);

/// "Message" on a group, and "Message all three" in Ask AI: opens one chat
/// with these people. [group] is null when the people were picked by AI.
final contactsMessageManyProvider = Provider<void Function(List<Person> people, ContactGroup? group)?>((ref) => null);

/// "Set up AI" in the empty Ask AI panel: opens the AI settings.
final contactsSetUpAiProvider = Provider<void Function()?>((ref) => null);

/// What Ask AI knows and shows. Null means AI is not set up yet; the panel
/// then says so and takes no questions. The AI part of the app feeds this.
final contactsAiProvider = Provider<ContactsAi?>((ref) => null);

/// One thing AI is reading from, shown as a token: a chat or a doc.
@immutable
class AiSource {
  const AiSource(this.label, {this.isChat = false});
  final String label;

  /// True for a chat (shown with #), false for a doc.
  final bool isChat;
}

/// One person in an AI answer.
@immutable
class AiMatch {
  const AiMatch({required this.personId, required this.why, this.source, this.onOpenSource});
  final String personId;

  /// One short line: why this person.
  final String why;

  /// Where AI found it, like "Pricing page".
  final String? source;

  /// Opens that chat or doc. Null shows the source as plain text.
  final VoidCallback? onOpenSource;
}

/// The Ask AI panel's content, sent by the AI part of the app.
@immutable
class ContactsAi {
  const ContactsAi({
    required this.model,
    this.looking = const [],
    this.question,
    this.thinking = false,
    this.intro,
    this.matches = const [],
    this.closing,
    this.typing = false,
    this.voice = false,
    this.onAsk,
    this.onPickModel,
    this.onReadAloud,
  });

  /// The model's name, like "Llama 3.2".
  final String model;

  /// What AI may read for this question.
  final List<AiSource> looking;

  /// The last question the person asked.
  final String? question;

  /// True while AI has not started to answer.
  final bool thinking;

  /// First line of the answer.
  final String? intro;
  final List<AiMatch> matches;

  /// Last line of the answer.
  final String? closing;

  /// True while the answer is still coming in.
  final bool typing;

  /// True while the microphone is on.
  final bool voice;

  /// Sends a question. Null turns the field off.
  final void Function(String question)? onAsk;
  final VoidCallback? onPickModel;

  /// Reads the answer out loud.
  final VoidCallback? onReadAloud;
}
