import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Colours for people. Picked by a stable hash of the person's id, so the
/// same person has the same colour on every device.
const avatarColors = <Color>[
  Color(0xFFD9603F),
  Color(0xFF2A9A62),
  Color(0xFF7D63D6),
  Color(0xFF2F74E6),
  Color(0xFFCF4A87),
  Color(0xFFB9841A),
  Color(0xFF1F97A8),
];

const avatarNeutral = Color(0xFF7C7C82);

Color avatarColorFor(String id) {
  var h = 0;
  for (final c in id.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return avatarColors[h % avatarColors.length];
}

String initialsOf(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first.characters.take(2).toString().toUpperCase();
  return (parts.first.characters.first + parts.last.characters.first).toUpperCase();
}

/// Round face with initials on a soft top-to-bottom gradient.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.name, this.color, this.size = 28, this.ai = false, this.online});

  final String name;
  final Color? color;
  final double size;
  final bool ai;
  final bool? online;

  @override
  Widget build(BuildContext context) {
    final c = ai ? const Color(0xFF2E2E33) : (color ?? avatarColorFor(name));
    final top = ai ? const Color(0xFF55555C) : Color.lerp(c, Colors.white, .26)!;
    final face = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, c]),
        border: Border.all(color: const Color(0x24000000), width: .5),
      ),
      child: ai
          ? Icon(LucideIcons.sparkle, size: size * .45, color: Colors.white)
          : Text(
              initialsOf(name),
              style: TextStyle(fontSize: size * .36, height: 1, fontWeight: FontWeight.w600, color: Colors.white, letterSpacing: 0),
            ),
    );
    if (online != true) return face;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        face,
        Positioned(
          right: -1,
          bottom: -1,
          child: Container(
            width: size * .3,
            height: size * .3,
            decoration: BoxDecoration(
              color: const Color(0xFF30D158),
              shape: BoxShape.circle,
              border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}
