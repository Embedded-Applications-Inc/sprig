import 'package:flutter/painting.dart';

/// The colours and emphasis that ANSI SGR codes ("\x1B[31m") have set.
///
/// A colour is a palette index (0–255) or, for 24-bit colour, `0xFFRRGGBB`.
class AnsiStyle {
  final int? fg, bg;
  final bool bold, faint, italic, underline;
  const AnsiStyle({this.fg, this.bg, this.bold = false, this.faint = false, this.italic = false, this.underline = false});

  static const plain = AnsiStyle();

  AnsiStyle _with({int? Function()? fg, int? Function()? bg, bool? bold, bool? faint, bool? italic, bool? underline}) => AnsiStyle(
    fg: fg == null ? this.fg : fg(),
    bg: bg == null ? this.bg : bg(),
    bold: bold ?? this.bold,
    faint: faint ?? this.faint,
    italic: italic ?? this.italic,
    underline: underline ?? this.underline,
  );
}

/// A run of text in one style.
class AnsiSpan {
  final String text;
  final AnsiStyle style;
  const AnsiSpan(this.text, this.style);
}

final _sgr = RegExp(r'\x1B\[([0-9;:]*)m');

/// Splits [line] into runs by the SGR codes in it, starting in [start].
///
/// Returns the runs and the style in force at the end of the line, which the
/// next line starts in. Other escape sequences are expected to be gone already.
(List<AnsiSpan>, AnsiStyle) parseAnsi(String line, [AnsiStyle start = AnsiStyle.plain]) {
  final spans = <AnsiSpan>[];
  var style = start;
  var at = 0;
  for (final m in _sgr.allMatches(line)) {
    if (m.start > at) spans.add(AnsiSpan(line.substring(at, m.start), style));
    final params = m.group(1)!;
    style = _apply(style, params.isEmpty ? const [0] : [for (final s in params.split(RegExp('[;:]'))) int.tryParse(s) ?? 0]);
    at = m.end;
  }
  if (at < line.length) spans.add(AnsiSpan(line.substring(at), style));
  return (spans, style);
}

AnsiStyle _apply(AnsiStyle s, List<int> codes) {
  for (var i = 0; i < codes.length; i++) {
    final c = codes[i];
    if (c == 38 || c == 48) {
      // 38;5;n picks from the 256-colour palette, 38;2;r;g;b gives the colour itself.
      int? colour;
      if (i + 2 < codes.length && codes[i + 1] == 5) {
        colour = codes[i + 2].clamp(0, 255);
        i += 2;
      } else if (i + 4 < codes.length && codes[i + 1] == 2) {
        colour = 0xFF000000 | (codes[i + 2] & 0xFF) << 16 | (codes[i + 3] & 0xFF) << 8 | (codes[i + 4] & 0xFF);
        i += 4;
      }
      if (colour != null) s = c == 38 ? s._with(fg: () => colour) : s._with(bg: () => colour);
      continue;
    }
    s = switch (c) {
      0 => AnsiStyle.plain,
      1 => s._with(bold: true),
      2 => s._with(faint: true),
      3 => s._with(italic: true),
      4 => s._with(underline: true),
      22 => s._with(bold: false, faint: false),
      23 => s._with(italic: false),
      24 => s._with(underline: false),
      >= 30 && <= 37 => s._with(fg: () => c - 30),
      39 => s._with(fg: () => null),
      >= 40 && <= 47 => s._with(bg: () => c - 40),
      49 => s._with(bg: () => null),
      >= 90 && <= 97 => s._with(fg: () => c - 90 + 8),
      >= 100 && <= 107 => s._with(bg: () => c - 100 + 8),
      _ => s,
    };
  }
  return s;
}

// The 16 basic colours, picked to read on the console's light or dark background.
const _darkBasic = [
  0xFF5C5C5C, 0xFFF14C4C, 0xFF23D18B, 0xFFE5C24A, 0xFF4E9BF0, 0xFFD670D6, 0xFF29B8DB, 0xFFD4D4D4, //
  0xFF8A8A8A, 0xFFFF6B6B, 0xFF4FE3A3, 0xFFF5DB6E, 0xFF7AB6FF, 0xFFE89BE8, 0xFF5FD7F0, 0xFFFFFFFF,
];
const _lightBasic = [
  0xFF000000, 0xFFC4281E, 0xFF14833B, 0xFF8F6A00, 0xFF0451A5, 0xFFA626A4, 0xFF0B7C8C, 0xFF555555, //
  0xFF666666, 0xFFE03A30, 0xFF1A9E4A, 0xFFA87D00, 0xFF1A6FD6, 0xFFBC3FBC, 0xFF0F96A8, 0xFF333333,
];

/// The colour for palette index or 24-bit colour [c].
Color ansiColor(int c, {required bool dark}) {
  if (c > 255) return Color(c);
  if (c < 16) return Color((dark ? _darkBasic : _lightBasic)[c]);
  if (c >= 232) {
    final v = 8 + (c - 232) * 10;
    return Color.fromARGB(255, v, v, v);
  }
  // 16–231: a 6×6×6 colour cube.
  final i = c - 16;
  int level(int n) => n == 0 ? 0 : 55 + n * 40;
  return Color.fromARGB(255, level(i ~/ 36), level(i ~/ 6 % 6), level(i % 6));
}

/// [spans] as one [TextSpan] in [base], coloured for a [dark] or light background.
TextSpan ansiTextSpan(List<AnsiSpan> spans, TextStyle base, {required bool dark}) => TextSpan(
  style: base,
  children: [
    for (final s in spans)
      TextSpan(
        text: s.text,
        style: s.style == AnsiStyle.plain
            ? null
            : TextStyle(
                color: s.style.fg == null ? null : ansiColor(s.style.fg!, dark: dark).withValues(alpha: s.style.faint ? 0.6 : 1),
                backgroundColor: s.style.bg == null ? null : ansiColor(s.style.bg!, dark: dark),
                fontWeight: s.style.bold ? FontWeight.bold : null,
                fontStyle: s.style.italic ? FontStyle.italic : null,
                decoration: s.style.underline ? TextDecoration.underline : null,
              ),
      ),
  ],
);
