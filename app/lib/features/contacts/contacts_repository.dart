import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import 'contact_models.dart';
import 'people.dart';

/// Every read and write of Contacts goes through here, and from here to the
/// team's [RecordStore].
class ContactsRepository {
  ContactsRepository(this.store, {required this.now});

  final RecordStore store;

  /// The clock. Used for "joined" and for the place of a new group.
  final DateTime Function() now;

  static const _uuid = Uuid();

  /// The signed-in person's id.
  String get me => store.me;

  // Reading

  /// Every `contact` record: guests, and extras for team members.
  Stream<List<Contact>> watchContacts() => store.watch(ContactKinds.contact).map(_contacts);

  /// Every group, in list order.
  Stream<List<ContactGroup>> watchGroups() => store.watch(ContactKinds.group).map(_groups);

  /// The ids of the people the signed-in person starred.
  Stream<Set<String>> watchFavourites() => store.watch(ContactKinds.favourites).map(_mine);

  List<Contact> _contacts(List<Record> rs) => [for (final r in rs) Contact.fromJson({...r.data, 'id': r.id})];

  List<ContactGroup> _groups(List<Record> rs) {
    final list = [for (final r in rs) ContactGroup.fromJson({...r.data, 'id': r.id})];
    list.sort((a, b) {
      final byOrder = a.order.compareTo(b.order);
      return byOrder != 0 ? byOrder : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  Set<String> _mine(List<Record> rs) {
    for (final r in rs) {
      if (r.id == me) return {for (final v in (r.data['ids'] as List?) ?? const []) v as String};
    }
    return const {};
  }

  Future<Contact?> _contact(String id) async {
    for (final r in await store.list(ContactKinds.contact)) {
      if (r.id == id) return Contact.fromJson({...r.data, 'id': r.id});
    }
    return null;
  }

  Future<ContactGroup?> _group(String id) async {
    for (final r in await store.list(ContactKinds.group)) {
      if (r.id == id) return ContactGroup.fromJson({...r.data, 'id': r.id});
    }
    return null;
  }

  // Guests

  /// Adds a person from outside the team. The name must not be empty.
  Future<Contact> addGuest({
    required String name,
    String role = '',
    String company = '',
    String email = '',
    String phone = '',
    String city = '',
    int? utcOffsetMinutes,
    String notes = '',
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError.value(name, 'name', 'A contact needs a name');
    final id = _uuid.v4();
    final c = Contact(
      id: id,
      guest: true,
      name: n,
      role: role.trim(),
      company: company.trim(),
      email: email.trim(),
      phone: phone.trim(),
      city: city.trim(),
      utcOffsetMinutes: utcOffsetMinutes,
      colorValue: PersonColors.forId(id),
      invitedBy: me,
      joined: now(),
      notes: notes.trim(),
    );
    await store.put(ContactKinds.contact, id, c.toJson());
    return c;
  }

  /// Saves a changed guest. The name must not be empty.
  Future<void> saveGuest(Contact c) async {
    if (!c.guest) throw ArgumentError('Only guests are kept whole. Use saveExtras for a team member.');
    final n = c.name.trim();
    if (n.isEmpty) throw ArgumentError.value(c.name, 'name', 'A contact needs a name');
    await store.put(ContactKinds.contact, c.id, c.copyWith(name: n).toJson());
  }

  /// Saves what the team keeps about a team member: notes and another phone
  /// number. With both empty the record is removed.
  Future<void> saveExtras(String personId, {String phone = '', String notes = ''}) async {
    final old = await _contact(personId);
    if (old != null && old.guest) throw ArgumentError('$personId is a guest. Use saveGuest.');
    final c = Contact(id: personId, phone: phone.trim(), notes: notes.trim());
    if (c.hasNoExtras) {
      await store.remove(ContactKinds.contact, personId);
    } else {
      await store.put(ContactKinds.contact, personId, c.toJson());
    }
  }

  /// Deletes a guest for everyone, and takes them out of every group.
  Future<void> removeGuest(String id) async {
    final c = await _contact(id);
    if (c == null || !c.guest) return;
    await store.remove(ContactKinds.contact, id);
    for (final r in await store.list(ContactKinds.group)) {
      final g = ContactGroup.fromJson({...r.data, 'id': r.id});
      if (g.has(id)) {
        await store.put(ContactKinds.group, g.id, g.copyWith(memberIds: [...g.memberIds.where((m) => m != id)]).toJson());
      }
    }
    await setFavourite(id, false);
  }

  // Favourites

  /// Stars or unstars a person, for the signed-in person only.
  Future<void> setFavourite(String personId, bool on) async {
    final ids = _mine(await store.list(ContactKinds.favourites)).toList();
    if (ids.contains(personId) == on) return;
    on ? ids.add(personId) : ids.remove(personId);
    await store.put(ContactKinds.favourites, me, {'ids': ids});
  }

  // Groups

  /// Makes a group at the end of the list. The name must not be empty.
  Future<ContactGroup> addGroup(String name, {String note = '', List<String> memberIds = const []}) async {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError.value(name, 'name', 'A group needs a name');
    final at = now();
    final g = ContactGroup(
      id: _uuid.v4(),
      name: n,
      note: note.trim(),
      memberIds: memberIds.toSet().toList(),
      order: at.millisecondsSinceEpoch.toDouble(),
      created: at,
    );
    await store.put(ContactKinds.group, g.id, g.toJson());
    return g;
  }

  /// Changes a group's name and its short line. An empty name is ignored.
  Future<void> updateGroup(String id, {String? name, String? note}) async {
    final g = await _group(id);
    if (g == null) return;
    final n = name?.trim();
    final next = g.copyWith(name: (n == null || n.isEmpty) ? null : n, note: note?.trim());
    if (next.name == g.name && next.note == g.note) return;
    await store.put(ContactKinds.group, id, next.toJson());
  }

  /// Deletes a group. The people in it stay.
  Future<void> removeGroup(String id) => store.remove(ContactKinds.group, id);

  Future<void> addMember(String groupId, String personId) async {
    final g = await _group(groupId);
    if (g == null || g.has(personId)) return;
    await store.put(ContactKinds.group, groupId, g.copyWith(memberIds: [...g.memberIds, personId]).toJson());
  }

  Future<void> removeMember(String groupId, String personId) async {
    final g = await _group(groupId);
    if (g == null || !g.has(personId)) return;
    await store.put(ContactKinds.group, groupId, g.copyWith(memberIds: [...g.memberIds.where((m) => m != personId)]).toJson());
  }

  /// Adds or removes, whichever changes something.
  Future<void> setMember(String groupId, String personId, bool inGroup) =>
      inGroup ? addMember(groupId, personId) : removeMember(groupId, personId);
}
