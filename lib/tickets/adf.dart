/// Jira's rich text, the Atlassian Document Format (ADF), to and from the
/// Markdown that tickets use everywhere else in Sprig.
library;

import 'dart:convert';

/// The Markdown for ADF [doc] (a decoded JSON object, or null for an empty field).
///
/// [lossless] is false when [doc] has something Markdown here can't hold: a
/// table, an image, a panel, a mention. Writing the Markdown back to Jira
/// would then drop it, so such a description must not be saved from Sprig.
({String markdown, bool lossless}) adfToMarkdown(Object? doc) {
  if (doc is String) return (markdown: doc, lossless: true); // a plain-text field
  if (doc is! Map) return (markdown: '', lossless: true);
  final w = _AdfReader();
  final text = w.blocks(doc['content'] as List? ?? const [], '').trim();
  return (markdown: text, lossless: w.lossless);
}

class _AdfReader {
  bool lossless = true;

  String blocks(List nodes, String indent) {
    final out = <String>[];
    for (final n in nodes) {
      if (n is Map) out.add(block(n, indent));
    }
    return out.where((s) => s.isNotEmpty).join('\n\n');
  }

  String block(Map n, String indent) {
    final content = n['content'] as List? ?? const [];
    final attrs = n['attrs'] as Map? ?? const {};
    switch (n['type']) {
      case 'paragraph':
        return inline(content);
      case 'heading':
        final level = (attrs['level'] as num?)?.toInt().clamp(1, 6) ?? 1;
        return '${'#' * level} ${inline(content)}';
      case 'bulletList':
        return list(content, indent, (_) => '-');
      case 'orderedList':
        final start = (attrs['order'] as num?)?.toInt() ?? 1;
        return list(content, indent, (i) => '${start + i}.');
      case 'taskList':
        return [
          for (final item in content.whereType<Map>())
            '$indent- [${(item['attrs'] as Map?)?['state'] == 'DONE' ? 'x' : ' '}] ${taskText(item['content'] as List? ?? const [])}',
        ].join('\n');
      case 'codeBlock':
        final code = content.whereType<Map>().map((t) => t['text'] ?? '').join();
        return '```${attrs['language'] ?? ''}\n$code\n```';
      case 'blockquote':
        return const LineSplitter().convert(blocks(content, '')).map((l) => l.isEmpty ? '>' : '> $l').join('\n');
      case 'rule':
        return '---';
      case 'panel':
        // The text survives as a quote, the colored box doesn't.
        lossless = false;
        return const LineSplitter().convert(blocks(content, '')).map((l) => l.isEmpty ? '>' : '> $l').join('\n');
      case 'table':
        lossless = false;
        return '[table]';
      case 'mediaSingle' || 'mediaGroup':
        lossless = false;
        return '[image or attachment]';
      default:
        lossless = false;
        // Show whatever text an unknown block holds.
        final inner = content.isEmpty ? '' : blocks(content, indent);
        return inner.isNotEmpty ? inner : '[${n['type']}]';
    }
  }

  String list(List items, String indent, String Function(int i) marker) {
    final out = <String>[];
    var i = 0;
    for (final item in items.whereType<Map>()) {
      final m = marker(i++);
      final parts = item['content'] as List? ?? const [];
      var first = true;
      for (final part in parts.whereType<Map>()) {
        final nested = part['type'] == 'bulletList' || part['type'] == 'orderedList' || part['type'] == 'taskList';
        if (nested) {
          out.add(block(part, '$indent  '));
        } else if (first) {
          out.add('$indent$m ${block(part, indent).replaceAll('\n', '\n$indent  ')}');
        } else {
          out.add('$indent  ${block(part, indent).replaceAll('\n', '\n$indent  ')}');
        }
        first = false;
      }
      if (parts.isEmpty) out.add('$indent$m');
    }
    return out.join('\n');
  }

  /// A task item holds inline nodes, or (in newer documents) paragraphs.
  String taskText(List content) =>
      content.whereType<Map>().any((c) => c['type'] == 'paragraph') ? blocks(content, '').replaceAll('\n\n', ' ') : inline(content);

  String inline(List nodes) {
    final b = StringBuffer();
    for (final n in nodes.whereType<Map>()) {
      final attrs = n['attrs'] as Map? ?? const {};
      switch (n['type']) {
        case 'text':
          b.write(marked('${n['text'] ?? ''}', n['marks'] as List? ?? const []));
        case 'hardBreak':
          b.write('\n');
        case 'emoji':
          b.write(attrs['text'] ?? attrs['shortName'] ?? '');
        case 'inlineCard':
          b.write(attrs['url'] ?? '');
        case 'mention':
          // As text it no longer notifies the person.
          lossless = false;
          b.write(attrs['text'] ?? '@someone');
        case 'date':
          lossless = false;
          final ms = int.tryParse('${attrs['timestamp']}');
          b.write(ms == null ? '[date]' : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String().substring(0, 10));
        case 'status':
          lossless = false;
          b.write('[${attrs['text'] ?? 'status'}]');
        default:
          lossless = false;
          b.write(n['text'] ?? '[${n['type']}]');
      }
    }
    return b.toString();
  }

  String marked(String text, List marks) {
    var s = text;
    String? href;
    for (final m in marks.whereType<Map>()) {
      switch (m['type']) {
        case 'code':
          s = '`$s`';
        case 'strong':
          s = '**$s**';
        case 'em':
          s = '*$s*';
        case 'strike':
          s = '~~$s~~';
        case 'link':
          href = '${(m['attrs'] as Map?)?['href'] ?? ''}';
        case 'underline' || 'textColor' || 'subsup' || 'border' || 'backgroundColor':
          lossless = false;
      }
    }
    if (href != null && href.isNotEmpty) s = s == href ? href : '[$s]($href)';
    return s;
  }
}

/// The ADF document for [markdown]: headings, lists (nested by indentation),
/// quotes, code blocks, rules, and `code`, **bold**, *italic*, ~~strike~~ and
/// [links](url) inside text. A check box stays as "[ ]" text in a list item,
/// since Jira descriptions have no task lists.
Map<String, dynamic> markdownToAdf(String markdown) {
  final lines = const LineSplitter().convert(markdown.trim());
  return {'type': 'doc', 'version': 1, 'content': _MarkdownReader(lines).blocks()};
}

class _MarkdownReader {
  final List<String> lines;
  _MarkdownReader(this.lines);

  static final _heading = RegExp(r'^(#{1,6})\s+(.*)$');
  static final _item = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$');
  static final _quote = RegExp(r'^>\s?(.*)$');
  static final _rule = RegExp(r'^\s*(-{3,}|\*{3,}|_{3,})\s*$');
  static final _inline = RegExp(r'`([^`\n]+)`|\*\*([^*\n]+)\*\*|~~([^~\n]+)~~|\[([^\]\n]+)\]\(([^)\s]+)\)|\*([^*\n]+)\*|(https?://[^\s<>)\]]+)');

  List<Map<String, dynamic>> blocks() {
    final out = <Map<String, dynamic>>[];
    var para = <String>[];
    void flush() {
      if (para.isEmpty) return;
      out.add({'type': 'paragraph', 'content': inline(para.join('\n'))});
      para = [];
    }

    var i = 0;
    while (i < lines.length) {
      final l = lines[i];
      if (l.trimLeft().startsWith('```')) {
        flush();
        final lang = l.trimLeft().substring(3).trim();
        final code = <String>[];
        for (i++; i < lines.length && !lines[i].trimLeft().startsWith('```'); i++) {
          code.add(lines[i]);
        }
        i++;
        out.add({
          'type': 'codeBlock',
          if (lang.isNotEmpty) 'attrs': {'language': lang},
          if (code.join('\n').isNotEmpty)
            'content': [
              {'type': 'text', 'text': code.join('\n')},
            ],
        });
        continue;
      }
      if (l.trim().isEmpty) {
        flush();
        i++;
        continue;
      }
      final h = _heading.firstMatch(l);
      if (h != null) {
        flush();
        out.add({
          'type': 'heading',
          'attrs': {'level': h[1]!.length},
          'content': inline(h[2]!),
        });
        i++;
        continue;
      }
      if (_rule.hasMatch(l)) {
        flush();
        out.add({'type': 'rule'});
        i++;
        continue;
      }
      if (_item.hasMatch(l)) {
        flush();
        final items = <(int, bool, String)>[];
        for (; i < lines.length; i++) {
          final m = _item.firstMatch(lines[i]);
          if (m == null) break;
          items.add((m[1]!.replaceAll('\t', '  ').length, RegExp(r'^\d').hasMatch(m[2]!), m[3]!));
        }
        out.addAll(_lists(items, 0, items.length));
        continue;
      }
      if (_quote.hasMatch(l)) {
        flush();
        final inner = <String>[];
        for (; i < lines.length; i++) {
          final m = _quote.firstMatch(lines[i]);
          if (m == null) break;
          inner.add(m[1]!);
        }
        out.add({'type': 'blockquote', 'content': _MarkdownReader(inner).blocks()});
        continue;
      }
      para.add(l.trimRight());
      i++;
    }
    flush();
    return out;
  }

  /// Lists for items[from, to): (indent, ordered, text). Items indented
  /// further than the first belong to the item before them.
  List<Map<String, dynamic>> _lists(List<(int, bool, String)> items, int from, int to) {
    final out = <Map<String, dynamic>>[];
    if (from >= to) return out;
    final base = items[from].$1;
    var i = from;
    while (i < to) {
      final ordered = items[i].$2;
      final listItems = <Map<String, dynamic>>[];
      while (i < to && items[i].$1 <= base && items[i].$2 == ordered) {
        final text = items[i].$3;
        var end = i + 1;
        while (end < to && items[end].$1 > base) {
          end++;
        }
        listItems.add({
          'type': 'listItem',
          'content': [
            {'type': 'paragraph', 'content': inline(text)},
            ..._lists(items, i + 1, end),
          ],
        });
        i = end;
      }
      out.add({'type': ordered ? 'orderedList' : 'bulletList', 'content': listItems});
    }
    return out;
  }

  List<Map<String, dynamic>> inline(String s) {
    final out = <Map<String, dynamic>>[];
    void plain(String t) {
      // A line break inside a paragraph is a hard break.
      final parts = t.split('\n');
      for (var k = 0; k < parts.length; k++) {
        if (k > 0) out.add({'type': 'hardBreak'});
        if (parts[k].isNotEmpty) out.add({'type': 'text', 'text': parts[k]});
      }
    }

    Map<String, dynamic> text(String t, Map<String, dynamic> mark) => {
      'type': 'text',
      'text': t,
      'marks': [mark],
    };

    var at = 0;
    for (final m in _inline.allMatches(s)) {
      plain(s.substring(at, m.start));
      if (m[1] != null) {
        out.add(text(m[1]!, {'type': 'code'}));
      } else if (m[2] != null) {
        out.add(text(m[2]!, {'type': 'strong'}));
      } else if (m[3] != null) {
        out.add(text(m[3]!, {'type': 'strike'}));
      } else if (m[4] != null) {
        out.add(
          text(m[4]!, {
            'type': 'link',
            'attrs': {'href': m[5]!},
          }),
        );
      } else if (m[6] != null) {
        out.add(text(m[6]!, {'type': 'em'}));
      } else {
        out.add(
          text(m[7]!, {
            'type': 'link',
            'attrs': {'href': m[7]!},
          }),
        );
      }
      at = m.end;
    }
    plain(s.substring(at));
    return out;
  }
}
