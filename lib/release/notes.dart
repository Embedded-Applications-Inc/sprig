/// Release notes from commit messages, plus version-number helpers.
library;

/// A commit in the release, parsed as a conventional commit where it is one
/// ("feat(tabs): pin a tab" → type feat, scope tabs, summary "pin a tab").
class ReleaseCommit {
  final String hash;
  final String subject;
  final String body;
  final String author;

  ReleaseCommit({required this.hash, required this.subject, this.body = '', this.author = ''});

  static final _conventional = RegExp(r'^(\w+)(?:\(([^)]*)\))?(!)?:\s*(.+)$');

  late final RegExpMatch? _m = _conventional.firstMatch(subject);

  /// Lower-case type ("feat", "fix", …), or null for a free-form subject.
  String? get type => _m?.group(1)?.toLowerCase();
  String? get scope => _m?.group(2);
  bool get breaking => _m?.group(3) != null || body.contains('BREAKING CHANGE');

  /// The subject without its "type(scope):" prefix, first letter capitalised.
  String get summary {
    final s = (_m?.group(4) ?? subject).trim();
    return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
  }

  /// Version bumps, CI and test changes don't interest people installing the
  /// release, so they start unticked.
  bool get userFacing {
    if (RegExp(r'^chore\(release\)', caseSensitive: false).hasMatch(subject)) return false;
    return !const {'chore', 'ci', 'test', 'tests', 'style'}.contains(type);
  }

  String get shortHash => hash.length > 7 ? hash.substring(0, 7) : hash;
}

/// Section headings for commit types, in the order they appear.
const noteSections = [
  ('New', {'feat'}),
  ('Fixes', {'fix'}),
  ('Improvements', {'perf', 'refactor'}),
  ('Documentation', {'docs'}),
  ('Build', {'build', 'chore', 'ci'}),
];

/// Release notes in Markdown, grouped by commit type with no AI involved.
String groupedNotes(String title, List<ReleaseCommit> commits, {String? date}) {
  final b = StringBuffer('# $title\n');
  if (date != null) b.write('\n$date\n');
  final breaking = commits.where((c) => c.breaking).toList();
  if (breaking.isNotEmpty) {
    b.write('\n## Breaking changes\n\n');
    for (final c in breaking) {
      b.write('- ${c.summary}\n');
    }
  }
  final used = <ReleaseCommit>{...breaking};
  for (final (heading, types) in noteSections) {
    final items = commits.where((c) => !used.contains(c) && types.contains(c.type)).toList();
    if (items.isEmpty) continue;
    used.addAll(items);
    b.write('\n## $heading\n\n');
    for (final c in items) {
      b.write('- ${c.summary}\n');
    }
  }
  final rest = commits.where((c) => !used.contains(c)).toList();
  if (rest.isNotEmpty) {
    b.write('\n## ${used.isEmpty ? 'Changes' : 'Other changes'}\n\n');
    for (final c in rest) {
      b.write('- ${c.summary}\n');
    }
  }
  return b.toString();
}

/// The instructions given to an AI that drafts the notes.
String notesSystemPrompt(List<String> notesInstructions) {
  final extra = notesInstructions.where((s) => s.trim().isNotEmpty).map((s) => '- ${s.trim()}').join('\n');
  return 'You write release notes for a software release from its git commits.\n'
      'Write Markdown: a "# <title>" heading, then short sections such as "## New", "## Fixes" and "## Improvements", '
      'each a bulleted list. Leave out sections with nothing in them.\n'
      'Describe what changed for the people who use the software, in plain words. Merge commits that are about the '
      'same change, and leave out changes nobody using the software would notice.\n'
      'Answer with the release notes only, with no introduction and no closing remarks.'
      '${extra.isEmpty ? '' : '\n\nThe project asks for this as well:\n$extra'}';
}

/// The request given to an AI that drafts the notes.
String notesPrompt({required String title, required String date, required List<ReleaseCommit> commits}) {
  final b = StringBuffer('Title: $title\nDate: $date\n\nCommits in this release, oldest first:\n');
  for (final c in commits) {
    b.write('\n- ${c.shortHash} ${c.subject}\n');
    final body = c.body.trim();
    if (body.isNotEmpty) b.write('  ${body.replaceAll('\n', '\n  ')}\n');
  }
  return b.toString();
}

/// A release version: prefix plus major.minor.patch, "v0.2.2".
class Version {
  final String prefix;
  final int major, minor, patch;
  const Version(this.prefix, this.major, this.minor, this.patch);

  static final _re = RegExp(r'^(\D*)(\d+)\.(\d+)\.(\d+)$');

  /// Parses "v1.2.3"; null when [tag] isn't of that form.
  static Version? parse(String tag) {
    final m = _re.firstMatch(tag.trim());
    if (m == null) return null;
    return Version(m.group(1)!, int.parse(m.group(2)!), int.parse(m.group(3)!), int.parse(m.group(4)!));
  }

  Version bumpMajor() => Version(prefix, major + 1, 0, 0);
  Version bumpMinor() => Version(prefix, major, minor + 1, 0);
  Version bumpPatch() => Version(prefix, major, minor, patch + 1);

  /// "1.2.3", without the prefix.
  String get number => '$major.$minor.$patch';

  @override
  String toString() => '$prefix$number';
}
