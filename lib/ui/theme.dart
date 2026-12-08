import 'package:flutter/material.dart';

import '../git/models.dart';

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

ThemeData buildTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF4C8DFF), brightness: b);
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
