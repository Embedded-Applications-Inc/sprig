import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';
import 'store.dart';

/// Tickets as Markdown files in the repository's `.tickets/` folder, one file
/// per ticket, so they are committed, branched and merged with the code.
///
/// ```markdown
/// ---
/// id: T-12
/// title: Blame view loses its scroll position
/// status: open
/// type: bug
/// assignee: Sam
/// labels: [ui]
/// created: 2026-12-20
/// ---
///
/// The description, in Markdown.
///
/// ## Comments
///
/// ### Sam, 2026-12-21 14:05
///
/// A comment.
/// ```
class LocalTicketStore implements TicketStore {
  static const folder = '.tickets';
  static const prefix = 'T';
  static const commentsHeading = '## Comments';

  final String repoPath;
  LocalTicketStore(this.repoPath);

  @override
  String get label => 'Local';

  @override
  String get place => '$folder/';

  @override
  bool get isLocal => true;

  /// `git config user.name`, which the owner sets once it is known.
  @override
  String userName = '';

  @override
  String get userId => '';

  @override
  bool get canDelete => true;

  @override
  Future<Ticket> fetch(Ticket ticket) async => ticket;

  @override
  Future<List<String>> types() async => Ticket.types;

  @override
  Future<Ticket> addComment(Ticket ticket, String body, {required String author}) => save(
    ticket.copyWith(
      comments: [
        ...ticket.comments,
        TicketComment(author: author, date: DateTime.now(), body: body.trim()),
      ],
    ),
  );

  @override
  Future<List<TicketTransition>> transitions(Ticket ticket) async => [
    for (final s in TicketStatus.values)
      if (s != ticket.status) TicketTransition(id: s.wire, name: s.label, to: s),
  ];

  @override
  Future<Ticket> transition(Ticket ticket, TicketTransition to) => save(ticket.copyWith(status: to.to));

  @override
  RegExp get idPattern => idRegExp;

  /// "T-12" where it isn't part of a longer word: `feature/T-12-fix` matches, `SPRINT-12` doesn't.
  static final idRegExp = RegExp('(?<![A-Za-z0-9-])$prefix-\\d+(?![A-Za-z0-9])', caseSensitive: false);

  @override
  String normalizeId(String match) => match.toUpperCase();

  Directory get _dir => Directory(p.join(repoPath, folder));

  bool get exists => _dir.existsSync();

  /// Whether [path] (repo-relative) is inside the tickets folder.
  static bool holds(String path) => path.replaceAll('\\', '/').startsWith('$folder/');

  @override
  Future<List<Ticket>> load() async {
    if (!await _dir.exists()) return [];
    final out = <Ticket>[];
    await for (final e in _dir.list()) {
      if (e is! File || p.extension(e.path).toLowerCase() != '.md') continue;
      try {
        final t = parse(await e.readAsString(), fileName: p.basename(e.path), fallbackDate: (await e.lastModified()));
        // A README or other notes kept in the folder aren't tickets.
        if (t != null) out.add(t.copyWith(path: '$folder/${p.basename(e.path)}'));
      } on FileSystemException {
        // Unreadable (locked, or not UTF-8): leave it out of the list.
      }
    }
    out.sort((a, b) => a.number != b.number ? a.number.compareTo(b.number) : (a.path ?? '').compareTo(b.path ?? ''));
    return out;
  }

  @override
  Future<Ticket> create(Ticket draft, {int above = 0}) async {
    var n = above;
    for (final t in await load()) {
      if (t.number > n) n = t.number;
    }
    return save(_placed(draft, n + 1));
  }

  /// [t] with the id for [number] and a file name that isn't taken.
  Ticket _placed(Ticket t, int number) {
    final id = '$prefix-$number';
    final slug = t.slug;
    var name = slug.isEmpty ? '$id.md' : '$id-$slug.md';
    for (var i = 2; File(p.join(_dir.path, name)).existsSync(); i++) {
      name = '$id-${slug.isEmpty ? '' : '$slug-'}$i.md';
    }
    return t.copyWith(id: id, path: '$folder/$name');
  }

  @override
  Future<Ticket> save(Ticket ticket, {Ticket? previous}) async {
    final path = ticket.path;
    if (path == null) throw ArgumentError('A new ticket is saved with create()');
    final file = File(p.join(repoPath, path));
    await file.parent.create(recursive: true);
    var text = format(ticket);
    // Keep the line endings of a file that was checked out with CRLF.
    if (await file.exists() && (await file.readAsString()).contains('\r\n')) text = text.replaceAll('\n', '\r\n');
    await file.writeAsString(text, flush: true);
    return ticket;
  }

  @override
  Future<void> delete(Ticket ticket) async {
    final path = ticket.path;
    if (path == null) return;
    final file = File(p.join(repoPath, path));
    if (await file.exists()) await file.delete();
  }

  /// Gives [ticket] a new id, for when a merge brought in another ticket with
  /// the same one. The file is renamed to match.
  Future<Ticket> renumber(Ticket ticket, {int above = 0}) async {
    var n = above;
    for (final t in await load()) {
      if (t.number > n) n = t.number;
    }
    final moved = await save(_placed(ticket, n + 1));
    await delete(ticket);
    return moved;
  }

  /// Ids that more than one of [tickets] has.
  static Set<String> duplicateIds(Iterable<Ticket> tickets) {
    final seen = <String>{}, dup = <String>{};
    for (final t in tickets) {
      if (!seen.add(t.id)) dup.add(t.id);
    }
    return dup;
  }

  /// The highest ticket number among [paths] (ticket file names such as `.tickets/T-12-fix.md`).
  static int highestNumber(Iterable<String> paths) {
    var n = 0;
    for (final path in paths) {
      final m = RegExp('^$prefix-(\\d+)', caseSensitive: false).firstMatch(p.posix.basename(path.replaceAll('\\', '/')));
      final v = m == null ? 0 : int.tryParse(m[1]!) ?? 0;
      if (v > n) n = v;
    }
    return n;
  }

  // ---------------------------------------------------------------- file format

  static final _key = RegExp(r'^([A-Za-z_][\w-]*):(?:\s+(.*))?$');
  static final _commentHeader = RegExp(r'^###\s+(.*?),\s*(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2}(?::\d{2})?)?)\s*$');

  /// Reads a ticket file. Returns null when [text] has no front matter and
  /// [fileName] doesn't start with a ticket id, i.e. it isn't a ticket.
  static Ticket? parse(String text, {String? fileName, DateTime? fallbackDate}) {
    final lines = const LineSplitter().convert(text.replaceFirst('\uFEFF', ''));
    final fields = <String, String>{};
    var bodyStart = 0;
    var hasFrontMatter = false;
    if (lines.isNotEmpty && lines.first.trim() == '---') {
      final end = lines.indexWhere((l) => l.trim() == '---', 1);
      if (end > 0) {
        hasFrontMatter = true;
        bodyStart = end + 1;
        String? current;
        for (final l in lines.sublist(1, end)) {
          final m = l.startsWith(' ') || l.startsWith('\t') ? null : _key.firstMatch(l);
          if (m != null) {
            current = m[1]!;
            fields[current] = (m[2] ?? '').trim();
          } else if (current != null && l.trim().isNotEmpty) {
            // A value that continues on the next lines, such as a block list.
            fields[current] = '${fields[current]}\n$l';
          }
        }
      }
    }

    final nameId = fileName == null ? null : RegExp(r'^([A-Za-z][A-Za-z0-9]*-\d+)').firstMatch(fileName)?[1];
    if (!hasFrontMatter && nameId == null) return null;

    String take(String key) => _scalar(fields.remove(key) ?? '');
    final id = take('id');
    var title = take('title');
    final status = take('status');
    final type = take('type');
    final assignee = take('assignee');
    final labels = _list(fields.remove('labels') ?? '');
    final created = DateTime.tryParse(take('created'));

    // Body, then the comments under the last "## Comments" heading.
    var body = lines.sublist(bodyStart);
    final comments = <TicketComment>[];
    final at = body.lastIndexWhere((l) => l.trim() == commentsHeading);
    if (at >= 0) {
      final rest = body.sublist(at + 1);
      final firstText = rest.indexWhere((l) => l.trim().isNotEmpty);
      // Only a section made of comments is one; other text under that heading stays in the body.
      if (firstText < 0 || _commentHeader.hasMatch(rest[firstText])) {
        body = body.sublist(0, at);
        Match? head;
        var buf = <String>[];
        void flush() {
          final h = head;
          if (h != null) {
            comments.add(TicketComment(author: h[1]!.trim(), date: DateTime.tryParse(h[2]!) ?? DateTime(1970), body: buf.join('\n').trim()));
          }
          buf = [];
        }

        for (final l in rest) {
          final m = _commentHeader.firstMatch(l);
          if (m != null) {
            flush();
            head = m;
          } else {
            buf.add(l);
          }
        }
        flush();
      }
    }

    var bodyText = body.join('\n').trim();
    if (title.isEmpty) {
      // No title field: use a leading "# Heading", else the file name.
      final m = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(bodyText);
      if (m != null && m.start == 0) {
        title = m[1]!.trim();
        bodyText = bodyText.substring(m.end).trim();
      } else {
        title = fileName == null ? '(untitled)' : p.basenameWithoutExtension(fileName).replaceAll('-', ' ');
      }
    }

    return Ticket(
      id: (id.isNotEmpty ? id : nameId ?? '').toUpperCase(),
      title: title,
      status: TicketStatus.parse(status),
      type: type.isEmpty ? 'task' : type.toLowerCase(),
      assignee: assignee,
      labels: labels,
      created: created ?? fallbackDate ?? DateTime(1970),
      body: bodyText,
      comments: comments,
      extra: fields,
    );
  }

  /// The text of [t]'s file, with "\n" line endings.
  static String format(Ticket t) {
    final b = StringBuffer()
      ..writeln('---')
      ..writeln('id: ${t.id}')
      ..writeln('title: ${_quote(t.title)}')
      ..writeln('status: ${t.status.wire}')
      ..writeln('type: ${_quote(t.type)}');
    if (t.assignee.isNotEmpty) b.writeln('assignee: ${_quote(t.assignee)}');
    if (t.labels.isNotEmpty) b.writeln('labels: [${t.labels.map((l) => _quote(l, inList: true)).join(', ')}]');
    b.writeln('created: ${formatDate(t.created)}');
    for (final e in t.extra.entries) {
      b.writeln(e.value.isEmpty ? '${e.key}:' : '${e.key}: ${e.value}');
    }
    b.writeln('---');
    if (t.body.trim().isNotEmpty) {
      b
        ..writeln()
        ..writeln(t.body.trim());
    }
    if (t.comments.isNotEmpty) {
      b
        ..writeln()
        ..writeln(commentsHeading);
      for (final c in t.comments) {
        b
          ..writeln()
          ..writeln('### ${c.author.isEmpty ? 'Unknown' : c.author}, ${formatDate(c.date, time: true)}')
          ..writeln()
          ..writeln(c.body.trim());
      }
    }
    return b.toString();
  }

  /// "2026-12-20", with " 14:05" when [time] is set or [d] isn't at midnight.
  static String formatDate(DateTime d, {bool time = false}) {
    String two(int n) => n.toString().padLeft(2, '0');
    final day = '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
    return time || d.hour != 0 || d.minute != 0 ? '$day ${two(d.hour)}:${two(d.minute)}' : day;
  }

  /// A front-matter value as text: quotes removed, escapes undone.
  static String _scalar(String raw) {
    final s = raw.trim();
    if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
      try {
        return jsonDecode(s) as String;
      } on FormatException {
        return s.substring(1, s.length - 1);
      }
    }
    if (s.length >= 2 && s.startsWith("'") && s.endsWith("'")) return s.substring(1, s.length - 1).replaceAll("''", "'");
    return s;
  }

  /// A list written as `[a, b]`, as `a, b`, or as "- a" lines.
  static List<String> _list(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return [];
    Iterable<String> items;
    if (s.startsWith('[') && s.endsWith(']')) {
      items = _splitOutsideQuotes(s.substring(1, s.length - 1));
    } else if (s.split('\n').every((l) => l.trim().startsWith('-'))) {
      items = s.split('\n').map((l) => l.trim().substring(1));
    } else {
      items = _splitOutsideQuotes(s);
    }
    return [
      for (final i in items)
        if (_scalar(i).isNotEmpty) _scalar(i),
    ];
  }

  static List<String> _splitOutsideQuotes(String s) {
    final out = <String>[];
    final cur = StringBuffer();
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (quote != null) {
        cur.write(ch);
        if (ch == r'\' && quote == '"' && i + 1 < s.length) {
          cur.write(s[++i]);
        } else if (ch == quote) {
          quote = null;
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
        cur.write(ch);
      } else if (ch == ',') {
        out.add(cur.toString());
        cur.clear();
      } else {
        cur.write(ch);
      }
    }
    out.add(cur.toString());
    return out;
  }

  /// [s] as a YAML value, in double quotes only where plain text would be misread.
  static String _quote(String s, {bool inList = false}) {
    final plain =
        s.isNotEmpty &&
        s == s.trim() &&
        !s.contains('\n') &&
        !s.contains(': ') &&
        !s.contains(' #') &&
        !s.endsWith(':') &&
        !RegExp(r'''^[!&*?\[\]{}|>@`"'#%,-]''').hasMatch(s) &&
        !RegExp(r'^(true|false|null|yes|no|on|off|~|[-+]?[\d.]+)$', caseSensitive: false).hasMatch(s) &&
        !(inList && RegExp(r'[,\[\]]').hasMatch(s));
    return plain ? s : jsonEncode(s);
  }
}
