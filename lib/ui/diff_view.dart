import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../syntax.dart';
import 'theme.dart';

const _rowH = 19.0;
const _gutter = 44.0;
const _textGap = 6.0; // between the line number and the text, side by side
const _minSide = 100.0;
const _marksW = 12.0; // the strip beside the text that shows where the changes are, under the scroll bar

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

/// A run of removed or added lines: rows [start, end) of the list.
typedef _Mark = ({int start, int end, bool added});

/// The runs of changed rows in a list of [count], where [at] gives the lines of a row.
List<_Mark> _marksOf(int count, Iterable<DiffLine?> Function(int row) at) {
  final marks = <_Mark>[];
  final open = <bool, int>{}; // the first row of the run of removed (false) or added (true) lines
  for (var i = 0; i <= count; i++) {
    final kinds = i == count ? const <DiffLineKind?>{} : {for (final l in at(i)) l?.kind};
    for (final added in const [false, true]) {
      if (kinds.contains(added ? DiffLineKind.added : DiffLineKind.removed)) {
        open[added] ??= i;
      } else if (open.remove(added) case final start?) {
        marks.add((start: start, end: i, added: added));
      }
    }
  }
  return marks;
}

String _detab(String s) => s.replaceAll('\t', '    ');

class DiffView extends StatefulWidget {
  final FileDiff diff;
  final bool sideBySide;

  /// Gives the colors of the code; null to leave it plain.
  final SyntaxColorer? syntax;

  /// Whether [diff] is all of one file, unchanged. It then has one column of line numbers, and a new [diff] is
  /// taken as a newer version of that file, so the view stays where it is.
  final bool singleFile;

  /// Whether to mark where the changes are along the scroll bar, for a [diff] that has all of the file.
  final bool showMarks;

  /// The part of the width that the left side gets when [sideBySide].
  final double split;

  /// Called while the divider is dragged, and with `done` when it is let go or put back in the middle.
  final void Function(double split, {required bool done})? onSplit;
  const DiffView({
    super.key,
    required this.diff,
    this.syntax,
    this.sideBySide = false,
    this.singleFile = false,
    this.showMarks = false,
    this.split = 0.5,
    this.onSplit,
  });

  @override
  State<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends State<DiffView> {
  final _v = ScrollController();
  final _h = ScrollController();
  final _hSides = ScrollController(); // side by side, where the offset moves the text by hand

  /// Lets the list keep its place when switching between unified and side by side.
  final _listKey = GlobalKey();
  late List<_Row> _rows;
  late Map<int, _Span> _spans;
  late List<_Mark> _marks;
  double _charW = 7.5;

  /// Where the divider is being dragged to. The pointer can move more than once before the next build.
  double _dragX = 0;

  @override
  void initState() {
    super.initState();
    _compute();
    _listen();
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
      if (old.diff != widget.diff && !widget.singleFile && _v.hasClients) _v.jumpTo(0);
    }
    if (old.syntax != widget.syntax) {
      old.syntax?.removeListener(_colored);
      _listen();
    }
  }

  void _compute() {
    final r = _layout(widget.diff.lines, widget.sideBySide);
    _rows = r.$1;
    _spans = r.$2;
    final lines = widget.diff.lines;
    _marks = widget.sideBySide ? _marksOf(_rows.length, (i) => [_rows[i].left, _rows[i].right]) : _marksOf(lines.length, (i) => [lines[i]]);
  }

  void _listen() => widget.syntax
    ?..addListener(_colored)
    ..start();

  void _colored() => setState(() {});

  @override
  void dispose() {
    widget.syntax?.removeListener(_colored);
    _v.dispose();
    _h.dispose();
    _hSides.dispose();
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
    final colors = DiffColors(dark, scheme);
    var maxLen = 0;
    for (final l in lines) {
      final n = l.text.length + '\t'.allMatches(l.text).length * 3;
      if (n > maxLen) maxLen = n;
    }
    maxLen = math.min(maxLen, 2000);
    final textW = maxLen * _charW + 40;

    return LayoutBuilder(
      builder: (context, c) {
        final rows = widget.sideBySide ? _rows.length : lines.length;
        // A file that fits has no scroll bar, and all of its changes are in view.
        final marked = widget.showMarks && _marks.isNotEmpty && rows * _rowH > c.maxHeight;
        final width = c.maxWidth - (marked ? _marksW : 0);
        if (widget.sideBySide) return _sideBySide(Size(width, c.maxHeight), textW, colors, marked);
        final contentW = math.max(width, _gutter * 2 + 16 + textW);
        return Scrollbar(
          controller: _h,
          child: _vertical(
            marked,
            rows,
            colors,
            SingleChildScrollView(
              controller: _h,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: contentW,
                child: SelectionArea(
                  key: _listKey,
                  child: ListView.builder(
                    controller: _v,
                    itemExtent: _rowH,
                    itemCount: lines.length,
                    itemBuilder: (context, i) => _unifiedRow(lines[i], _spans[i], colors),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The vertical scroll bar of [child]. When [marked], it stays in view, beside the text and over the marks.
  Widget _vertical(bool marked, int rows, DiffColors colors, Widget child) => Scrollbar(
    controller: _v,
    thumbVisibility: marked,
    notificationPredicate: (n) => n.depth == 1, // the list is inside the view that scrolls sideways
    child: Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(right: marked ? _marksW : 0),
          // Without the scroll bar that lists get on a desktop, which would be a second one.
          child: ScrollConfiguration(behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false), child: child),
        ),
        if (marked)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: _marksW,
            // It takes the pointer, as the scroll bar over it only gets what its child does.
            child: CustomPaint(key: const ValueKey('diff marks'), painter: _MarksPainter(_marks, rows, colors.remMark, colors.addMark)),
          ),
      ],
    ),
  );

  /// Both versions next to each other. Each side shows its own part of the lines; scrolling sideways moves the text
  /// of both, and the line numbers and the divider stay where they are.
  Widget _sideBySide(Size size, double textW, DiffColors colors, bool marked) {
    final minSide = math.min(_minSide, size.width / 2);
    final leftW = (size.width * widget.split).clamp(minSide, size.width - minSide);
    final rightW = size.width - leftW;
    double splitAt(double x) => x.clamp(minSide, size.width - minSide) / size.width;
    // How far the text has to move for the end of the longest line to show on the narrower side.
    final range = math.max(0.0, textW + _gutter + _textGap - math.min(leftW, rightW));
    return Stack(
      children: [
        Scrollbar(
          controller: _hSides,
          child: _vertical(
            marked,
            _rows.length,
            colors,
            SingleChildScrollView(
              controller: _hSides,
              scrollDirection: Axis.horizontal,
              // The list itself stays in view: it is moved back by as much as it is scrolled, and the rows move their text.
              child: SizedBox(
                width: size.width + range,
                child: _shifted(
                  range,
                  1,
                  Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: SelectionArea(
                        key: _listKey,
                        child: ListView.builder(
                          controller: _v,
                          itemExtent: _rowH,
                          itemCount: _rows.length,
                          itemBuilder: (context, i) => _sideRow(_rows[i], colors, leftW, rightW, textW, range),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: leftW - _SplitHandle.width / 2,
          top: 0,
          bottom: 0,
          width: _SplitHandle.width,
          child: _SplitHandle(
            color: colors.divider,
            onStart: () => _dragX = leftW,
            onDrag: (dx) => widget.onSplit?.call(splitAt(_dragX += dx), done: false),
            onDone: () => widget.onSplit?.call(splitAt(_dragX), done: true),
            onReset: () => widget.onSplit?.call(0.5, done: true),
          ),
        ),
      ],
    );
  }

  /// Moves [child] sideways by [factor] times the horizontal scroll offset.
  Widget _shifted(double range, double factor, Widget child) => ListenableBuilder(
    listenable: _hSides,
    child: child,
    builder: (_, child) => Transform.translate(offset: Offset(_hSides.hasClients ? _hSides.offset.clamp(0.0, range) * factor : 0, 0), child: child),
  );

  Widget _num(int? n, DiffColors c) => SizedBox(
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

  Widget _text(DiffLine l, _Span? span, DiffColors c) {
    final t = l.text;
    final parts = widget.syntax?[l] ?? const [];
    if (span == null && parts.isEmpty) {
      return Text(_detab(t), style: monoStyle, softWrap: false, overflow: TextOverflow.clip);
    }
    final hl = l.kind == DiffLineKind.added ? c.addWord : c.remWord;
    final (from, to) = span ?? (t.length, t.length);
    // The changed span has a background of its own, so a part that goes past either end of it is cut there.
    final spans = <TextSpan>[];
    var at = 0;
    for (final (end, what) in [...parts, (t.length, Syntax.plain)]) {
      while (at < end) {
        final changed = at >= from && at < to;
        final cut = math.min(end, changed ? to : (at < from ? from : end));
        spans.add(
          TextSpan(
            text: _detab(t.substring(at, cut)),
            style: TextStyle(color: (changed ? c.syntaxChanged : c.syntax)[what], backgroundColor: changed ? hl : null),
          ),
        );
        at = cut;
      }
    }
    return Text.rich(
      TextSpan(style: monoStyle, children: spans),
      softWrap: false,
      overflow: TextOverflow.clip,
    );
  }

  Widget _header(DiffLine l, DiffColors c) {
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

  Widget _unifiedRow(DiffLine l, _Span? span, DiffColors c) {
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
          if (!widget.singleFile) _num(l.oldNo, c),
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

  Widget _sideRow(_Row r, DiffColors c, double leftW, double rightW, double textW, double range) {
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
      return Container(
        width: left ? leftW : rightW,
        color: bg,
        child: l == null
            ? null
            : Row(
                children: [
                  _num(left ? l.oldNo : l.newNo, c),
                  const SizedBox(width: _textGap),
                  Expanded(
                    child: ClipRect(
                      child: _shifted(
                        range,
                        -1,
                        OverflowBox(alignment: Alignment.centerLeft, minWidth: 0, maxWidth: textW, child: _text(l, span, c)),
                      ),
                    ),
                  ),
                ],
              ),
      );
    }

    return Row(children: [side(r.left, r.leftSpan, true), side(r.right, r.rightSpan, false)]);
  }
}

/// Draws where the changes are in the whole file: removed lines on the left of the strip, added ones on the right,
/// so that a changed line shows both.
class _MarksPainter extends CustomPainter {
  static const _minH = 3.0; // a single line in a long file would be too thin to see

  final List<_Mark> marks;
  final int rows;
  final Color removed, added;
  const _MarksPainter(this.marks, this.rows, this.removed, this.added);

  @override
  void paint(Canvas canvas, Size size) {
    const margin = 1.0;
    final lane = size.width / 2 - margin;
    for (final m in marks) {
      final h = math.max(_minH, (m.end - m.start) / rows * size.height);
      final top = math.min(m.start / rows * size.height, size.height - h);
      canvas.drawRect(Rect.fromLTWH(m.added ? size.width / 2 : margin, top, lane, h), Paint()..color = m.added ? added : removed);
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => old.marks != marks || old.rows != rows || old.removed != removed || old.added != added;
}

/// The divider between the two versions: drag it to make one side wider, double-click it to make them even.
class _SplitHandle extends StatefulWidget {
  static const width = 9.0;

  final Color color;
  final VoidCallback onStart;
  final void Function(double dx) onDrag;
  final VoidCallback onDone;
  final VoidCallback onReset;
  const _SplitHandle({required this.color, required this.onStart, required this.onDrag, required this.onDone, required this.onReset});

  @override
  State<_SplitHandle> createState() => _SplitHandleState();
}

class _SplitHandleState extends State<_SplitHandle> {
  bool _hover = false;
  bool _drag = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || _drag;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        key: const ValueKey('diff divider'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) {
          widget.onStart();
          setState(() => _drag = true);
        },
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _drag = false);
          widget.onDone();
        },
        onDoubleTap: widget.onReset,
        child: Center(
          child: Container(width: active ? 3 : 1, color: active ? Theme.of(context).colorScheme.primary : widget.color),
        ),
      ),
    );
  }
}

class DiffColors {
  final Color addBg, remBg, addWord, remWord, addMark, remMark, hunkBg, hunkFg, lineNo, emptyBg, divider;
  final Map<Syntax, Color> syntax, syntaxChanged;
  DiffColors(bool dark, ColorScheme s)
    : syntax = syntaxColors(dark ? Brightness.dark : Brightness.light),
      syntaxChanged = syntaxColors(dark ? Brightness.dark : Brightness.light, changed: true),
      addBg = dark ? const Color(0x2A34C17B) : const Color(0xFFE6F7EC),
      remBg = dark ? const Color(0x2AFF6B6B) : const Color(0xFFFDECEC),
      addWord = dark ? const Color(0x4834C17B) : const Color(0xFFABEBC0),
      remWord = dark ? const Color(0x48FF6B6B) : const Color(0xFFF8B9B9),
      addMark = dark ? const Color(0xFF34C17B) : const Color(0xFF2DA765),
      remMark = dark ? const Color(0xFFFF6B6B) : const Color(0xFFE05252),
      hunkBg = s.primary.withValues(alpha: dark ? 0.12 : 0.07),
      hunkFg = s.primary,
      lineNo = s.outline,
      emptyBg = s.surfaceContainerHighest.withValues(alpha: 0.4),
      divider = s.outlineVariant;
}
