import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../data/models.dart';
import '../features/ai/ai_service.dart';
import '../features/calendar/calendar_state.dart';
import '../features/calendar/kit/day.dart';
import '../features/calendar/kit/people.dart' as kit;
import '../features/contacts/contacts_state.dart';
import '../features/contacts/people.dart';
import '../features/docs/docs_state.dart';
import '../features/meetings/call_models.dart';
import '../features/meetings/meeting_plans.dart';
import '../features/meetings/meetings_state.dart';
import '../features/messenger/chat_media.dart';
import '../features/tasks/models.dart';
import '../features/tasks/tasks_state.dart';
import '../state/app_state.dart';
import '../state/clock.dart';
import 'ai_links.dart';
import 'contacts_ask.dart';
import 'doc_voice.dart';
import 'meeting_links.dart';
import 'places.dart';

/// Connects the parts of the app to each other.
///
/// Each part has "hook" providers that do nothing until they are set. This
/// list sets them: a button in one part opens a chat, a call, a doc or a
/// task in another, and the AI and voice the person set up are used where a
/// part asks for them.
///
/// Three rules hold for everything here:
/// - With no AI set up, every AI hook stays null, so the screens say so.
/// - Nothing is sent to the AI by itself. A hook only runs after a click.
/// - A hook that has no screen to open yet is left out. See the notes at
///   the end of this file.
List<Override> appLinks() => [
      // -- Tasks ------------------------------------------------------------
      tasksBreakDownProvider.overrideWith((ref) {
        final ai = ref.watch(aiServiceProvider);
        return ai == null ? null : (task) => breakDown(ai, task);
      }),
      tasksOpenSourceProvider.overrideWith(
        (ref) => (source) => go(openPlace(ref, kind: source.kind, id: source.ref, label: source.label)),
      ),

      // -- Docs -------------------------------------------------------------
      docAiProvider.overrideWith((ref) {
        final ai = ref.watch(aiServiceProvider);
        return ai == null ? null : LinkDocAi(ai, people: ref.watch(docPeopleProvider));
      }),
      docVoiceProvider.overrideWith((ref) {
        final speaker = ref.watch(speakerProvider);
        if (speaker == null) return null;
        final voice = SpeakerDocVoice(speaker);
        ref.onDispose(voice.dispose);
        return voice;
      }),

      // -- Calendar ---------------------------------------------------------
      calendarJoinCallProvider.overrideWith(
        (ref) => (event) {
              final code = event.meeting;
              go(joinCall(
                ref,
                same: (now) async {
                  if (code == null) return now.meeting?.title == event.title;
                  if (now.meeting?.code == code) return true;
                  if (now.meeting?.title != event.title) return false;
                  // Its own meeting is over: then the name decides, as below.
                  final own = await meetingWithCode(ref.read(meetingsRepositoryProvider), code);
                  return own == null || own.ended;
                },
                () async {
                  final repo = ref.read(meetingsRepositoryProvider);
                  // An event that was made by planning a meeting goes to exactly
                  // that meeting. Any other one goes by its name.
                  final meeting = (code == null ? null : await repo.findByCode(code)) ?? await meetingNamed(repo, event.title);
                  return (meeting.target, meeting);
                },
              ));
            },
      ),
      // A planned meeting and its calendar entry follow each other. See
      // meeting_links.dart.
      calendarMeetingChangedProvider.overrideWith((ref) => (event) => meetingFollowsEvent(ref, event).catchError((Object _) {})),
      calendarMeetingDeletedProvider.overrideWith((ref) => (event) => cancelMeetingOfEvent(ref, event).catchError((Object _) {})),
      calendarCopyInvitationProvider.overrideWith((ref) => (event) => copyInvitationOfEvent(ref, event).catchError((Object _) => false)),
      calendarMessageProvider.overrideWith(
        (ref) => (event) => go(openChatWith(ref, event.people, name: event.title)),
      ),
      calendarPrepareProvider.overrideWith((ref) {
        final ai = ref.watch(aiServiceProvider);
        if (ai == null) return null;
        final docs = ref.watch(docsRepositoryProvider);
        final tasks = ref.watch(tasksRepositoryProvider);
        final people = ref.watch(kit.teamPeopleProvider);
        return (event) => prepareBrief(ai, event, docs: docs, tasks: tasks, people: people);
      }),
      calendarListenProvider.overrideWith((ref) {
        final speaker = ref.watch(speakerProvider);
        return speaker == null ? null : (event, brief) => go(speaker.say(brief.points.map((p) => p.text).join(' ')));
      }),
      calendarOpenLinkProvider.overrideWith(
        (ref) => (link) => go(openPlace(ref, kind: link.kind, id: link.ref, label: link.label)),
      ),

      // -- Contacts ---------------------------------------------------------
      // A guest is a card the team keeps, not someone on the chat server, so
      // there is no chat or call to open for a guest.
      contactsMessageProvider.overrideWith(
        (ref) => (person) {
              if (!person.isGuest) go(openChatWith(ref, [person.id], name: person.name));
            },
      ),
      contactsCallProvider.overrideWith((ref) => (person) => _call(ref, person, camera: false)),
      contactsVideoProvider.overrideWith((ref) => (person) => _call(ref, person, camera: true)),
      // Email is not a part of Wren: the computer's own mail app opens.
      contactsMailProvider.overrideWith((ref) => (person) => go(writeMailTo(person.email))),
      contactsMessageManyProvider.overrideWith(
        (ref) => (people, group) {
              final team = [for (final p in people) if (!p.isGuest) p];
              go(openChatWith(ref, team.map((p) => p.id), name: group?.name ?? namesLine([for (final p in team) p.firstName])));
            },
      ),
      contactsSetUpAiProvider.overrideWith((ref) => () => ref.put(settingsOpenProvider, true)),
      contactsAiProvider.overrideWith(contactsAi),

      // -- Messenger -------------------------------------------------------
      // The phone and camera buttons of a chat: the call runs in the chat's
      // own room, so everyone in the chat can join it with the same button.
      chatCallProvider.overrideWith(
        (ref) => (chat, {required camera}) => go(joinCall(
              ref,
              camera: camera,
              same: (now) => now.target.roomId == chat.id,
              () async => (CallTarget(roomId: chat.id, title: chat.name), null),
              tellChat: chat.id,
            )),
      ),

      // -- AI ---------------------------------------------------------------
      aiTaskSinkProvider.overrideWith(
        (ref) => ref.watch(aiServiceProvider) == null ? null : ref.watch(_chatTasksProvider),
      ),

      // -- Meetings ---------------------------------------------------------
      meetingCalendarProvider.overrideWith((ref) => CalendarForMeetings(ref.watch(calendarRepositoryProvider))),
      meetingCalendarsProvider.overrideWith(calendarsForMeetings),
      callAddTaskProvider.overrideWith((ref) => (item) => _addCallTask(ref, item)),
      callShareNotesProvider.overrideWith((ref) {
        final call = ref.watch(activeCallProvider);
        if (call == null) return null;
        final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
        final open = ref.watch(selectedChatProvider);
        // A call started in a chat shares there. Else it is the chat that is
        // open in Messenger. The button names the chat, so the person sees it.
        final chat = chats.firstWhereOrNull((c) => c.id == call.target.roomId) ?? chats.firstWhereOrNull((c) => c.id == open);
        if (chat == null || chat.kind == ChatKind.ai) return null;
        final repo = ref.watch(chatRepositoryProvider);
        return CallShareNotes(chatName: chat.name, send: (notes) => repo.sendText(chat.id, notesMessage(call.target.title, notes)));
      }),

      // -- Left out on purpose ----------------------------------------------
      // These stay null. Each needs something that is not in the app yet:
      // - tasksAskAiProvider: an "Ask AI" panel in Tasks to show the question
      //   and the answer.
      // - tasksShareListProvider, shareDocHookProvider: a sheet to pick who
      //   to share with.
      // - contactsInviteProvider: the address of the sign-in server's invite
      //   page.
      // - contactsVerifyDeviceProvider: not part of this file.
    ];

/// Starts a call in the chat with this person and shows it in Meetings.
void _call(Ref ref, Person person, {required bool camera}) {
  if (person.isGuest) return;
  Future<String> chat() => ref.read(chatRepositoryProvider).startChat(person.id);
  go(joinCall(ref, camera: camera, same: (now) async => now.target.roomId == await chat(), () async {
    return (CallTarget(roomId: await chat(), title: person.name), null);
  }));
}

/// "Make tasks" on an AI answer in Messenger: one task for each point, in
/// the list that is open in Tasks. Each task remembers the chat it is from.
final _chatTasksProvider = Provider<Future<void> Function(List<String> titles)>((ref) {
  return (titles) async {
    final repo = ref.read(tasksRepositoryProvider);
    final open = ref.read(tasksViewProvider)?.listId;
    final chatId = ref.read(selectedChatProvider);
    final chat = (ref.read(chatsProvider).value ?? const <Chat>[]).firstWhereOrNull((c) => c.id == chatId);
    final listId = await listForNewTasks(repo, open);
    for (final title in titles) {
      await repo.addTask(listId: listId, title: title, source: chat == null ? null : chatSource(chat));
    }
  };
});

/// "Add to Tasks" on an action item in the notes of a call.
Future<void> _addCallTask(Ref ref, CallActionItem item) async {
  final repo = ref.read(tasksRepositoryProvider);
  final open = ref.read(tasksViewProvider)?.listId;
  final call = ref.read(activeCallProvider);
  final people = ref.read(kit.teamPeopleProvider);
  final today = Day.of(ref.read(clockProvider)());
  final title = call?.target.title;
  await repo.addTask(
    listId: await listForNewTasks(repo, open),
    title: item.title,
    assignee: personNamed(item.who, people, me: repo.me),
    due: dayNamed(item.when, today),
    source: call == null || title == null
        ? null
        : TaskSource(kind: 'meeting', short: title, label: '$title, meeting notes', ref: call.meeting?.id ?? call.target.roomId),
  );
}
