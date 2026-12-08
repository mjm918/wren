import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What a person may do in the team space.
enum Access {
  owner('Owner', 'Can change team settings'),
  member('Member', 'Reads and writes in these groups'),
  guest('Guest', 'Only sees chats in these groups');

  const Access(this.label, this.can);
  final String label;
  final String can;

  static Access parse(String? name) => Access.values.firstWhere((a) => a.name == name, orElse: () => Access.member);
}

/// One person, as the team's server knows them.
///
/// Team members come from the server through [teamDirectoryProvider]. Guests
/// and extra notes are kept by the team as `contact` records and are merged
/// on top of this in the Contacts part.
@immutable
class Person {
  const Person({
    required this.id,
    required this.name,
    this.role = '',
    this.colorValue = 0xFF7C7C82,
    this.online = false,
    this.city = '',
    this.utcOffsetMinutes,
    this.email = '',
    this.phone = '',
    this.team = '',
    this.managerId,
    this.joined,
    this.access = Access.member,
  });

  final String id;
  final String name;

  /// Job, like "Designer".
  final String role;

  /// Avatar colour, as 0xAARRGGBB.
  final int colorValue;
  final bool online;

  /// Where the person works from, like "Tokyo". Empty if not known.
  final String city;

  /// Minutes ahead of UTC at that place. Null if not known.
  final int? utcOffsetMinutes;
  final String email;
  final String phone;
  final String team;
  final String? managerId;
  final DateTime? joined;
  final Access access;

  Color get color => Color(colorValue);
  bool get isGuest => access == Access.guest;

  /// First name, for short lines like "Mei and Ravi".
  String get firstName => name.trim().split(RegExp(r'\s+')).first;

  /// The wall-clock time where this person is, like "11:42", or null.
  String? localTime(DateTime now) {
    final off = utcOffsetMinutes;
    if (off == null) return null;
    final t = now.toUtc().add(Duration(minutes: off));
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Person copyWith({
    String? name,
    String? role,
    int? colorValue,
    bool? online,
    String? city,
    int? utcOffsetMinutes,
    String? email,
    String? phone,
    String? team,
    String? managerId,
    DateTime? joined,
    Access? access,
  }) =>
      Person(
        id: id,
        name: name ?? this.name,
        role: role ?? this.role,
        colorValue: colorValue ?? this.colorValue,
        online: online ?? this.online,
        city: city ?? this.city,
        utcOffsetMinutes: utcOffsetMinutes ?? this.utcOffsetMinutes,
        email: email ?? this.email,
        phone: phone ?? this.phone,
        team: team ?? this.team,
        managerId: managerId ?? this.managerId,
        joined: joined ?? this.joined,
        access: access ?? this.access,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'role': role,
        'color': colorValue,
        'online': online,
        'city': city,
        'utcOffsetMinutes': utcOffsetMinutes,
        'email': email,
        'phone': phone,
        'team': team,
        'managerId': managerId,
        'joined': joined?.toIso8601String(),
        'access': access.name,
      };

  factory Person.fromJson(Map<String, dynamic> j) => Person(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        role: (j['role'] as String?) ?? '',
        colorValue: (j['color'] as int?) ?? 0xFF7C7C82,
        online: (j['online'] as bool?) ?? false,
        city: (j['city'] as String?) ?? '',
        utcOffsetMinutes: j['utcOffsetMinutes'] as int?,
        email: (j['email'] as String?) ?? '',
        phone: (j['phone'] as String?) ?? '',
        team: (j['team'] as String?) ?? '',
        managerId: j['managerId'] as String?,
        joined: j['joined'] == null ? null : DateTime.tryParse(j['joined'] as String),
        access: Access.parse(j['access'] as String?),
      );
}

/// Avatar colours used on the design board, by person.
abstract final class PersonColors {
  static const orange = 0xFFD9603F;
  static const green = 0xFF2A9A62;
  static const purple = 0xFF7D63D6;
  static const blue = 0xFF2F74E6;
  static const pink = 0xFFCF4A87;
  static const grey = 0xFF7C7C82;
  static const gold = 0xFFB9841A;
  static const teal = 0xFF2B8FA3;

  /// The colours a new contact can get, picked by a stable hash of the id.
  static const pick = [orange, green, purple, blue, pink, gold, teal];

  static int forId(String id) {
    var h = 0;
    for (final c in id.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return pick[h % pick.length];
  }
}

/// The six team members on the design board. Ids match the Messenger sample
/// data ("mei", "daniel"...), so a chat and a person line up.
final sampleTeam = <Person>[
  Person(
    id: 'aina',
    name: 'Aina Rahman',
    role: 'Product lead',
    colorValue: PersonColors.blue,
    online: true,
    city: 'Kuala Lumpur',
    utcOffsetMinutes: 480,
    email: 'aina@northstudio.example',
    phone: '+60 3 5550 0142',
    team: 'Product',
    joined: DateTime(2024, 3, 4),
    access: Access.owner,
  ),
  Person(
    id: 'daniel',
    name: 'Daniel Okafor',
    role: 'Finance',
    colorValue: PersonColors.green,
    online: true,
    city: 'Singapore',
    utcOffsetMinutes: 480,
    email: 'daniel@northstudio.example',
    phone: '+65 6555 0117',
    team: 'Finance',
    managerId: 'aina',
    joined: DateTime(2024, 6, 3),
  ),
  Person(
    id: 'mei',
    name: 'Mei Tanaka',
    role: 'Designer',
    colorValue: PersonColors.orange,
    online: true,
    city: 'Tokyo',
    utcOffsetMinutes: 540,
    email: 'mei@northstudio.example',
    phone: '+81 3 5550 0164',
    team: 'Design',
    managerId: 'aina',
    joined: DateTime(2025, 1, 6),
  ),
  Person(
    id: 'ravi',
    name: 'Ravi Menon',
    role: 'Engineer',
    colorValue: PersonColors.gold,
    online: true,
    city: 'Bengaluru',
    utcOffsetMinutes: 330,
    email: 'ravi@northstudio.example',
    phone: '+91 80 5550 0188',
    team: 'Engineering',
    managerId: 'aina',
    joined: DateTime(2024, 8, 5),
  ),
  Person(
    id: 'sofia',
    name: 'Sofia Marin',
    role: 'Marketing',
    colorValue: PersonColors.pink,
    city: 'Lisbon',
    utcOffsetMinutes: 0,
    email: 'sofia@northstudio.example',
    phone: '+351 21 555 0131',
    team: 'Marketing',
    managerId: 'aina',
    joined: DateTime(2024, 10, 7),
  ),
  Person(
    id: 'tomas',
    name: 'Tomas Berg',
    role: 'Support',
    colorValue: PersonColors.purple,
    city: 'Stockholm',
    utcOffsetMinutes: 60,
    email: 'tomas@northstudio.example',
    phone: '+46 8 555 0109',
    team: 'Support',
    managerId: 'aina',
    joined: DateTime(2025, 2, 3),
  ),
];

/// The team's people, from the server. Sends the full list on every change.
///
/// Default: the sample people from the design board. The real app overrides
/// this with the team's member list from the sign-in server.
final teamDirectoryProvider = Provider<Stream<List<Person>>>(
  (ref) => Stream<List<Person>>.multi((c) => c.add(sampleTeam)),
);

/// The current list from [teamDirectoryProvider], for widgets.
final teamPeopleProvider = StreamProvider<List<Person>>((ref) => ref.watch(teamDirectoryProvider));
