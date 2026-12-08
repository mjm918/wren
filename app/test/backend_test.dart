// The parts of the real backends that are plain logic (no server needed).
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/matrix_auth.dart';
import 'package:wren/backend/matrix_chat.dart';
import 'package:wren/data/models.dart';
import 'package:wren/src/rust/api/core.dart' as rust;

rust.MessageItem _msg(String id, String who, int ts, {bool own = false, String body = 'hi', List<String> readBy = const [], rust.SendState state = const rust.SendState.sent(), int thumbs = 0}) => rust.MessageItem(
      id: id,
      eventId: '\$$id',
      senderId: '@$who:example.test',
      senderName: who,
      timestampMs: ts,
      isOwn: own,
      content: rust.MessageContent.text(body: body),
      reactions: [if (thumbs > 0) rust.Reaction(key: '👍', count: thumbs, byMe: false)],
      sendState: state,
      isEdited: false,
      readBy: readBy,
    );

void main() {
  final now = DateTime(2026, 12, 7, 15, 0);
  int at(int day, int h, int m) => DateTime(2026, 12, day, h, m).millisecondsSinceEpoch;

  test('team addresses', () {
    expect(normalizeTeamAddress(' north.example.com/ '), 'north.example.com');
    expect(normalizeTeamAddress('localhost:8009'), 'http://localhost:8009');
    expect(normalizeTeamAddress('127.0.0.1:8008'), 'http://127.0.0.1:8008');
    expect(normalizeTeamAddress('https://chat.example.com'), 'https://chat.example.com');
    expect(teamNameFromAddress('north.example.com'), 'North');
    expect(teamNameFromAddress('https://matrix.acme.org'), 'Acme');
    expect(teamNameFromAddress('http://localhost:8009'), 'Localhost');
  });

  test('a typed sign-in name becomes an exact address', () {
    expect(exactUserId('mei', 'north.example.com'), '@mei:north.example.com');
    expect(exactUserId(' @mei:other.org ', 'north.example.com'), '@mei:other.org');
    expect(exactUserId('mei.tanaka-2', 'localhost:8009'), '@mei.tanaka-2:localhost:8009');
    expect(exactUserId('Mei Tanaka', 'north.example.com'), isNull);
    expect(exactUserId('Mei', 'north.example.com'), isNull);
    expect(exactUserId('', 'north.example.com'), isNull);
    expect(exactUserId('@:x', 'north.example.com'), isNull);
  });

  test('time and day labels', () {
    expect(chatTimeLabel(at(7, 10, 42), now), '10:42');
    expect(chatTimeLabel(at(5, 9, 0), now), 'Sat');
    expect(chatTimeLabel(at(1, 9, 0), now), 'Tue'); // six days ago is still "this week"
    expect(chatTimeLabel(at(0, 9, 0), now), '30 Nov');
    expect(dayLabel(at(7, 1, 0), now), 'Today');
    expect(dayLabel(at(6, 23, 0), now), 'Yesterday');
    expect(dayLabel(at(4, 12, 0), now), 'Friday');
    expect(fileSize(900), '900 B');
    expect(fileSize(15 * 1024), '15 KB');
    expect(fileSize(1024 * 1024 * 3 ~/ 2), '1.5 MB');
  });

  test('a room becomes a chat row', () {
    final channel = chatFromRoom(
      rust.RoomSummary(
        id: '!a:x', name: 'launch', isDirect: false, isEncrypted: true, isInvite: false,
        joinedMembers: BigInt.from(6), unreadMessages: BigInt.from(3), unreadMentions: BigInt.zero,
        lastMessage: rust.MessagePreview(senderId: '@mei:x', senderName: 'Mei Tanaka', text: 'Ready', timestampMs: at(7, 10, 42)),
      ),
      now,
    );
    expect(channel.kind, ChatKind.channel);
    expect(channel.preview, 'Mei: Ready');
    expect(channel.timeLabel, '10:42');
    expect(channel.unread, 3);
    expect(channel.members, 6);

    final dm = chatFromRoom(
      rust.RoomSummary(
        id: '!b:x', name: 'Mei Tanaka', isDirect: true, dmUserId: '@mei:x', isEncrypted: true, isInvite: false,
        joinedMembers: BigInt.two, unreadMessages: BigInt.zero, unreadMentions: BigInt.zero,
        lastMessage: rust.MessagePreview(senderId: '@mei:x', senderName: 'Mei Tanaka', text: 'See you', timestampMs: at(5, 9, 0)),
      ),
      now,
    );
    expect(dm.kind, ChatKind.person);
    expect(dm.preview, 'See you');
    expect(dm.members, 0);
  });

  test('the timeline: days, catch-up mark, read lines, thumbs, typing', () {
    final items = <rust.TimelineEntry>[
      rust.TimelineEntry.dayDivider(timestampMs: at(6, 18, 0)),
      rust.TimelineEntry.message(_msg('a', 'Sofia', at(6, 18, 20))),
      rust.TimelineEntry.message(_msg('b', 'Me', at(6, 18, 25), own: true, readBy: ['@sofia:x'])),
      const rust.TimelineEntry.readMarker(),
      rust.TimelineEntry.dayDivider(timestampMs: at(7, 10, 0)),
      for (var i = 0; i < 5; i++) rust.TimelineEntry.message(_msg('n$i', 'Mei', at(7, 10, 20 + i), thumbs: i == 0 ? 2 : 0)),
      rust.TimelineEntry.message(_msg('c', 'Me', at(7, 10, 38), own: true, readBy: ['@a:x', '@b:x'])),
      rust.TimelineEntry.message(_msg('d', 'Me', at(7, 10, 39), own: true, state: const rust.SendState.sending())),
    ];
    final out = timelineFromRust(items, now, typing: ['Mei']);

    expect((out[0] as DayEntry).label, 'Yesterday');
    final catchUp = out.whereType<CatchUpEntry>().single;
    expect(catchUp.newCount, 5);
    expect(catchUp.since, 'yesterday, 18:25');
    expect(out.indexOf(catchUp), 3);

    final msgs = {for (final e in out.whereType<MessageEntry>()) e.message.id: e.message};
    expect(msgs['n0']!.thumbs, 2);
    expect(msgs['a']!.mine, isFalse);
    // Only my last message keeps its line, plus anything still sending.
    expect(msgs['b']!.status, isNull);
    expect(msgs['c']!.status, isNull);
    expect(msgs['d']!.status, 'Sending…');
    expect(out.last, isA<TypingEntry>());

    // With few new messages there is no catch-up card.
    expect(timelineFromRust(items.sublist(0, 7), now).whereType<CatchUpEntry>(), isEmpty);
    // When my last message is delivered it says so with the time.
    final read = timelineFromRust(items.sublist(0, items.length - 1), now);
    expect(read.whereType<MessageEntry>().last.message.status, 'Read by 2 · 10:38');
  });
}
