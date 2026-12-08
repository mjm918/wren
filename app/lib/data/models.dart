import 'package:flutter/foundation.dart';

enum ChatKind { channel, person, ai }

@immutable
class Chat {
  const Chat({
    required this.id,
    required this.name,
    required this.kind,
    this.preview = '',
    this.timeLabel = '',
    this.unread = 0,
    this.typing,
    this.voicePreview = false,
    this.members = 0,
    this.encrypted = true,
  });

  final String id;
  final String name;
  final ChatKind kind;
  final String preview;
  final String timeLabel;
  final int unread;

  /// Name of the person typing, if any.
  final String? typing;
  final bool voicePreview;
  final int members;
  final bool encrypted;
}

@immutable
class DocRef {
  const DocRef({required this.title, required this.meta, this.source});
  final String title;
  final String meta;

  /// What the chat needs to fetch the file. null for sample data.
  final String? source;
}

@immutable
class VoiceNote {
  const VoiceNote({required this.seconds, this.transcript, this.transcribedBy, this.source});
  final int seconds;
  final String? transcript;
  final String? transcribedBy;

  /// What the chat needs to fetch the sound. null for sample data.
  final String? source;
}

@immutable
class Message {
  const Message({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.timeLabel,
    this.mine = false,
    this.text,
    this.translatedFrom,
    this.doc,
    this.voice,
    this.thumbs = 0,
    this.status,
  });

  final String id;
  final String senderId;
  final String senderName;
  final String timeLabel;
  final bool mine;
  final String? text;
  final String? translatedFrom;
  final DocRef? doc;
  final VoiceNote? voice;
  final int thumbs;

  /// Shown under my own messages: "Sending…", "Delivered", "Read by 4".
  final String? status;

  Message withoutStatus() => Message(
        id: id,
        senderId: senderId,
        senderName: senderName,
        timeLabel: timeLabel,
        mine: mine,
        text: text,
        translatedFrom: translatedFrom,
        doc: doc,
        voice: voice,
        thumbs: thumbs,
      );

  Message copyWith({String? status}) => Message(
        id: id,
        senderId: senderId,
        senderName: senderName,
        timeLabel: timeLabel,
        mine: mine,
        text: text,
        translatedFrom: translatedFrom,
        doc: doc,
        voice: voice,
        thumbs: thumbs,
        status: status ?? this.status,
      );
}

/// One row of a conversation, in the order it is drawn.
sealed class TimelineEntry {
  const TimelineEntry();
}

class DayEntry extends TimelineEntry {
  const DayEntry(this.label);
  final String label;
}

class MessageEntry extends TimelineEntry {
  const MessageEntry(this.message);
  final Message message;
}

/// Where the AI "Catch up" card sits: above the first unread message.
class CatchUpEntry extends TimelineEntry {
  const CatchUpEntry({required this.newCount, required this.since});
  final int newCount;
  final String since;
}

class TypingEntry extends TimelineEntry {
  const TypingEntry(this.senderId, this.senderName);
  final String senderId;
  final String senderName;
}

@immutable
/// Someone on the team, as shown when you look for people.
class PersonRef {
  const PersonRef({required this.id, required this.name});
  final String id;
  final String name;
}

class Me {
  const Me({required this.id, required this.name, this.team = ''});
  final String id;
  final String name;
  final String team;
}
