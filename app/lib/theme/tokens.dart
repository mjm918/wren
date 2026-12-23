import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../platform/platform_info.dart' as os;

/// Design tokens. One look on every system: soft neutral window, glass
/// panels, system font, one blue. Values match the approved design canvas.
@immutable
class WrenTokens extends ThemeExtension<WrenTokens> {
  const WrenTokens({
    required this.dark,
    required this.accent,
    required this.tx,
    required this.t2,
    required this.t3,
    required this.accentText,
    required this.ok,
    required this.warn,
    required this.bad,
    required this.f1,
    required this.f2,
    required this.f3,
    required this.f4,
    required this.line,
    required this.line2,
    required this.window,
    required this.windowBase,
    required this.glass,
    required this.glassRim,
    required this.glassShadow,
    required this.card,
    required this.cardRim,
    required this.bubble,
    required this.segOn,
    required this.pop,
    required this.popRim,
    required this.popShadow,
    required this.scrim,
    required this.ring,
  });

  final bool dark;
  final Color accent;

  /// Text: main, second, third.
  final Color tx, t2, t3;

  /// Accent used for text and glyphs on the window (lighter in dark).
  final Color accentText;
  final Color ok, warn, bad;

  /// Fills, from soft to strong.
  final Color f1, f2, f3, f4;
  final Color line, line2;
  final List<Color> window;
  final Color windowBase;
  final Color glass, glassRim;
  final List<BoxShadow> glassShadow;
  final Color card, cardRim;
  final Color bubble;
  final Color segOn;
  final Color pop, popRim;
  final List<BoxShadow> popShadow;
  final Color scrim;
  final Color ring;

  static const defaultAccent = Color(0xFF0A6CF0);

  factory WrenTokens.dark([Color accent = defaultAccent]) => WrenTokens(
        dark: true,
        accent: accent,
        tx: const Color(0xFFF5F5F7),
        t2: const Color(0xFFA8A8AE),
        t3: const Color(0xFF8E8E93),
        accentText: Color.lerp(accent, Colors.white, .42)!,
        ok: const Color(0xFF30D158),
        warn: const Color(0xFFFFB340),
        bad: const Color(0xFFFF8A82),
        f1: const Color(0x0FFFFFFF),
        f2: const Color(0x1AFFFFFF),
        f3: const Color(0x26FFFFFF),
        f4: const Color(0x33FFFFFF),
        line: const Color(0x17FFFFFF),
        line2: const Color(0x29FFFFFF),
        window: const [Color(0xFF18181A), Color(0xFF212225), Color(0xFF2B2D32)],
        windowBase: const Color(0xFF222326),
        glass: const Color(0x0EFFFFFF),
        glassRim: const Color(0x24FFFFFF),
        glassShadow: const [
          BoxShadow(color: Color(0x47000000), blurRadius: 32, offset: Offset(0, 12)),
        ],
        card: const Color(0x0FFFFFFF),
        cardRim: const Color(0x1AFFFFFF),
        bubble: const Color(0xFF3A3A3D),
        segOn: const Color(0x33FFFFFF),
        pop: const Color(0xF22C2C2F),
        popRim: const Color(0x3DFFFFFF),
        popShadow: const [
          BoxShadow(color: Color(0x8C000000), blurRadius: 64, offset: Offset(0, 24)),
        ],
        scrim: const Color(0x6B000000),
        ring: const Color(0x806FB0FF),
      );

  factory WrenTokens.light([Color accent = defaultAccent]) => WrenTokens(
        dark: false,
        accent: accent,
        tx: const Color(0xFF1D1D1F),
        t2: const Color(0xFF5B5B60),
        t3: const Color(0xFF6E6E73),
        accentText: Color.lerp(accent, Colors.black, .2)!,
        ok: const Color(0xFF1E9E4A),
        warn: const Color(0xFFA86200),
        bad: const Color(0xFFB3261E),
        f1: const Color(0x0A000000),
        f2: const Color(0x11000000),
        f3: const Color(0x1A000000),
        f4: const Color(0x24000000),
        line: const Color(0x17000000),
        line2: const Color(0x26000000),
        window: const [Color(0xFFF7F7F9), Color(0xFFEFEFF2), Color(0xFFE5E6EB)],
        windowBase: const Color(0xFFF0F0F3),
        glass: const Color(0xA8FFFFFF),
        glassRim: const Color(0x1A000000),
        glassShadow: const [
          BoxShadow(color: Color(0x14000000), blurRadius: 28, offset: Offset(0, 10)),
        ],
        card: const Color(0xB8FFFFFF),
        cardRim: const Color(0x17000000),
        bubble: const Color(0xFFE6E6EA),
        segOn: Colors.white,
        pop: const Color(0xF5FAFAFC),
        popRim: const Color(0x33000000),
        popShadow: const [
          BoxShadow(color: Color(0x42000000), blurRadius: 64, offset: Offset(0, 24)),
        ],
        scrim: const Color(0x33000000),
        ring: const Color(0x660A6CF0),
      );

  static WrenTokens of(BuildContext context) => Theme.of(context).extension<WrenTokens>()!;

  // Text styles. 13 body, 11 caption, 15 bold title.
  TextStyle get body => TextStyle(fontSize: 13, height: 1.4, color: tx, fontWeight: FontWeight.w400, letterSpacing: sfTracking(13));
  TextStyle get bodyStrong => body.copyWith(fontWeight: FontWeight.w600);
  TextStyle get small => TextStyle(fontSize: 12, height: 1.35, color: t2, letterSpacing: sfTracking(12));
  TextStyle get caption => TextStyle(
        fontSize: 11,
        height: 1.35,
        color: t2,
        letterSpacing: sfTracking(11),
        fontFeatures: const [FontFeature.tabularFigures()],
      );
  TextStyle get captionStrong => caption.copyWith(fontWeight: FontWeight.w600);
  TextStyle get title => TextStyle(fontSize: 15, height: 1.25, color: tx, fontWeight: FontWeight.w700, letterSpacing: sfTracking(15));
  TextStyle get label => TextStyle(fontSize: 12, height: 1.2, color: tx, fontWeight: FontWeight.w500, letterSpacing: sfTracking(12));

  @override
  WrenTokens copyWith() => this;

  @override
  WrenTokens lerp(ThemeExtension<WrenTokens>? other, double t) => t < .5 || other is! WrenTokens ? this : other;
}

extension WrenContext on BuildContext {
  WrenTokens get wt => WrenTokens.of(this);
}

/// Motion. One smooth curve and one springy one, used everywhere.
/// Wren shows things at once, like a Mac app. Motion is kept for what has
/// just changed (a new message, a pane that opens) and it is short.
abstract final class WMotion {
  static const easeOut = Cubic(.22, 1, .36, 1);
  static const spring = Cubic(.34, 1.45, .64, 1);

  /// Hover and selection: no fade, the highlight is there at once.
  static const fast = Duration.zero;

  /// Something small that has just arrived.
  static const pop = Duration(milliseconds: 180);

  /// A pane, sheet or popover that opens.
  static const open = Duration(milliseconds: 140);
}

/// The Mac system font is drawn a little tighter or looser at each size.
/// macOS does this by itself for native apps; Flutter does not, so the same
/// numbers (from Apple's type guide) are set here.
double sfTracking(double size) {
  if (!Platform.isMacOS) return 0;
  if (size <= 11) return .06;
  if (size <= 12) return 0;
  if (size <= 13) return -.08;
  if (size <= 14) return -.15;
  if (size <= 15) return -.23;
  if (size <= 16) return -.31;
  if (size <= 17) return -.43;
  if (size <= 20) return -.45;
  return -.26;
}

String? systemFontFamily() => os.uiFontFamily;

ThemeData wrenTheme({required bool dark, Color accent = WrenTokens.defaultAccent}) {
  final t = dark ? WrenTokens.dark(accent) : WrenTokens.light(accent);
  final base = ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    fontFamily: systemFontFamily(),
    fontFamilyFallback: os.uiFontFallback,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    scaffoldBackgroundColor: t.windowBase,
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: accent,
      surface: t.windowBase,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: t.accentText,
      selectionColor: accent.withValues(alpha: .35),
    ),
    extensions: [t],
  );
  return base.copyWith(
    // Material adds its own wide letter spacing. Turn it off.
    textTheme: _noSpacing(base.textTheme.apply(bodyColor: t.tx, displayColor: t.tx)),
  );
}

TextTheme _noSpacing(TextTheme t) {
  TextStyle? f(TextStyle? s) => s?.copyWith(letterSpacing: 0);
  return TextTheme(
    displayLarge: f(t.displayLarge),
    displayMedium: f(t.displayMedium),
    displaySmall: f(t.displaySmall),
    headlineLarge: f(t.headlineLarge),
    headlineMedium: f(t.headlineMedium),
    headlineSmall: f(t.headlineSmall),
    titleLarge: f(t.titleLarge),
    titleMedium: f(t.titleMedium),
    titleSmall: f(t.titleSmall),
    bodyLarge: f(t.bodyLarge),
    bodyMedium: f(t.bodyMedium),
    bodySmall: f(t.bodySmall),
    labelLarge: f(t.labelLarge),
    labelMedium: f(t.labelMedium),
    labelSmall: f(t.labelSmall),
  );
}

/// What we call this device in the app: "this Mac", "this PC".
String get deviceWord => Platform.isMacOS ? 'Mac' : (Platform.isWindows ? 'PC' : 'computer');
