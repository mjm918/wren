import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import 'board_layout.dart';
import 'board_models.dart';

/// The real colours of a board, for light and dark.
class BoardLook {
  const BoardLook(this.t);
  final WrenTokens t;

  static const _strong = [Color(0xFFC2931A), Color(0xFFD9693F), Color(0xFF2F9A5E), Color(0xFF2F74E6), Color(0xFF7D63D6), Color(0xFF7C7C82)];
  static const _noteLight = [Color(0xFFFFE68F), Color(0xFFFFCFB3), Color(0xFFC3EBC8), Color(0xFFC2DDFC), Color(0xFFDCD0FA), Color(0xFFE3E3E8)];
  static const _noteDark = [Color(0xFFE9D27E), Color(0xFFE8B596), Color(0xFFA5D3AC), Color(0xFFA3C5EC), Color(0xFFC3B4EA), Color(0xFFC6C6CD)];

  Color get ground => t.dark ? const Color(0xFF1E1F22) : const Color(0xFFF6F6F8);
  Color get dot => t.dark ? const Color(0x24FFFFFF) : const Color(0x24000000);

  /// Lines, pen, main topics' marks.
  Color line(int? c) => c == null ? (t.dark ? const Color(0xFF8E8E93) : const Color(0xFF8A8A90)) : (t.dark ? Color.lerp(_strong[c], Colors.white, .24)! : _strong[c]);

  /// A solid button or topic with white words on it.
  Color solid(int? c) => c == null ? t.accent : _strong[c];

  /// A soft solid fill behind normal words.
  Color soft(int? c) => Color.lerp(ground, _strong[c ?? BoardColor.grey], t.dark ? .36 : .2)!;

  Color note(int? c) => (t.dark ? _noteDark : _noteLight)[c ?? BoardColor.yellow];

  /// Words on a note: always dark, the notes are light in both looks.
  static const noteInk = Color(0xFF26262A);
}

/// Sizes and letters of each thing. The same numbers are used to measure
/// words, to show them and to write in them, so nothing jumps.
class BoardMeasure {
  BoardMeasure(this.base);

  /// The app's own font.
  final TextStyle base;
  final _sizes = <(String, double, FontWeight, double), Size>{};

  static const noteSize = Size(168, 132), shapeSize = Size(168, 96);
  static const topicWidth = 260.0, textWidth = 420.0;

  TextStyle _style(double size, FontWeight weight, [double height = 1.3]) =>
      base.copyWith(fontSize: size, fontWeight: weight, height: height, letterSpacing: sfTracking(size), decoration: TextDecoration.none);

  TextStyle style(BoardItem i, int depth) => switch (i.type) {
    BoardItemType.topic => switch (depth) {
      0 => _style(17, FontWeight.w700),
      1 => _style(14, FontWeight.w600),
      _ => _style(13, FontWeight.w500),
    },
    BoardItemType.note => _style(14, FontWeight.w500, 1.35),
    BoardItemType.text => _style(16, FontWeight.w500, 1.35),
    _ => _style(14, FontWeight.w500),
  };

  EdgeInsets padding(BoardItem i, int depth) => switch (i.type) {
    BoardItemType.topic => switch (depth) {
      0 => const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
      1 => const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      _ => const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    },
    BoardItemType.note => const EdgeInsets.all(14),
    BoardItemType.text => const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    // The words of a circle stay inside its round edge.
    BoardItemType.ellipse => EdgeInsets.symmetric(horizontal: i.w * .15 + 4, vertical: i.h * .12 + 2),
    _ => const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  };

  /// Faint words in a thing that is still empty.
  static String hint(BoardItem i, int depth) => switch (i.type) {
    BoardItemType.topic => depth == 0 ? 'Main idea' : (depth == 1 ? 'Branch' : 'Idea'),
    BoardItemType.note => 'Write a note',
    BoardItemType.text => 'Write here',
    _ => '',
  };

  Size words(String text, TextStyle style, double maxWidth) {
    if (_sizes.length > 3000) _sizes.clear();
    return _sizes[(text, style.fontSize!, style.fontWeight!, maxWidth)] ??= () {
      final p = TextPainter(text: TextSpan(text: text.isEmpty ? ' ' : text, style: style), textDirection: TextDirection.ltr)..layout(maxWidth: maxWidth);
      final size = Size(p.width.ceilToDouble() + 1, p.height.ceilToDouble());
      p.dispose();
      return size;
    }();
  }

  Size sizeOf(BoardItem i, int depth) {
    final pad = padding(i, depth), style = this.style(i, depth);
    final text = i.text.isEmpty ? hint(i, depth) : i.text;
    if (i.type == BoardItemType.topic || (i.type == BoardItemType.text && i.w == 0)) {
      return pad.inflateSize(words(text, style, i.type == BoardItemType.topic ? topicWidth : textWidth));
    }
    final w = i.w < 24 ? 24.0 : i.w;
    final tall = pad.vertical + words(text, style, (w - pad.horizontal).clamp(10, double.infinity)).height;
    return Size(w, i.type == BoardItemType.text ? tall : (tall > i.h && i.text.isNotEmpty ? tall : i.h));
  }

  BoardSizeOf get asSizeOf => sizeOf;
}
