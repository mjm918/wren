import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../features/calendar/kit/day.dart';
import '../features/calendar/kit/people.dart' as kit;
import '../features/docs/docs_state.dart';
import '../features/email/mail_state.dart';
import '../features/meetings/call_models.dart';
import '../features/meetings/meetings_state.dart';
import '../features/tasks/models.dart';
import '../features/tasks/tasks_repository.dart';
import '../state/app_state.dart';

// Going from one part of the app to another: open a chat, a doc, a call or
// a new mail, and put a task into Tasks.

extension PutValue on Ref {
  /// Sets a `value()` provider. (The app's own `ref.set` is for widgets.)
  void put<T>(NotifierProvider<Val<T>, T> provider, T v) => read(provider.notifier).set(v);
}

/// Runs a job for a button that has no place to show a problem.
/// When the job fails, nothing happens.
void go(Future<void> job) => unawaited(job.catchError((Object _) {}));

// ---------------------------------------------------------------------------
// Chats
// ---------------------------------------------------------------------------

void showChat(Ref ref, String chatId) {
  ref.put(selectedChatProvider, chatId);
  ref.put(sectionProvider, Section.messenger);
}

String _sameName(String name) => name.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '-');

/// Opens the chat with one person, or one chat with several people.
///
/// For several people a channel called [name] is made. If there already is
/// one with that name and that many people, it is opened again, so a second
/// click does not make a second channel.
Future<void> openChatWith(Ref ref, Iterable<String> people, {required String name}) async {
  final repo = ref.read(chatRepositoryProvider);
  final ids = {...people}..remove(repo.me.id);
  if (ids.isEmpty) return;

  final String chatId;
  if (ids.length == 1) {
    chatId = await repo.startChat(ids.single);
  } else {
    final known = (ref.read(chatsProvider).value ?? const <Chat>[]).firstWhereOrNull(
      (c) => c.kind == ChatKind.channel && _sameName(c.name) == _sameName(name) && c.members == ids.length + 1,
    );
    chatId = known?.id ?? await repo.createChannel(name, ids.toList());
  }
  // The chat is picked before Messenger shows, so the wrong chat is never up.
  if (ref.mounted) showChat(ref, chatId);
}

/// "Mei", "Mei and Ravi", "Mei, Ravi and Daniel".
String namesLine(List<String> names) =>
    names.length < 2 ? names.join() : '${names.take(names.length - 1).join(', ')} and ${names.last}';

// ---------------------------------------------------------------------------
// A chat, doc or meeting that something came from
// ---------------------------------------------------------------------------

/// Opens the place a task or a note points to.
///
/// [kind] is "chat", "doc" or "meeting" and [id] is what that part saved.
/// A doc that is not found by id is looked up by the start of [label].
/// When the exact place is not known, only its part of the app is shown.
Future<void> openPlace(Ref ref, {required String kind, String? id, String label = ''}) async {
  switch (kind) {
    case 'doc':
      final docs = await ref.read(docsRepositoryProvider).docs();
      if (!ref.mounted) return;
      final text = label.trim().toLowerCase();
      final doc = docs.firstWhereOrNull((d) => d.id == id) ??
          docs.firstWhereOrNull((d) => d.title.trim().isNotEmpty && text.startsWith(d.title.trim().toLowerCase()));
      if (doc != null) ref.put(selectedDocProvider, doc.id);
      ref.put(sectionProvider, Section.docs);
    case 'meeting':
      ref.put(sectionProvider, Section.meetings);
    default:
      final chats = ref.read(chatsProvider).value;
      // A chat that is gone is not picked. Messenger then keeps its own chat.
      if (id != null && (chats == null || chats.any((c) => c.id == id))) ref.put(selectedChatProvider, id);
      ref.put(sectionProvider, Section.messenger);
  }
}

// ---------------------------------------------------------------------------
// Calls
// ---------------------------------------------------------------------------

var _joining = false;

/// What the others in a chat read when someone starts a call there.
const callStartedLine = 'I started a call here. Press the phone button at the top to join.';

/// Joins a call and shows it in Meetings, with the microphone on.
/// When it does not work, the Meetings home says why.
///
/// With [tellChat], a line is posted in that chat when this person is the
/// first one in the call, so the others know they can join. There is no
/// ringing yet.
Future<void> joinCall(Ref ref, Future<(CallTarget, Meeting?)> Function() find, {bool camera = false, String? tellChat}) async {
  if (_joining) return;
  _joining = true;
  ref.put(callEndedNoteProvider, null);
  ref.put(sectionProvider, Section.meetings);
  try {
    final (target, meeting) = await find();
    if (!ref.mounted) return;
    await ref.read(activeCallProvider.notifier).join(target, camera: camera, meeting: meeting);
    if (tellChat != null && ref.mounted && (ref.read(activeCallProvider)?.session.state.value.others.isEmpty ?? false)) {
      go(ref.read(chatRepositoryProvider).sendText(tellChat, callStartedLine));
    }
  } on Object catch (e) {
    if (ref.mounted) ref.put(callEndedNoteProvider, e is CallProblem ? e.message : 'Could not join the call. Check your connection.');
  } finally {
    _joining = false;
  }
}

/// The meeting with this name that is still on, or a new one. People who
/// join from the same calendar event land in the same call.
Future<Meeting> meetingNamed(MeetingsRepository repo, String title) async {
  final open = (await repo.watchMeetings().first).where((m) => !m.ended && m.title == title).toList();
  final found = open.firstWhereOrNull((m) => m.live) ?? open.firstOrNull;
  if (found == null) return repo.startInstant(title);
  // Looking it up by its code is what lets this person into its room.
  return await repo.findByCode(found.code) ?? found;
}

// ---------------------------------------------------------------------------
// Email
// ---------------------------------------------------------------------------

/// Opens Email with a new mail to [address].
void writeMailTo(Ref ref, String address) {
  if (address.trim().isEmpty) return;
  ref.put(mailMenuOpenProvider, false);
  ref.put(mailComposeProvider, ComposeStart(to: address.trim()));
  ref.put(sectionProvider, Section.email);
}

// ---------------------------------------------------------------------------
// Tasks
// ---------------------------------------------------------------------------

/// Where a task from another part goes: the list that is open in Tasks,
/// else the first list. With no list at all, one called "Tasks" is made.
Future<String> listForNewTasks(TasksRepository repo, String? openListId) async {
  final lists = await repo.watchLists().first;
  if (lists.any((l) => l.id == openListId)) return openListId!;
  return lists.isEmpty ? (await repo.addList('Tasks')).id : lists.first.id;
}

/// The chat as the place a task came from.
TaskSource chatSource(Chat chat) {
  final words = chat.kind == ChatKind.channel ? '${chat.name} chat' : 'chat with ${chat.name}';
  return TaskSource(kind: 'chat', short: 'the $words', label: words, ref: chat.id);
}

/// The id of the person a note names: "You", "Mei" or "Mei Tanaka".
String? personNamed(String who, List<kit.TeamPerson> people, {required String me}) {
  final name = who.trim().toLowerCase();
  if (name.isEmpty) return null;
  if (name == 'you' || name == 'me') return me;
  return people.firstWhereOrNull((p) => p.name.toLowerCase() == name || p.firstName.toLowerCase() == name)?.id;
}

/// The day a note names: "today", "tomorrow" or a weekday like "Thursday".
/// A weekday means the next one, and today counts.
Day? dayNamed(String when, Day today) {
  final word = when.trim().toLowerCase();
  if (word == 'today') return today;
  if (word == 'tomorrow') return today.addDays(1);
  for (var i = 0; i < 7; i++) {
    if (word == weekdayLong[i].toLowerCase() || word == weekdayShort[i].toLowerCase()) {
      return today.addDays((i + 1 - today.weekday) % 7);
    }
  }
  return null;
}

/// The notes of a call as one chat message.
String notesMessage(String title, String notesText) {
  final notes = CallNotes.parse(notesText);
  return [
    'Notes from $title',
    for (final n in notes.notes) n.time.isEmpty ? n.text : '${n.time} ${n.text}',
    if (notes.tasks.isNotEmpty) 'To do:',
    for (final t in notes.tasks)
      [
        '- ${t.title}',
        if (t.who.isNotEmpty || t.when.isNotEmpty) ' (${[t.who, t.when].where((s) => s.isNotEmpty).join(', ')})',
      ].join(),
  ].join('\n');
}
