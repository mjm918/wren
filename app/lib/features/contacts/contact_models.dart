import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'people.dart';

/// The record kinds Contacts keeps in the team's store.
abstract final class ContactKinds {
  /// What the team keeps about a person: a guest's whole card, or notes and
  /// another phone number for a team member.
  static const contact = 'contact';

  /// A named set of people.
  static const group = 'contact_group';

  /// One record per person (the id is that person's id): who they starred.
  static const favourites = 'contact_favourites';
}

/// What the team itself keeps about a person (record kind `contact`).
///
/// For a team member the record id is the person's id and only the extras are
/// used (notes, another phone number). For an outside guest ([guest] is true)
/// the record holds the whole card.
@immutable
class Contact {
  const Contact({
    required this.id,
    this.guest = false,
    this.name = '',
    this.role = '',
    this.company = '',
    this.email = '',
    this.phone = '',
    this.city = '',
    this.utcOffsetMinutes,
    this.colorValue,
    this.invitedBy,
    this.joined,
    this.notes = '',
  });

  final String id;
  final bool guest;
  final String name;

  /// What the person does, like "Client at Brightside".
  final String role;

  /// Where a guest works, like "Brightside".
  final String company;
  final String email;
  final String phone;
  final String city;

  /// Minutes ahead of UTC at that place. Null if not known.
  final int? utcOffsetMinutes;
  final int? colorValue;

  /// Id of the team member who added this guest.
  final String? invitedBy;
  final DateTime? joined;
  final String notes;

  /// True when there is nothing worth keeping for a team member.
  bool get hasNoExtras => !guest && phone.trim().isEmpty && notes.trim().isEmpty;

  Contact copyWith({
    String? name,
    String? role,
    String? company,
    String? email,
    String? phone,
    String? city,
    int? utcOffsetMinutes,
    bool clearUtcOffset = false,
    int? colorValue,
    String? notes,
  }) =>
      Contact(
        id: id,
        guest: guest,
        name: name ?? this.name,
        role: role ?? this.role,
        company: company ?? this.company,
        email: email ?? this.email,
        phone: phone ?? this.phone,
        city: city ?? this.city,
        utcOffsetMinutes: clearUtcOffset ? null : (utcOffsetMinutes ?? this.utcOffsetMinutes),
        colorValue: colorValue ?? this.colorValue,
        invitedBy: invitedBy,
        joined: joined,
        notes: notes ?? this.notes,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'guest': guest,
        'name': name,
        'role': role,
        'company': company,
        'email': email,
        'phone': phone,
        'city': city,
        'utcOffsetMinutes': utcOffsetMinutes,
        'color': colorValue,
        'invitedBy': invitedBy,
        'joined': joined?.toIso8601String(),
        'notes': notes,
      };

  factory Contact.fromJson(Map<String, dynamic> j) => Contact(
        id: j['id'] as String,
        guest: (j['guest'] as bool?) ?? false,
        name: (j['name'] as String?) ?? '',
        role: (j['role'] as String?) ?? '',
        company: (j['company'] as String?) ?? '',
        email: (j['email'] as String?) ?? '',
        phone: (j['phone'] as String?) ?? '',
        city: (j['city'] as String?) ?? '',
        utcOffsetMinutes: (j['utcOffsetMinutes'] as num?)?.toInt(),
        colorValue: (j['color'] as num?)?.toInt(),
        invitedBy: j['invitedBy'] as String?,
        joined: j['joined'] == null ? null : DateTime.tryParse(j['joined'] as String),
        notes: (j['notes'] as String?) ?? '',
      );
}

/// A named set of people (record kind `contact_group`).
@immutable
class ContactGroup {
  const ContactGroup({
    required this.id,
    required this.name,
    this.note = '',
    this.memberIds = const [],
    this.order = 0,
    this.created,
  });

  final String id;
  final String name;

  /// One short line about what the group is for. May be empty.
  final String note;
  final List<String> memberIds;

  /// Place in the Groups list, small first.
  final double order;

  /// When it was made. A person's groups are shown oldest first.
  final DateTime? created;

  bool has(String personId) => memberIds.contains(personId);

  ContactGroup copyWith({String? name, String? note, List<String>? memberIds}) => ContactGroup(
        id: id,
        name: name ?? this.name,
        note: note ?? this.note,
        memberIds: memberIds ?? this.memberIds,
        order: order,
        created: created,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'note': note,
        'members': memberIds,
        'order': order,
        'created': created?.toIso8601String(),
      };

  factory ContactGroup.fromJson(Map<String, dynamic> j) => ContactGroup(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        note: (j['note'] as String?) ?? '',
        memberIds: [for (final v in (j['members'] as List?) ?? const []) v as String],
        order: (j['order'] as num?)?.toDouble() ?? 0,
        created: j['created'] == null ? null : DateTime.tryParse(j['created'] as String),
      );
}

enum DeviceKind { laptop, phone }

/// A device a person signed in on. Comes from the server and the key store,
/// never from team records.
@immutable
class Device {
  const Device({
    required this.id,
    required this.name,
    this.kind = DeviceKind.laptop,
    this.verified = false,
    this.thisDevice = false,
    this.active = false,
    this.lastSeen,
    this.added,
    this.checkedAt,
  });

  final String id;
  final String name;
  final DeviceKind kind;

  /// True when its keys were checked.
  final bool verified;

  /// True for the device this app runs on.
  final bool thisDevice;

  /// True when the server says it is in use right now.
  final bool active;
  final DateTime? lastSeen;
  final DateTime? added;

  /// When its keys were checked, if that is known.
  final DateTime? checkedAt;

  Device copyWith({bool? verified, bool? active, DateTime? lastSeen, DateTime? checkedAt}) => Device(
        id: id,
        name: name,
        kind: kind,
        verified: verified ?? this.verified,
        thisDevice: thisDevice,
        active: active ?? this.active,
        lastSeen: lastSeen ?? this.lastSeen,
        added: added,
        checkedAt: checkedAt ?? this.checkedAt,
      );

  /// In use right now.
  bool activeAt(DateTime now) {
    if (thisDevice || active) return true;
    final seen = lastSeen;
    return seen != null && now.difference(seen).abs() < const Duration(minutes: 2);
  }

  /// The small line under the device name, like "Seen 5 hours ago".
  String seenLabel(DateTime now) {
    if (thisDevice) return 'This ${thisComputer()}';
    if (!verified) {
      final at = added ?? lastSeen;
      return at == null ? 'Not checked yet' : 'Added ${_when(at, now)}, not checked yet';
    }
    final checked = checkedAt;
    if (checked != null && now.difference(checked).abs() < const Duration(minutes: 2)) return 'Checked just now';
    if (active) return 'Seen now';
    final seen = lastSeen;
    if (seen == null) return 'Not seen yet';
    final gap = now.difference(seen);
    if (gap < const Duration(minutes: 2)) return 'Seen now';
    if (gap < const Duration(hours: 1)) return 'Seen ${gap.inMinutes} min ago';
    if (gap < const Duration(hours: 12)) return gap.inHours == 1 ? 'Seen 1 hour ago' : 'Seen ${gap.inHours} hours ago';
    return 'Seen ${_when(seen, now)}';
  }
}

/// What to call the computer the app runs on: "Mac", "PC" or "computer".
String thisComputer() {
  if (Platform.isMacOS) return 'Mac';
  if (Platform.isWindows) return 'PC';
  return 'computer';
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// "today", "yesterday", "on Friday" or "on 4 Dec".
String _when(DateTime at, DateTime now) {
  final a = at.toLocal(), n = now.toLocal();
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(a.year, a.month, a.day)).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 7) return 'on ${_weekdays[a.weekday - 1]}';
  return 'on ${a.day} ${_months[a.month - 1].substring(0, 3)}';
}

/// "January 2025".
String monthYear(DateTime d) => '${_months[d.month - 1]} ${d.year}';

/// Reads "+9", "5:30", "-3" or "UTC+1" as minutes ahead of UTC.
/// Null when the text is not a time difference.
int? parseUtcOffset(String text) {
  final m = RegExp(r'^\s*(?:utc|gmt)?\s*([+\-−]?)\s*(\d{1,2})(?:[:.](\d{1,2}))?\s*$', caseSensitive: false).firstMatch(text);
  if (m == null) return null;
  final hours = int.parse(m.group(2)!);
  final mins = int.tryParse(m.group(3) ?? '') ?? 0;
  if (hours > 14 || mins > 59) return null;
  final sign = (m.group(1) == '-' || m.group(1) == '−') ? -1 : 1;
  return sign * (hours * 60 + mins);
}

/// Writes minutes ahead of UTC as "+9" or "+5:30".
String formatUtcOffset(int minutes) {
  final a = minutes.abs();
  final h = a ~/ 60, m = a % 60;
  return '${minutes < 0 ? '-' : '+'}$h${m == 0 ? '' : ':${m.toString().padLeft(2, '0')}'}';
}

/// One person as the Contacts part shows them: the server's person with the
/// team's own record merged on top.
@immutable
class PersonEntry {
  const PersonEntry({
    required this.person,
    this.contact,
    this.isMe = false,
    this.favourite = false,
    this.devices = const [],
  });

  /// Merged: for a guest this is built from the `contact` record.
  final Person person;

  /// The team's record about this person, if there is one.
  final Contact? contact;
  final bool isMe;
  final bool favourite;
  final List<Device> devices;

  String get id => person.id;
  String get name => person.name;
  bool get isGuest => person.isGuest;
  String get notes => contact?.notes ?? '';

  /// The "Team" line. Guests say where they are from.
  String get teamLine {
    if (!isGuest) return person.team;
    final c = contact?.company.trim() ?? '';
    return c.isEmpty ? 'Outside the team' : '$c, outside the team';
  }

  /// Online if the server says so or a device is in use right now.
  bool onlineAt(DateTime now) => person.online || devices.any((d) => d.activeAt(now));
}
