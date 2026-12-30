import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// A named set of repositories that open together as a group of tabs.
///
/// [paths] is what the collection holds. A tab closed on its own stays in it, so opening the
/// collection again brings the tab back.
class RepoCollection {
  final String id;
  String name;

  /// Index into [collectionColors].
  int color;
  final List<String> paths;

  RepoCollection({required this.id, required this.name, this.color = 0, List<String>? paths}) : paths = paths ?? [];

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color, 'paths': paths};

  factory RepoCollection.fromJson(Map<String, dynamic> j) => RepoCollection(
    id: j['id'] as String,
    name: j['name'] as String,
    color: (j['color'] as num?)?.toInt() ?? 0,
    paths: [for (final p in (j['paths'] as List? ?? const [])) p as String],
  );

  /// Reads the saved list; anything unreadable gives an empty list rather than an error.
  static List<RepoCollection> decode(String? s) {
    if (s == null || s.isEmpty) return [];
    try {
      return [for (final j in jsonDecode(s) as List) RepoCollection.fromJson(j as Map<String, dynamic>)];
    } catch (_) {
      return [];
    }
  }

  static String encode(List<RepoCollection> list) => jsonEncode([for (final c in list) c.toJson()]);
}

/// The colors a collection can take, with the names shown in its Change color menu.
const collectionColors = <(String, MaterialColor)>[
  ('Blue', Colors.blue),
  ('Teal', Colors.teal),
  ('Green', Colors.green),
  ('Amber', Colors.amber),
  ('Orange', Colors.deepOrange),
  ('Red', Colors.red),
  ('Pink', Colors.pink),
  ('Purple', Colors.deepPurple),
];

/// Text, icon and underline color for a collection.
Color collectionInk(int color, Brightness b) {
  final c = collectionColors[color % collectionColors.length].$2;
  return b == Brightness.dark ? c.shade300 : c.shade800;
}

/// Background of a collection's chip.
Color collectionFill(int color, Brightness b) => collectionColors[color % collectionColors.length].$2.withValues(alpha: b == Brightness.dark ? 0.22 : 0.16);

/// How the tab bar lays out tabs, given each open tab's group (null = not in a group).
///
/// A tab outside a group keeps its place. A group appears where its first tab is, followed by
/// all of its tabs, so a group's tabs always sit together. Each run is (group, tab indexes); a run
/// with no group holds one tab.
List<(String?, List<int>)> tabBarRuns(List<String?> groupOfTab) {
  final runs = <(String?, List<int>)>[];
  final byGroup = <String, List<int>>{};
  for (var i = 0; i < groupOfTab.length; i++) {
    final g = groupOfTab[i];
    if (g == null) {
      runs.add((null, [i]));
      continue;
    }
    final run = byGroup[g];
    if (run != null) {
      run.add(i);
    } else {
      final tabs = [i];
      byGroup[g] = tabs;
      runs.add((g, tabs));
    }
  }
  return runs;
}
