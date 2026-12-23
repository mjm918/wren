import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/painting.dart' show Color;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/chat_repository.dart';
import '../data/models.dart';
import '../data/record_store.dart';
import '../features/board/board_state.dart';
import '../features/calendar/calendar_state.dart';
import '../features/calendar/kit/people.dart' as cal;
import '../features/contacts/contact_models.dart' show Device;
import '../features/contacts/contacts_state.dart';
import '../features/contacts/people.dart';
import '../features/docs/doc_live.dart';
import '../features/docs/docs_state.dart';
import '../features/meetings/call_together.dart';
import '../features/meetings/guest_door.dart';
import '../features/meetings/live_captions.dart';
import '../features/meetings/guests_state.dart';
import '../features/meetings/livekit_call.dart';
import '../features/meetings/meetings_state.dart';
import '../features/meetings/recording/call_recorder.dart';
import '../features/meetings/recording/recording_jobs.dart';
import '../features/meetings/recording/recording_playback.dart';
import '../features/meetings/recording/recording_state.dart';
import '../features/meetings/recording/recordings.dart';
import '../features/meetings/remote_control.dart';
import '../features/tasks/tasks_state.dart';
import '../features/ai/ai_service.dart';
import '../features/ai/ai_setup.dart';
import '../features/messenger/chat_media.dart';
import '../features/search/search_index.dart';
import '../features/sharing/share_sheet.dart';
import '../features/signin/auth_backend.dart' show Account;
import '../features/signin/signin_controller.dart';
import '../src/rust/api/core.dart' as rust;
import '../state/app_state.dart';
import '../state/clock.dart';
import '../theme/tokens.dart';
import 'live_docs.dart';
import 'matrix_auth.dart';
import 'matrix_chat.dart';
import 'matrix_records.dart';
import 'real_spaces.dart';
import 'recordings.dart';
import 'media.dart';
import 'old_mail.dart';
import 'rust_ai.dart';
import 'rust_hands.dart';
import 'rust_search.dart';
import 'rust_vault.dart';
import '../src/rust/api/vault.dart' as rust_vault;
import 'team.dart';

/// Shown for the moment between sign-out and the sign-in screen.
class EmptyChatRepository extends ChatRepository {
  @override
  Me get me => const Me(id: '', name: '');
  @override
  Stream<List<Chat>> watchChats() => Stream.value(const []);
  @override
  Stream<List<TimelineEntry>> watchTimeline(String chatId) => Stream.value(const []);
  @override
  Future<void> sendText(String chatId, String text) async {}
}

/// Who the team's data is opened for: the signed-in person, and already on
/// the last sign-in step ("Connect AI"), which shows what the team has.
final teamAccountProvider = Provider<Account?>((ref) => ref.watch(sessionProvider) ?? ref.watch(signInProvider.select((s) => s.step == 3 ? s.account : null)));

/// The id of the room the whole team is in. Opened once per sign-in.
final teamRoomProvider = Provider<Future<String>?>((ref) {
  if (ref.watch(teamAccountProvider) == null) return null;
  final room = openTeamRoom();
  // Whoever needs the room sees the problem; nobody waiting is not an error.
  unawaited(room.then<void>((_) {}, onError: (Object _) {}));
  return room;
});

/// The team's shared data: tasks, calendar, docs, contacts notes, meetings.
/// Saved as end-to-end encrypted events in the team room.
final teamStoreProvider = Provider<RecordStore>((ref) {
  final account = ref.watch(teamAccountProvider);
  final room = ref.watch(teamRoomProvider);
  if (account == null || room == null) return MemoryRecordStore(me: '');
  // A newcomer needs the team's AI keys at once, so every device passes them on.
  final store = MatrixRecordStore(me: account.userId, openRoom: () async => RustRecordRoom(await room), passOn: const {aiRecordKind});
  ref.onDispose(store.dispose);
  unawaited(ensureTeamBasics(store));
  return store;
});

RecordStore _spacesStore(Ref ref) => ref.watch(spacesHubProvider) ?? MemoryRecordStore(me: '');

/// Which id each message is shown under in its chat. The chats and search
/// share it, so a found message can be jumped to. New for every sign-in.
final messageIdsProvider = Provider<MessageIds>((ref) {
  ref.watch(sessionProvider);
  return MessageIds();
});

/// Where guest links live, when not at `/meet` on the team's own address. For
/// the test server on this computer (server/local-up.sh), which has no proxy.
const _guestAddress = String.fromEnvironment('WREN_GUEST_URL');

/// Starts the Rust core and returns the providers that make the app talk to
/// the team's server, the person's AI, and ElevenLabs, instead of sample data.
///
/// [dataDir] is where this device keeps everything. The app passes nothing and
/// gets its own folder; tests pass a temporary folder.
Future<List<Override>> realBackends({Directory? dataDir, Future<void> Function(String url)? openUrl}) async {
  final support = dataDir ?? await getApplicationSupportDirectory();
  final temp = Directory(p.join(support.path, 'tmp'))..createSync(recursive: true);
  await rust.coreStart(dataDir: p.join(support.path, 'matrix'), deviceName: 'Wren on a $deviceWord');
  // Keys and the chat sign-in: encrypted, with the key in the system keychain.
  // What older versions kept in keys.json moves in and the file goes.
  final kept = await rust_vault.vaultOpen(dir: support.path);
  final vault = RustVault(support.path);
  // Wren had an Email part once. What it left on this device goes, one time.
  unawaited(clearOldMail(support: support, forgetSecrets: vault.deleteStartingWith, tempDir: getTemporaryDirectory));
  final macRecording = Platform.isMacOS ? MacRecording() : null;

  return [
    authBackendProvider.overrideWithValue(MatrixAuthBackend(openUrl: openUrl)),
    secretVaultProvider.overrideWithValue(vault),
    secretsNoteProvider.overrideWithValue(vaultNote(inKeychain: kept.inKeychain)),
    selectedChatProvider.overrideWith(() => Val<String?>(null)),
    pinnedChatIdsProvider.overrideWith(() => Val<Set<String>>(const {})),
    chatRepositoryProvider.overrideWith((ref) {
      final account = ref.watch(sessionProvider);
      if (account == null) return EmptyChatRepository();
      // Join the team room right after sign-in: the server only lets people
      // find each other by name once they share a room.
      ref.watch(teamRoomProvider);
      // Search starts with the chats, not when its window is first opened:
      // it has old messages to read in the background. Only listened to, so
      // the chats are not made again when the index is.
      ref.listen(searchIndexProvider, (_, _) {});
      return MatrixChatRepository(
        account,
        clock: ref.watch(clockProvider),
        ids: ref.watch(messageIdsProvider),
        team: () async {
          // The list may still be loading. Do not make anyone wait long.
          final people = await ref.read(teamPeopleProvider.future).timeout(const Duration(seconds: 5), onTimeout: () => ref.read(teamPeopleProvider).value ?? const <Person>[]);
          return [for (final person in people) PersonRef(id: person.id, name: person.name)];
        },
      );
    }),
    // Search over the chats and docs of the person who is signed in. The
    // index is one locked file on this computer, kept by the Rust core. Its
    // language model, if the person asks for smart search, is in one folder
    // for the whole app.
    searchIndexProvider.overrideWith((ref) {
      if (ref.watch(sessionProvider) == null) return null;
      final ids = ref.watch(messageIdsProvider);
      final index = RustSearchIndex(
        modelDir: p.join(support.path, 'models', 'minilm'),
        shownId: ids.shown,
        docs: ref.watch(spacesHubProvider),
        nameOf: (id) => (ref.read(teamPeopleProvider).value ?? const <Person>[]).where((person) => person.id == id).firstOrNull?.name ?? '',
      );
      ref.onDispose(index.dispose);
      // Nobody waits for it here. Whoever searches first sees a problem.
      unawaited(index.start().then<void>((_) {}, onError: (Object _) {}));
      return index;
    }),
    // Every list, calendar and doc is in an encrypted room of its own, so
    // only the people it is shared with can read it. No sample data.
    tasksStoreProvider.overrideWith(_spacesStore),
    calendarStoreProvider.overrideWith(_spacesStore),
    docsStoreProvider.overrideWith(_spacesStore),
    boardStoreProvider.overrideWith(_spacesStore),
    contactsStoreProvider.overrideWith(_spacesStore),
    shareSheetSharingProvider.overrideWith((ref) => ref.watch(spaceSharingProvider)),
    // Docs are edited together, live, through each doc's own room.
    docLiveProvider.overrideWith((ref) {
      final hub = ref.watch(spacesHubProvider);
      if (hub == null) return null;
      return (docId, saved) => RustDocLive.open(hub: hub, docId: docId, saved: saved);
    }),
    // The team's people are the members of the team room.
    teamDirectoryProvider.overrideWith((ref) {
      final room = ref.watch(teamRoomProvider);
      if (room == null) return Stream<List<Person>>.multi((c) => c.add(const []));
      return watchTeamPeople(room);
    }),
    cal.teamPeopleProvider.overrideWith((ref) => [for (final p in ref.watch(teamPeopleProvider).value ?? const <Person>[]) cal.TeamPerson(id: p.id, name: p.name, color: Color(p.colorValue))]),
    // Which devices each person has is not read from the server yet.
    deviceDirectoryProvider.overrideWith((ref) => Stream<Map<String, List<Device>>>.multi((c) => c.add(const {}))),
    // Meetings are shared records; calls run on the team's call server.
    meetingsRepositoryProvider.overrideWith((ref) {
      final people = ref.watch(teamPeopleProvider).value ?? const <Person>[];
      return RecordMeetingsRepository(
        ref.watch(teamStoreProvider),
        now: ref.watch(clockProvider),
        openRoom: (address, title) => rust.openSharedRoom(aliasLocalpart: address, name: title, roomType: meetingRoomType),
        names: {for (final p in people) p.id: p.name},
      );
    }),
    callConnectorProvider.overrideWith(
      (ref) => LiveKitCallConnector(
        MatrixCallTickets(
          me: ref.watch(sessionProvider)?.userId,
          // A meeting picked from the team's list: join its room first.
          enterRoom: (roomId) => enterMeetingRoom(ref.read(teamStoreProvider), roomId),
        ),
        now: ref.watch(clockProvider),
        nameOf: (who) => callName(who, ref.read(teamPeopleProvider).value ?? const <Person>[]),
      ),
    ),
    // Guest links live on the team's server, next to the call server.
    guestDoorProvider.overrideWith((ref) {
      final account = ref.watch(sessionProvider);
      if (account == null) return null;
      final base = _guestAddress.isNotEmpty ? _guestAddress : '${account.homeserver.replaceFirst(RegExp(r'/+$'), '')}/meet';
      return (roomId) => HttpGuestDoor(
        base: base,
        pass: () async => (await rust.callTicket(roomId: roomId)).token,
      );
    }),
    // Recordings are made on this Mac, locked, and kept in the meeting's room.
    if (macRecording != null) ...[callRecorderProvider.overrideWithValue(macRecording), recordingPlayerProvider.overrideWithValue(macRecording)],
    recordingShelfProvider.overrideWithValue(RecordingShelf(Directory(p.join(support.path, 'recordings')))),
    recordingTempProvider.overrideWithValue(temp),
    recordingNotesProvider.overrideWith((ref) => ref.watch(sessionProvider) == null ? null : RecordingNotes(ref.watch(teamStoreProvider))),
    recordingRoomProvider.overrideWith((ref) => ref.watch(sessionProvider) == null ? null : RustRecordingRoom(media: Directory(p.join(support.path, 'matrix', 'media')), temp: temp)),
    voicePlayerProvider.overrideWithValue(AudioVoicePlayer()),
    voiceRecorderProvider.overrideWithValue(MicRecorder(temp)),
    aiProbeProvider.overrideWithValue(RustAiProbe()),
    // The first person who saves an AI key saves it for the team.
    teamAiStoreProvider.overrideWith((ref) => ref.watch(teamAccountProvider) == null ? null : ref.watch(teamStoreProvider)),
    aiServiceProvider.overrideWith((ref) {
      final s = ref.watch(aiSetupProvider);
      final setup = ref.watch(aiSetupProvider.notifier);
      final model = s.activeModel, url = s.activeBaseUrl;
      if (model == null || url == null) return null;
      final local = s.activeIsLocal;
      return RustAiService(modelName: model, baseUrl: url, local: local, readKey: () async => local ? null : setup.serviceKey(), me: ref.watch(sessionProvider)?.name ?? '');
    }),
    speakerProvider.overrideWith((ref) {
      if (!ref.watch(aiSetupProvider.select((s) => s.voiceAdded))) return null;
      return RustSpeaker(readKey: ref.watch(aiSetupProvider.notifier).voiceKey, tempDir: temp);
    }),
    handsDriverProvider.overrideWithValue(RustHandsDriver()),
    // A doc or mind map that is opened in a call is shared with the people
    // of the team who are in it.
    callTogetherShareProvider.overrideWith((ref) {
      final sharing = ref.watch(spaceSharingProvider);
      if (sharing == null) return null;
      return (kind, id, people) async {
        final now = await sharing.audience(kind.name, id);
        if (now.everyone) return;
        await sharing.add(kind.name, id, people.difference({...now.people, ...now.invited}));
      };
    }),
    // Captions and notes in a call: every device turns its own microphone into
    // text and tells the others. Always there, because a teammate's device
    // may have the voice key when this one has not.
    callAiProvider.overrideWith((ref) {
      if (ref.watch(sessionProvider) == null) return null;
      final voice = ref.watch(aiSetupProvider.select((s) => s.voiceAdded));
      final ai = ref.watch(aiServiceProvider);
      bool wanted() => ref.read(callCaptionsOnProvider) || ref.read(callNotesWatchedProvider);
      final wants = ValueNotifier(wanted());
      ref.onDispose(wants.dispose);
      ref.listen(callCaptionsOnProvider, (_, _) => wants.value = wanted());
      ref.listen(callNotesWatchedProvider, (_, _) => wants.value = wanted());
      return LiveCallAi(
        wants: wants,
        openEars: voice ? () => RustEars.open(ref.read(aiSetupProvider.notifier).voiceKey) : null,
        writeNotes: ai is RustAiService ? ai.meetingNotes : null,
        translate: ai == null ? null : (text, language) => ai.translate(text, to: language),
        language: () {
          final l = ref.read(callCaptionLanguageProvider);
          return l == asSpoken ? null : l;
        },
        // Told while things are being built or closed, so a moment later.
        onActive: (on) => scheduleMicrotask(() {
          if (ref.mounted) ref.read(callCaptionsRunningProvider.notifier).set(on);
        }),
      );
    }),
    dictationProvider.overrideWith((ref) {
      if (!ref.watch(aiSetupProvider.select((s) => s.voiceAdded))) return null;
      return RustDictation(readKey: ref.watch(aiSetupProvider.notifier).voiceKey, tempDir: temp);
    }),
  ];
}
