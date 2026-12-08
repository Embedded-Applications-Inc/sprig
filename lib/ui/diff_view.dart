import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../git/models.dart';
import 'theme.dart';

const _rowH = 19.0;
const _gutter = 44.0;

/// A changed span inside a line: [start, end) is the part that differs from its pair.
typedef _Span = (int, int);

class _Row {
  final DiffLine? left;
  final DiffLine? right;
  final _Span? leftSpan;
  final _Span? rightSpan;
  final DiffLine? full; // hunk header / meta spanning both sides
  const _Row({this.left, this.right, this.leftSpan, this.rightSpan, this.full});
}

/// Pairs consecutive removed/added blocks and finds the differing middle part.
(List<_Row>, Map<int, _Span>) _layout(List<DiffLine> lines, bool sideBySide) {
  final rows = <_Row>[];
  final spans = <int, _Span>{}; // for unified mode: line index -> span
  var i = 0;
  while (i < lines.length) {
    final l = lines[i];
    if (l.kind == DiffLineKind.hunkHeader || l.kind == DiffLineKind.meta) {
      rows.add(_Row(full: l));
      i++;
      continue;
    }
    if (l.kind == DiffLineKind.context) {
      rows.add(_Row(left: l, right: l));
      i++;
      continue;
    }
    final remStart = i;
    while (i < lines.length && lines[i].kind == DiffLineKind.removed) {
      i++;
    }
    final addStart = i;
    while (i < lines.length && lines[i].kind == DiffLineKind.added) {
      i++;
    }
    final rem = lines.sublist(remStart, addStart);
    final add = lines.sublist(addStart, i);
    final n = math.max(rem.length, add.length);
    for (var k = 0; k < n; k++) {
      final a = k < rem.length ? rem[k] : null;
      final b = k < add.length ? add[k] : null;
      _Span? sa, sb;
      if (a != null && b != null) {
        final (x, y) = _diffSpan(a.text, b.text);
        sa = x;
        sb = y;
        if (sa != null) spans[remStart + k] = sa;
        if (sb != null) spans[addStart + k] = sb;
      }
      rows.add(_Row(left: a, right: b, leftSpan: sa, rightSpan: sb));
    }
  }
  return (rows, spans);
}

(_Span?, _Span?) _diffSpan(String a, String b) {
  if (a == b) return (null, null);
  var p = 0;
  final minLen = math.min(a.length, b.length);
  while (p < minLen && a.codeUnitAt(p) == b.codeUnitAt(p)) {
    p++;
  }
  var s = 0;
  while (s < minLen - p && a.codeUnitAt(a.length - 1 - s) == b.codeUnitAt(b.length - 1 - s)) {
    s++;
  }
  // If almost the whole line changed, highlighting adds nothing.
  if (p + s < 3) return (null, null);
  return ((p, a.length - s), (p, b.length - s));
}

String _detab(String s) => s.replaceAll('\t', '    ');

class DiffView extends StatefulWidget {
  final FileDiff diff;
  final bool sideBySide;
  const DiffView({super.key, required this.diff, this.sideBySide = false});

  @override
  State<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends State<DiffView> {
  final _v = ScrollController();
  final _h = ScrollController();
  late List<_Row> _rows;
  late Map<int, _Span> _spans;
  double _charW = 7.5;

  @override
  void initState() {
    super.initState();
    _compute();
    final tp = TextPainter(
      text: const TextSpan(text: 'MMMMMMMMMM', style: monoStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    _charW = tp.width / 10;
  }

  @override
  void didUpdateWidget(DiffView old) {
    super.didUpdateWidget(old);
    if (old.diff != widget.diff || old.sideBySide != widget.sideBySide) {
      _compute();
      if (old.diff != widget.diff && _v.hasClients) _v.jumpTo(0);
    }
  }

  void _compute() {
    final r = _layout(widget.diff.lines, widget.sideBySide);
    _rows = r.$1;
    _spans = r.$2;
  }

  @override
  void dispose() {
    _v.dispose();
    _h.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final lines = widget.diff.lines;
    if (lines.isEmpty) {
      return Center(
        child: Text('No changes to show', style: TextStyle(color: scheme.outline)),
      );
    }
    final colors = _DiffColors(dark, scheme);
    var maxLen = 0;
    for (final l in lines) {
      final n = l.text.length + '\t'.allMatches(l.text).length * 3;
      if (n > maxLen) maxLen = n;
    }
    maxLen = math.min(maxLen, 2000);
    final textW = maxLen * _charW + 40;

    return LayoutBuilder(
      builder: (context, c) {
        final double contentW;
        if (widget.sideBySide) {
          final half = math.max((c.maxWidth - 1) / 2, _gutter + textW + 16);
          contentW = half * 2 + 1;
        } else {
          contentW = math.max(c.maxWidth, _gutter * 2 + 16 + textW);
        }
        return Scrollbar(
          controller: _h,
          notificationPredicate: (n) => n.depth == 1,
          child: Scrollbar(
            controller: _v,
            child: SingleChildScrollView(
              controller: _h,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: contentW,
                child: SelectionArea(
                  child: ListView.builder(
                    controller: _v,
                    itemExtent: _rowH,
                    itemCount: widget.sideBySide ? _rows.length : lines.length,
                    itemBuilder: (context, i) => widget.sideBySide ? _sideRow(_rows[i], colors, contentW) : _unifiedRow(lines[i], _spans[i], colors),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _num(int? n, _DiffColors c) => SizedBox(
    width: _gutter,
    child: Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Text(
        n?.toString() ?? '',
        textAlign: TextAlign.right,
        style: monoStyle.copyWith(color: c.lineNo, fontSize: 11.5),
      ),
    ),
  );

  Widget _text(DiffLine l, _Span? span, _DiffColors c) {
    final t = l.text;
    if (span == null) {
      return Text(_detab(t), style: monoStyle, softWrap: false, overflow: TextOverflow.clip);
    }
    final hl = l.kind == DiffLineKind.added ? c.addWord : c.remWord;
    return Text.rich(
      TextSpan(
        style: monoStyle,
        children: [
          TextSpan(text: _detab(t.substring(0, span.$1))),
          TextSpan(
            text: _detab(t.substring(span.$1, span.$2)),
            style: TextStyle(backgroundColor: hl),
          ),
          TextSpan(text: _detab(t.substring(span.$2))),
        ],
      ),
      softWrap: false,
      overflow: TextOverflow.clip,
    );
  }

  Widget _header(DiffLine l, _DiffColors c) {
    final isHunk = l.kind == DiffLineKind.hunkHeader;
    return Container(
      color: isHunk ? c.hunkBg : null,
      padding: const EdgeInsets.only(left: 12),
      alignment: Alignment.centerLeft,
      child: Text(
        l.text,
        style: monoStyle.copyWith(color: isHunk ? c.hunkFg : c.lineNo, fontStyle: isHunk ? null : FontStyle.italic, fontSize: 11.5),
        softWrap: false,
      ),
    );
  }

  Widget _unifiedRow(DiffLine l, _Span? span, _DiffColors c) {
    if (l.kind == DiffLineKind.hunkHeader || l.kind == DiffLineKind.meta) return _header(l, c);
    final bg = switch (l.kind) {
      DiffLineKind.added => c.addBg,
      DiffLineKind.removed => c.remBg,
      _ => null,
    };
    final sign = switch (l.kind) {
      DiffLineKind.added => '+',
      DiffLineKind.removed => '−',
      _ => ' ',
    };
    return Container(
      color: bg,
      child: Row(
        children: [
          _num(l.oldNo, c),
          _num(l.newNo, c),
          SizedBox(
            width: 16,
            child: Text(sign, style: monoStyle.copyWith(color: c.lineNo)),
          ),
          Expanded(child: _text(l, span, c)),
        ],
      ),
    );
  }

  Widget _sideRow(_Row r, _DiffColors c, double width) {
    if (r.full != null) return _header(r.full!, c);
    Widget side(DiffLine? l, _Span? span, bool left) {
      Color? bg;
      if (l == null) {
        bg = c.emptyBg;
      } else if (l.kind == DiffLineKind.added) {
        bg = c.addBg;
      } else if (l.kind == DiffLineKind.removed) {
        bg = c.remBg;
      }
      return Expanded(
        child: Container(
          color: bg,
          child: l == null
              ? null
              : Row(
                  children: [
                    _num(left ? l.oldNo : l.newNo, c),
                    const SizedBox(width: 6),
                    Expanded(child: _text(l, span, c)),
                  ],
                ),
        ),
      );
    }

    return Row(
      children: [
        side(r.left, r.leftSpan, true),
        Container(width: 1, color: c.divider),
        side(r.right, r.rightSpan, false),
      ],
    );
  }
}

class _DiffColors {
  final Color addBg, remBg, addWord, remWord, hunkBg, hunkFg, lineNo, emptyBg, divider;
  _DiffColors(bool dark, ColorScheme s)
    : addBg = dark ? const Color(0x2A34C17B) : const Color(0xFFE6F7EC),
      remBg = dark ? const Color(0x2AFF6B6B) : const Color(0xFFFDECEC),
      addWord = dark ? const Color(0x6634C17B) : const Color(0xFFABEBC0),
      remWord = dark ? const Color(0x66FF6B6B) : const Color(0xFFF8B9B9),
      hunkBg = s.primary.withValues(alpha: dark ? 0.12 : 0.07),
      hunkFg = s.primary,
      lineNo = s.outline,
      emptyBg = s.surfaceContainerHighest.withValues(alpha: 0.4),
      divider = s.outlineVariant;
}
