import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import 'ai_service.dart';

/// The text of an AI answer, drawn: plain lines, and lists of points as a
/// card with numbers. With [live] a caret blinks at the end, because more
/// text is still coming in.
class AnswerBlocks extends StatelessWidget {
  const AnswerBlocks({super.key, required this.blocks, this.live = false});
  final List<AnswerBlock> blocks;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, b) in blocks.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
            child: switch (b) {
              AnswerText(:final text) => Text.rich(
                  TextSpan(
                    style: t.body.copyWith(height: 1.4),
                    children: [
                      TextSpan(text: text),
                      if (live && i == blocks.length - 1) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                    ],
                  ),
                ),
              AnswerPoints(points: final ps) => WCard(
                  child: Column(
                    children: [
                      for (final (n, p) in ps.indexed) ...[
                        if (n > 0) const Hairline(indent: 30),
                        _Point(n: n + 1, text: p.text, source: p.source, caret: live && i == blocks.length - 1 && n == ps.length - 1),
                      ],
                    ],
                  ),
                ),
            },
          ),
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.n, required this.text, this.source, this.caret = false});
  final int n;
  final String text;
  final String? source;
  final bool caret;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Text('$n', style: t.captionStrong)),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: t.body,
                children: [
                  TextSpan(text: source == null ? text : '$text '),
                  if (source != null) TextSpan(text: source, style: TextStyle(color: t.accentText)),
                  if (caret) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
