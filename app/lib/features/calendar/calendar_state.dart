import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/record_store.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import 'calendar_repository.dart';
import 'kit/day.dart';
import 'models.dart';

/// Where the calendar keeps its data. The default holds the sample week
/// from the design board. The app swaps in the team's encrypted store here.
final calendarStoreProvider = Provider<RecordStore>((ref) {
  final clock = ref.watch(clockProvider);
  final store = MemoryRecordStore(me: 'aina', clock: () => clock().millisecondsSinceEpoch);
  seedCalendarDemo(store, clock());
  ref.onDispose(store.dispose);
  return store;
});

final calendarRepositoryProvider = Provider<CalendarRepository>(
  (ref) => CalendarRepository(ref.watch(calendarStoreProvider), now: ref.watch(clockProvider)),
);

final calendarsProvider = StreamProvider<List<WCalendar>>((ref) => ref.watch(calendarRepositoryProvider).watchCalendars());
final calendarEventsProvider = StreamProvider<List<CalendarEvent>>((ref) => ref.watch(calendarRepositoryProvider).watchEvents());
final calendarBusyProvider = StreamProvider<List<BusyBlock>>((ref) => ref.watch(calendarRepositoryProvider).watchBusy());
final calendarBriefsProvider = StreamProvider<Map<String, EventBrief>>((ref) => ref.watch(calendarRepositoryProvider).watchBriefs());
final hiddenCalendarsProvider = StreamProvider<Set<String>>((ref) => ref.watch(calendarRepositoryProvider).watchHidden());

// What is open on the screen.

enum CalMode { day, week, month }

final calendarModeProvider = value<CalMode>(CalMode.week);

/// The day the big view is built around. Null means today.
final calendarFocusProvider = value<Day?>(null);

/// The month the small month shows, when it was paged away from the big
/// view. Null means it follows the big view.
final calendarMiniMonthProvider = value<Day?>(null);

/// The picked event, as [Occurrence.key]. Null means the next one up.
final selectedOccurrenceProvider = value<String?>(null);

/// Whether the panel on the right is open. Null means the user has not
/// picked yet: open when the window is wide.
final calendarDetailsOpenProvider = value<bool?>(null);

/// An event that is being made or changed in the editor.
class EventDraft {
  const EventDraft({required this.event, required this.isNew, required this.seq, this.day});

  final CalendarEvent event;
  final bool isNew;

  /// A number that is new each time the editor is opened, so a second
  /// "new event" starts with clean fields.
  final int seq;

  /// When one day of a repeating event was opened: that day.
  final Day? day;

  EventDraft copyWith({CalendarEvent? event}) => EventDraft(event: event ?? this.event, isNew: isNew, seq: seq, day: day);
}

/// The open editor. Null means no editor: the panel shows event details.
final calendarEditorProvider = value<EventDraft?>(null);

/// The event that plain words just added. It gets a "New" mark and the
/// field offers Undo. Null once the user moves on.
class QuickAdded {
  const QuickAdded({required this.eventId, required this.text, required this.day, this.startMin});
  final String eventId;

  /// The words that were typed, so Undo can put them back.
  final String text;
  final Day day;
  final int? startMin;
}

final calendarJustAddedProvider = value<QuickAdded?>(null);

/// The picked "find a time" row: the event's [Occurrence.key] and the row.
final pickedSlotProvider = value<(String, int)?>(null);

// Hooks to other parts of the app. Each one is off (null) until the app
// gives it a callback. A control with a null hook is shown switched off
// with a short reason; it never pretends to work.

/// "Join": opens the call of an event in Meetings.
final calendarJoinCallProvider = Provider<void Function(CalendarEvent event)?>((ref) => null);

/// An event that stands for a planned meeting ([CalendarEvent.leadsMeeting])
/// was moved, renamed or got a new length here. The meeting follows.
final calendarMeetingChangedProvider = Provider<Future<void> Function(CalendarEvent event)?>((ref) => null);

/// Such an event was deleted here. Its meeting is cancelled, when it never
/// started.
final calendarMeetingDeletedProvider = Provider<Future<void> Function(CalendarEvent event)?>((ref) => null);

/// Said before such an event is deleted.
const meetingGoesToo = 'Its meeting is cancelled too, if it has not started.';

/// "Copy invitation": puts the message that invites people to the event's
/// meeting on the clipboard. True when it is there.
final calendarCopyInvitationProvider = Provider<Future<bool> Function(CalendarEvent event)?>((ref) => null);

/// "Message": opens a chat with the people of an event in Messenger.
final calendarMessageProvider = Provider<void Function(CalendarEvent event)?>((ref) => null);

/// "Get me ready": asks AI for short notes before a meeting. The notes it
/// returns are saved with the event.
final calendarPrepareProvider = Provider<Future<EventBrief> Function(CalendarEvent event)?>((ref) => null);

/// "Listen": reads the notes aloud.
final calendarListenProvider = Provider<void Function(CalendarEvent event, EventBrief brief)?>((ref) => null);

/// "Open doc" and the links inside the notes: opens a chat message or doc.
final calendarOpenLinkProvider = Provider<void Function(BriefLink link)?>((ref) => null);
