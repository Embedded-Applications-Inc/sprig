import 'package:material_ui/material_ui.dart';

/// Two panes with a draggable divider. [initial] is the fraction given to [first].
class SplitPane extends StatefulWidget {
  final Axis axis;
  final Widget first;
  final Widget second;
  final double initial;
  final double minFirst;
  final double minSecond;
  const SplitPane({
    super.key,
    required this.axis,
    required this.first,
    required this.second,
    this.initial = 0.5,
    this.minFirst = 120,
    this.minSecond = 120,
  });

  @override
  State<SplitPane> createState() => _SplitPaneState();
}

class _SplitPaneState extends State<SplitPane> {
  late double _frac = widget.initial;
  bool _hover = false;
  bool _drag = false;

  @override
  Widget build(BuildContext context) {
    final horizontal = widget.axis == Axis.horizontal;
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, c) {
        final total = horizontal ? c.maxWidth : c.maxHeight;
        const handle = 6.0;
        final avail = (total - handle).clamp(0.0, double.infinity);
        var firstSize = avail * _frac;
        final maxFirst = (avail - widget.minSecond).clamp(0.0, avail);
        final minFirst = widget.minFirst.clamp(0.0, maxFirst);
        firstSize = firstSize.clamp(minFirst, maxFirst);

        final divider = MouseRegion(
          cursor: horizontal ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => setState(() => _drag = true),
            onPanEnd: (_) => setState(() => _drag = false),
            onPanUpdate: (d) {
              if (avail <= 0) return;
              setState(() {
                final delta = horizontal ? d.delta.dx : d.delta.dy;
                _frac = ((firstSize + delta) / avail).clamp(0.0, 1.0);
              });
            },
            child: SizedBox(
              width: horizontal ? handle : null,
              height: horizontal ? null : handle,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: horizontal ? (_hover || _drag ? 3 : 1) : null,
                  height: horizontal ? null : (_hover || _drag ? 3 : 1),
                  color: _hover || _drag ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
            ),
          ),
        );

        final children = [
          SizedBox(width: horizontal ? firstSize : null, height: horizontal ? null : firstSize, child: widget.first),
          divider,
          Expanded(child: widget.second),
        ];
        return horizontal ? Row(children: children) : Column(children: children);
      },
    );
  }
}
