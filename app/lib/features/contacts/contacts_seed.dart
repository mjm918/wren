import '../../data/record_store.dart';
import 'contact_models.dart';
import 'people.dart';

/// Fills a store with the guests, groups and the one favourite from the
/// design board. The six team members are not here: they come from the
/// team directory.
void seedContactsDemo(MemoryRecordStore store, DateTime now) {
  store.seed(ContactKinds.contact, [
    Contact(
      id: 'lena',
      guest: true,
      name: 'Lena Hoff',
      role: 'Client at Brightside',
      company: 'Brightside',
      email: 'lena@brightside.example',
      phone: '+49 30 5550 0176',
      city: 'Berlin',
      utcOffsetMinutes: 60,
      colorValue: PersonColors.grey,
      invitedBy: 'aina',
      joined: DateTime(2026, 11, 16),
    ).toJson(),
    Contact(
      id: 'omar',
      guest: true,
      name: 'Omar Farid',
      role: 'Freelance writer',
      company: 'Freelance',
      email: 'omar@farid.example',
      phone: '+971 4 555 0153',
      city: 'Dubai',
      utcOffsetMinutes: 240,
      colorValue: PersonColors.teal,
      invitedBy: 'aina',
      joined: DateTime(2026, 12, 1),
    ).toJson(),
  ]);

  var place = 0.0;
  Map<String, dynamic> group(String id, String name, List<String> members, DateTime created, {String note = ''}) =>
      ContactGroup(id: id, name: name, note: note, memberIds: members, order: place += 1, created: created).toJson();

  store.seed(ContactKinds.group, [
    group('g-launch', 'Launch', ['aina', 'daniel', 'mei', 'ravi', 'sofia', 'tomas'], DateTime(2026, 9, 1), note: 'Everyone on the team'),
    group('g-design', 'Design', ['mei', 'ravi'], DateTime(2025, 1, 6)),
    group('g-product', 'Product', ['aina'], DateTime(2024, 3, 4)),
    group('g-finance', 'Finance', ['daniel'], DateTime(2024, 6, 3)),
    group('g-admins', 'Admins', ['aina'], DateTime(2026, 9, 2), note: 'Can change team settings'),
    group('g-engineering', 'Engineering', ['ravi'], DateTime(2024, 8, 5)),
    group('g-marketing', 'Marketing', ['sofia'], DateTime(2024, 10, 7)),
    group('g-support', 'Support', ['tomas'], DateTime(2025, 2, 3)),
    group('g-brightside', 'Brightside launch', ['lena'], DateTime(2026, 11, 16)),
    group('g-copy', 'Launch copy', ['omar'], DateTime(2026, 12, 1)),
  ]);

  store.seed(ContactKinds.favourites, [
    {
      'id': store.me,
      'ids': ['mei'],
    },
  ]);
}

/// The devices on the design board, by person id.
Map<String, List<Device>> sampleDevices(DateTime now) {
  final hourAgo = now.subtract(const Duration(hours: 1));
  final fiveHoursAgo = now.subtract(const Duration(hours: 5));
  final yesterday = now.subtract(const Duration(days: 1));
  final lastWeek = now.subtract(const Duration(days: 5));
  return {
    'aina': [
      const Device(id: 'aina-mac', name: 'MacBook Pro', verified: true, thisDevice: true),
      Device(id: 'aina-phone', name: 'iPhone', kind: DeviceKind.phone, verified: true, lastSeen: hourAgo),
    ],
    'daniel': [Device(id: 'daniel-pc', name: 'ThinkPad X1', verified: true, active: true)],
    'mei': [
      Device(id: 'mei-mac', name: 'MacBook Air', verified: true, active: true),
      Device(id: 'mei-phone', name: 'iPhone', kind: DeviceKind.phone, added: yesterday),
    ],
    'ravi': [Device(id: 'ravi-pc', name: 'Framework Laptop', verified: true, active: true)],
    'sofia': [Device(id: 'sofia-mac', name: 'MacBook Air', verified: true, lastSeen: fiveHoursAgo)],
    'tomas': [
      Device(id: 'tomas-pc', name: 'Surface Laptop', verified: true, lastSeen: yesterday),
      Device(id: 'tomas-phone', name: 'Pixel phone', kind: DeviceKind.phone, added: lastWeek),
    ],
    'lena': [Device(id: 'lena-mac', name: 'MacBook Pro', verified: true, lastSeen: lastWeek)],
    'omar': [Device(id: 'omar-mac', name: 'MacBook Air', verified: true, active: true)],
  };
}
