import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/avatar.dart';

/// A person on the team, as Tasks and Calendar need them: an id, a name and
/// the avatar colour.
@immutable
class TeamPerson {
  const TeamPerson({required this.id, required this.name, required this.color});

  final String id;
  final String name;
  final Color color;

  String get firstName => name.trim().split(RegExp(r'\s+')).first;
}

/// The people on the design board.
const demoPeople = <TeamPerson>[
  TeamPerson(id: 'aina', name: 'Aina Rahman', color: Color(0xFF2F74E6)),
  TeamPerson(id: 'mei', name: 'Mei Tanaka', color: Color(0xFFD9603F)),
  TeamPerson(id: 'daniel', name: 'Daniel Okafor', color: Color(0xFF2A9A62)),
  TeamPerson(id: 'ravi', name: 'Ravi Menon', color: Color(0xFFB9841A)),
  TeamPerson(id: 'sofia', name: 'Sofia Marin', color: Color(0xFFCF4A87)),
  TeamPerson(id: 'tomas', name: 'Tomas Berg', color: Color(0xFF7D63D6)),
];

/// The team. Tasks and Calendar read people from here. The app can point
/// this at the real team list; the default is the sample team.
final teamPeopleProvider = Provider<List<TeamPerson>>((ref) => demoPeople);

extension TeamLookup on List<TeamPerson> {
  /// The person with this id. An id nobody on the team has still gets a
  /// face, so a task from someone who left does not break the screen.
  TeamPerson person(String id) {
    for (final p in this) {
      if (p.id == id) return p;
    }
    return TeamPerson(id: id, name: id, color: avatarNeutral);
  }

  TeamPerson? maybe(String? id) => id == null ? null : person(id);
}

/// A person's round face.
class Face extends StatelessWidget {
  const Face(this.person, {super.key, this.size = 24});
  final TeamPerson person;
  final double size;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: person.name,
        waitDuration: const Duration(milliseconds: 600),
        child: Avatar(name: person.name, color: person.color, size: size),
      );
}

/// Faces that sit a little over each other, with "+2" for the rest.
class FaceStack extends StatelessWidget {
  const FaceStack({super.key, required this.people, this.max = 4, this.size = 24});
  final List<TeamPerson> people;
  final int max;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final shown = people.take(max).toList();
    final rest = people.length - shown.length;
    Widget ring(Widget child) => Align(
          widthFactor: (size - 3) / (size + 4),
          child: Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(color: t.windowBase, shape: BoxShape.circle),
            child: child,
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final p in shown) ring(Face(p, size: size)),
          if (rest > 0)
            ring(
              Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color.lerp(avatarNeutral, Colors.white, .26)!, avatarNeutral],
                  ),
                ),
                child: Text('+$rest', style: TextStyle(fontSize: size * .36, height: 1, fontWeight: FontWeight.w600, color: Colors.white)),
              ),
            ),
        ],
      ),
    );
  }
}
