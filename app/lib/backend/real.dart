import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart' show Color;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/chat_repository.dart';
import '../data/models.dart';
import '../data/record_store.dart';
import '../features/calendar/calendar_state.dart';
import '../features/calendar/kit/people.dart' as cal;
import '../features/contacts/contact_models.dart' show Device;
import '../features/contacts/contacts_state.dart';
import '../features/contacts/people.dart';
import '../features/docs/doc_live.dart';
import '../features/docs/docs_state.dart';
import '../features/meetings/guest_door.dart';
import '../features/meetings/guests_state.dart';
import '../features/meetings/livekit_call.dart';
import '../features/meetings/meetings_state.dart';
import '../features/tasks/tasks_state.dart';
import '../features/ai/ai_service.dart';
import '../features/ai/ai_setup.dart';
import '../features/email/mail_state.dart';
import '../features/messenger/chat_media.dart';
import '../features/sharing/share_sheet.dart';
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
import 'media.dart';
import 'rust_mail.dart';
import 'rust_ai.dart';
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

/// The id of the room the whole team is in. Opened once per sign-in.
final teamRoomProvider = Provider<Future<String>?>((ref) {
  if (ref.watch(sessionProvider) == null) return null;
  final room = openTeamRoom();
  // Whoever needs the room sees the problem; nobody waiting is not an error.
  unawaited(room.then<void>((_) {}, onError: (Object _) {}));
  return room;
});

/// The team's shared data: tasks, calendar, docs, contacts notes, meetings.
/// Saved as end-to-end encrypted events in the team room.
final teamStoreProvider = Provider<RecordStore>((ref) {
  final account = ref.watch(sessionProvider);
  final room = ref.watch(teamRoomProvider);
  if (account == null || room == null) return MemoryRecordStore(me: '');
  final store = MatrixRecordStore(me: account.userId, openRoom: () async => RustRecordRoom(await room));
  ref.onDispose(store.dispose);
  unawaited(ensureTeamBasics(store));
  return store;
});

RecordStore _spacesStore(Ref ref) => ref.watch(spacesHubProvider) ?? MemoryRecordStore(me: '');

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
  // Keys and passwords: encrypted, with the key in the system keychain. What
  // older versions kept in keys.json moves in and the file goes.
  final kept = await rust_vault.vaultOpen(dir: support.path);
  final vault = RustVault(support.path);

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
      return MatrixChatRepository(account, clock: ref.watch(clockProvider));
    }),
    // The person's own mailbox (IMAP and SMTP). Kept per signed-in account.
    mailRepositoryProvider.overrideWith((ref) {
      final account = ref.watch(sessionProvider);
      final folder = account == null ? 'nobody' : Uri.encodeComponent(account.userId);
      final repo = RustMailRepository(vault: vault, accountsFile: File(p.join(support.path, 'mail', '$folder.json')));
      ref.onDispose(repo.dispose);
      return repo;
    }),
    // Every list, calendar and doc is in an encrypted room of its own, so
    // only the people it is shared with can read it. No sample data.
    tasksStoreProvider.overrideWith(_spacesStore),
    calendarStoreProvider.overrideWith(_spacesStore),
    docsStoreProvider.overrideWith(_spacesStore),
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
    voicePlayerProvider.overrideWithValue(AudioVoicePlayer()),
    voiceRecorderProvider.overrideWithValue(MicRecorder(temp)),
    aiServiceProvider.overrideWith((ref) {
      final s = ref.watch(aiSetupProvider);
      final model = s.activeModel, url = s.activeBaseUrl;
      if (model == null || url == null) return null;
      final local = s.activeIsLocal;
      return RustAiService(modelName: model, baseUrl: url, local: local, readKey: () async => local ? null : vault.read(AiSetupController.keyService), me: ref.watch(sessionProvider)?.name ?? '');
    }),
    speakerProvider.overrideWith((ref) {
      if (!ref.watch(aiSetupProvider.select((s) => s.voiceAdded))) return null;
      return RustSpeaker(readKey: () => vault.read(AiSetupController.keyVoice), tempDir: temp);
    }),
    dictationProvider.overrideWith((ref) {
      if (!ref.watch(aiSetupProvider.select((s) => s.voiceAdded))) return null;
      return RustDictation(readKey: () => vault.read(AiSetupController.keyVoice), tempDir: temp);
    }),
  ];
}
