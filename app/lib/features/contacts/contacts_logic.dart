import 'contact_models.dart';
import 'people.dart';

int _byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// Puts the server's people and the team's own records together.
///
/// Team members come first, by name. A `contact` record with the same id adds
/// notes and can swap the phone number. Guest records become people of their
/// own, by name, after the team.
List<PersonEntry> mergePeople({
  required List<Person> team,
  required List<Contact> contacts,
  Set<String> favourites = const {},
  Map<String, List<Device>> devices = const {},
  String? me,
}) {
  final records = {for (final c in contacts) c.id: c};
  final teamIds = {for (final p in team) p.id};

  final members = [...team]..sort((a, b) => _byName(a.name, b.name));
  final guests = [
    for (final c in contacts)
      if (c.guest && !teamIds.contains(c.id)) c,
  ]..sort((a, b) => _byName(a.name, b.name));

  return [
    for (final p in members)
      PersonEntry(
        person: _withExtras(p, records[p.id]),
        contact: records[p.id],
        isMe: p.id == me,
        favourite: favourites.contains(p.id),
        devices: devices[p.id] ?? const [],
      ),
    for (final c in guests)
      PersonEntry(
        person: Person(
          id: c.id,
          name: c.name,
          role: c.role,
          colorValue: c.colorValue ?? PersonColors.forId(c.id),
          city: c.city,
          utcOffsetMinutes: c.utcOffsetMinutes,
          email: c.email,
          phone: c.phone,
          managerId: c.invitedBy,
          joined: c.joined,
          access: Access.guest,
        ),
        contact: c,
        isMe: c.id == me,
        favourite: favourites.contains(c.id),
        devices: devices[c.id] ?? const [],
      ),
  ];
}

Person _withExtras(Person p, Contact? c) {
  final phone = c?.phone.trim() ?? '';
  return phone.isEmpty ? p : p.copyWith(phone: phone);
}

List<String> _words(String query) => query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

/// True when every word of [query] is somewhere on the person's card.
bool personMatches(PersonEntry e, String query) {
  final words = _words(query);
  if (words.isEmpty) return true;
  final p = e.person;
  final text = [p.name, p.role, e.teamLine, p.email, p.phone, p.city, e.notes].join('\n').toLowerCase();
  return words.every(text.contains);
}

List<PersonEntry> searchPeople(List<PersonEntry> people, String query) => [
      for (final e in people)
        if (personMatches(e, query)) e,
    ];

/// The people of a group that are still known, in the order they were added.
List<PersonEntry> membersOf(ContactGroup g, Map<String, PersonEntry> byId) => [
      for (final id in g.memberIds)
        if (byId[id] != null) byId[id]!,
    ];

/// The short line under a group's name: its note, or the first names.
String groupLine(ContactGroup g, Map<String, PersonEntry> byId) {
  if (g.note.trim().isNotEmpty) return g.note.trim();
  final names = [for (final e in membersOf(g, byId)) e.person.firstName];
  if (names.isEmpty) return 'No one yet';
  if (names.length <= 3) return names.join(', ');
  return '${names.take(3).join(', ')} and ${names.length - 3} more';
}

/// Groups whose name, note or people match every word of [query].
List<ContactGroup> searchGroups(List<ContactGroup> groups, String query, Map<String, PersonEntry> byId) {
  final words = _words(query);
  if (words.isEmpty) return groups;
  return [
    for (final g in groups)
      if (words.every([g.name, g.note, for (final e in membersOf(g, byId)) e.name].join('\n').toLowerCase().contains)) g,
  ];
}

/// The groups a person is in, oldest first.
List<ContactGroup> groupsOf(String personId, List<ContactGroup> groups) {
  final mine = [
    for (final g in groups)
      if (g.has(personId)) g,
  ];
  final far = DateTime(9999);
  mine.sort((a, b) => (a.created ?? far).compareTo(b.created ?? far));
  return mine;
}

/// True when another group already has this name.
bool groupNameTaken(List<ContactGroup> groups, String name, {String? exceptId}) {
  final n = name.trim().toLowerCase();
  return groups.any((g) => g.id != exceptId && g.name.trim().toLowerCase() == n);
}

/// The person the page opens on: the picked one, else the first favourite,
/// else the first person.
PersonEntry? currentPerson(List<PersonEntry> people, String? pickedId) {
  if (people.isEmpty) return null;
  for (final e in people) {
    if (e.id == pickedId) return e;
  }
  for (final e in people) {
    if (e.favourite) return e;
  }
  return people.first;
}

/// "1 person", "6 people".
String peopleCount(int n) => n == 1 ? '1 person' : '$n people';

/// "Designer · 11:42 in Tokyo".
String roleAndTime(Person p, DateTime now) {
  final time = p.localTime(now);
  final place = p.city.trim();
  return [
    if (p.role.trim().isNotEmpty) p.role.trim(),
    if (time != null && place.isNotEmpty) '$time in $place' else if (time != null) '$time their time' else if (place.isNotEmpty) place,
  ].join(' · ');
}
