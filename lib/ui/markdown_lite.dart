import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../notes/markdown_blocks.dart';
import 'theme.dart';

/// Shows the Markdown people write in tickets: headings, lists, check boxes,
/// quotes, code blocks, `code` and **bold**. Anything else is shown as typed,
/// and line breaks are kept. An indented line below a list item is part of it.
class MarkdownLite extends StatelessWidget {
  final String text;

  /// Turns a run of plain text into spans, e.g. to draw ticket ids as chips.
  final InlineSpan Function(String text)? spans;

  /// Called when a check box is clicked, if they can be.
  final VoidCallback? onCheck;
  const MarkdownLite(this.text, {super.key, this.spans, this.onCheck});

  static final _inline = RegExp(r'`([^`\n]+)`|\*\*([^*\n]+)\*\*');

  Widget _checkBox(ColorScheme scheme, bool done) {
    final icon = Icon(done ? Icons.check_box : Icons.check_box_outline_blank, size: 16, color: done ? scheme.primary : scheme.outline);
    if (onCheck == null) return icon;
    return Semantics(
      checked: done,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onCheck, child: icon),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const base = TextStyle(fontSize: 13.5, height: 1.4);
    final out = <Widget>[];
    var para = <String>[];

    InlineSpan inline(String s) {
      final parts = <InlineSpan>[];
      var at = 0;
      void plain(String t) {
        if (t.isNotEmpty) parts.add(spans?.call(t) ?? TextSpan(text: t));
      }

      for (final m in _inline.allMatches(s)) {
        plain(s.substring(at, m.start));
        if (m[1] != null) {
          parts.add(
            TextSpan(
              text: m[1],
              style: monoStyle.copyWith(fontSize: 12.5, backgroundColor: scheme.surfaceContainerHighest),
            ),
          );
        } else {
          parts.add(
            TextSpan(
              text: m[2],
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          );
        }
        at = m.end;
      }
      plain(s.substring(at));
      return TextSpan(children: parts);
    }

    void flush() {
      if (para.isEmpty) return;
      out.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text.rich(inline(para.join('\n')), style: base),
        ),
      );
      para = [];
    }

    final lines = const LineSplitter().convert(text);
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      if (isFence(l)) {
        flush();
        final code = <String>[];
        for (i++; i < lines.length && !isFence(lines[i]); i++) {
          code.add(lines[i]);
        }
        out.add(
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(6)),
            child: Text(code.join('\n'), style: monoStyle),
          ),
        );
        continue;
      }
      if (l.trim().isEmpty) {
        flush();
        continue;
      }
      final h = headingLine.firstMatch(l);
      if (h != null) {
        flush();
        final level = h[1]!.length;
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text.rich(
              inline(h[2]!),
              style: TextStyle(fontSize: level == 1 ? 17 : (level == 2 ? 15.5 : 14), fontWeight: FontWeight.w700),
            ),
          ),
        );
        continue;
      }
      final it = itemLine.firstMatch(l);
      if (it != null) {
        flush();
        final check = it[3];
        final done = check != null && check != ' ';
        final bullet = it[2]!;
        final body = [it[4]!];
        while (i + 1 < lines.length && continuesItem(lines[i + 1])) {
          body.add(lines[++i].trim());
        }
        out.add(
          Padding(
            padding: EdgeInsets.only(left: 2.0 + it[1]!.replaceAll('\t', '  ').length * 7, bottom: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: check != null
                      ? Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: _checkBox(scheme, done),
                        )
                      : Text(RegExp(r'^\d').hasMatch(bullet) ? bullet : '•', style: base.copyWith(color: scheme.outline)),
                ),
                Expanded(child: Text.rich(inline(body.join('\n')), style: base)),
              ],
            ),
          ),
        );
        continue;
      }
      final q = quoteLine.firstMatch(l);
      if (q != null) {
        flush();
        out.add(
          Container(
            margin: const EdgeInsets.only(bottom: 3),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: scheme.outlineVariant, width: 3)),
            ),
            child: Text.rich(inline(q[1]!), style: base.copyWith(color: scheme.onSurfaceVariant)),
          ),
        );
        continue;
      }
      para.add(l.trimRight());
    }
    flush();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: out);
  }
}
