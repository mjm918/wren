import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/pressable.dart';
import '../calendar/kit/bits.dart';
import '../calendar/kit/people.dart';
import 'models.dart';

/// The title of a task. It turns grey with a line through it when done.
class TaskTitle extends StatelessWidget {
  const TaskTitle(this.text, {super.key, required this.done, this.style, this.maxLines = 1});
  final String text;
  final bool done;
  final TextStyle? style;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    // AnimatedDefaultTextStyle replaces the style above it, so the font
    // family has to be carried over by hand.
    final base = DefaultTextStyle.of(context).style.merge(style ?? t.body.copyWith(height: 1.3));
    return AnimatedDefaultTextStyle(
      duration: const Duration(milliseconds: 250),
      style: base.copyWith(color: done ? t.t3 : base.color, decoration: done ? TextDecoration.lineThrough : TextDecoration.none, decorationColor: t.t3),
      child: Text(text, maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis),
    );
  }
}

/// One task in a list: tick box, title, a small line under it, and the face
/// of the person who does it.
class TaskRow extends StatelessWidget {
  const TaskRow({super.key, required this.task, required this.sub, required this.selected, required this.onTap, required this.onToggle, this.person, this.late = false});

  final Task task;
  final String sub;
  final bool selected;
  final bool late;
  final TeamPerson? person;
  final VoidCallback onTap, onToggle;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 10,
      selected: selected,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(color: selected ? t.f2 : (s.hovered ? t.f1 : Colors.transparent), borderRadius: BorderRadius.circular(10)),
        child: Row(
          children: [
            CheckCircle(on: task.done, onTap: onToggle, label: '${task.done ? 'Mark not done' : 'Mark done'}: ${task.title}'),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TaskTitle(task.title, done: task.done),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: late ? t.bad : t.t2),
                    ),
                ],
              ),
            ),
            if (task.flagged) ...[const SizedBox(width: 8), Icon(LucideIcons.flag, size: 13, color: t.warn)],
            if (person != null) ...[const SizedBox(width: 12), Face(person!)],
          ],
        ),
      ),
    );
  }
}
