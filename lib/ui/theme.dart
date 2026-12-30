import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../syntax.dart';

const graphPalette = <Color>[
  Color(0xFF4C8DFF), // blue
  Color(0xFF34C17B), // green
  Color(0xFFF2994A), // orange
  Color(0xFFB57CFF), // purple
  Color(0xFFEF5DA8), // pink
  Color(0xFF2EC4D6), // teal
  Color(0xFFE5C02E), // yellow
  Color(0xFFFF6B6B), // red
];

Color laneColor(int i) => graphPalette[i % graphPalette.length];

/// The color that all the others are derived from.
const seedColor = Color(0xFF4C8DFF);

ThemeData buildTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: seedColor, brightness: b);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    visualDensity: VisualDensity.compact,
    dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.5), space: 1, thickness: 1),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
    ),
  );
}

const monoStyle = TextStyle(fontFamily: 'monospace', fontFamilyFallback: ['DejaVu Sans Mono', 'Consolas', 'Menlo'], fontSize: 12.5, height: 1.35);

/// The colors of code in diffs: those of VS Code, made lighter or darker where needed to be readable on the background
/// of an added or removed line, and more so for the [changed] part in it, whose background is stronger
/// (test/syntax_test.dart checks the contrast). Plain text has the usual color.
Map<Syntax, Color> syntaxColors(Brightness b, {bool changed = false}) => switch ((b, changed)) {
  (Brightness.dark, false) => _dark,
  (Brightness.dark, true) => _darkChanged,
  (Brightness.light, false) => _light,
  (Brightness.light, true) => _lightChanged,
};

const _dark = <Syntax, Color>{
  Syntax.keyword: Color(0xFF569CD6),
  Syntax.control: Color(0xFFC586C0),
  Syntax.type: Color(0xFF4EC9B0),
  Syntax.function: Color(0xFFDCDCAA),
  Syntax.string: Color(0xFFCE9178),
  Syntax.escape: Color(0xFFD7BA7D),
  Syntax.number: Color(0xFFB5CEA8),
  Syntax.comment: Color(0xFF6FA059),
  Syntax.meta: Color(0xFFC586C0),
  Syntax.property: Color(0xFF9CDCFE),
};
const _darkChanged = <Syntax, Color>{
  Syntax.keyword: Color(0xFFA0C7E8),
  Syntax.control: Color(0xFFDCB6D9),
  Syntax.type: Color(0xFF6FD3BF),
  Syntax.function: Color(0xFFDCDCAA),
  Syntax.string: Color(0xFFE0BAAB),
  Syntax.escape: Color(0xFFDABF86),
  Syntax.number: Color(0xFFB5CEA8),
  Syntax.comment: Color(0xFFADCAA0),
  Syntax.meta: Color(0xFFDCB6D9),
  Syntax.property: Color(0xFF9CDCFE),
};
const _light = <Syntax, Color>{
  Syntax.keyword: Color(0xFF0000FF),
  Syntax.control: Color(0xFFAF00DB),
  Syntax.type: Color(0xFF23748C),
  Syntax.function: Color(0xFF795E26),
  Syntax.string: Color(0xFFA31515),
  Syntax.escape: Color(0xFFAF4F0A),
  Syntax.number: Color(0xFF087B50),
  Syntax.comment: Color(0xFF007E00),
  Syntax.meta: Color(0xFFAF00DB),
  Syntax.property: Color(0xFF001080),
};
const _lightChanged = <Syntax, Color>{
  Syntax.keyword: Color(0xFF0000FF),
  Syntax.control: Color(0xFF8B00AE),
  Syntax.type: Color(0xFF1B5A6D),
  Syntax.function: Color(0xFF665020),
  Syntax.string: Color(0xFFA31515),
  Syntax.escape: Color(0xFF873D07),
  Syntax.number: Color(0xFF065E3E),
  Syntax.comment: Color(0xFF006100),
  Syntax.meta: Color(0xFF8B00AE),
  Syntax.property: Color(0xFF001080),
};

class ChangeStyle {
  final String letter;
  final Color color;
  final String label;
  const ChangeStyle(this.letter, this.color, this.label);
}

ChangeStyle changeStyle(ChangeKind k) {
  switch (k) {
    case ChangeKind.added:
      return const ChangeStyle('A', Color(0xFF34C17B), 'Added');
    case ChangeKind.modified:
      return const ChangeStyle('M', Color(0xFFF2994A), 'Modified');
    case ChangeKind.deleted:
      return const ChangeStyle('D', Color(0xFFFF6B6B), 'Deleted');
    case ChangeKind.renamed:
      return const ChangeStyle('R', Color(0xFF4C8DFF), 'Renamed');
    case ChangeKind.copied:
      return const ChangeStyle('C', Color(0xFF4C8DFF), 'Copied');
    case ChangeKind.typeChanged:
      return const ChangeStyle('T', Color(0xFFB57CFF), 'Type changed');
    case ChangeKind.untracked:
      return const ChangeStyle('?', Color(0xFF2EC4D6), 'Untracked');
    case ChangeKind.conflicted:
      return const ChangeStyle('!', Color(0xFFFF3B3B), 'Conflicted');
    case ChangeKind.unknown:
      return const ChangeStyle('·', Colors.grey, 'Changed');
  }
}

String relativeTime(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inDays < 7) return '${d.inDays} d ago';
  if (d.inDays < 365) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${m[t.month - 1]} ${t.day}';
  }
  return absoluteTime(t).substring(0, 10);
}

String absoluteTime(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Stable avatar color from an email/name.
Color avatarColor(String key) {
  var h = 0;
  for (final c in key.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return graphPalette[h % graphPalette.length];
}
