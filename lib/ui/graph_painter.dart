import 'package:material_ui/material_ui.dart';

import '../graph/lanes.dart';
import 'theme.dart';

const double laneWidth = 14;

class GraphCell extends StatelessWidget {
  final GraphRow row;
  final double height;
  final bool isHead;
  final bool isMerge;
  final bool isWorkingTree;
  const GraphCell({super.key, required this.row, required this.height, this.isHead = false, this.isMerge = false, this.isWorkingTree = false});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(row.width * laneWidth + laneWidth / 2, height),
      painter: _GraphPainter(row, isHead, isMerge, isWorkingTree, Theme.of(context).colorScheme.surface),
    );
  }
}

class _GraphPainter extends CustomPainter {
  final GraphRow row;
  final bool isHead, isMerge, isWorkingTree;
  final Color bg;
  _GraphPainter(this.row, this.isHead, this.isMerge, this.isWorkingTree, this.bg);

  double _x(int col) => laneWidth / 2 + col * laneWidth + 2;

  double _y(Edge e, double h) => switch (e) {
    Edge.top => 0,
    Edge.mid => h / 2,
    Edge.bottom => h,
  };

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final paint = Paint()
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    for (final l in row.lines) {
      paint.color = laneColor(l.color);
      final x1 = _x(l.fromCol), y1 = _y(l.fromY, h);
      final x2 = _x(l.toCol), y2 = _y(l.toY, h);
      if (x1 == x2) {
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), paint);
      } else {
        // Smooth S-curve between lanes.
        final path = Path()
          ..moveTo(x1, y1)
          ..cubicTo(x1, (y1 + y2) / 2, x2, (y1 + y2) / 2, x2, y2);
        canvas.drawPath(path, paint);
      }
    }

    final c = Offset(_x(row.nodeCol), h / 2);
    final color = laneColor(row.nodeColor);
    if (isWorkingTree) {
      final dash = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      canvas.drawCircle(c, 5, Paint()..color = bg);
      canvas.drawCircle(c, 5, dash);
      return;
    }
    final r = isHead ? 5.5 : 4.5;
    if (isHead) {
      canvas.drawCircle(c, r + 3, Paint()..color = color.withValues(alpha: 0.25));
    }
    if (isMerge) {
      canvas.drawCircle(c, r - 0.5, Paint()..color = bg);
      canvas.drawCircle(
        c,
        r - 0.5,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2,
      );
    } else {
      canvas.drawCircle(c, r, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _GraphPainter old) => old.row != row || old.isHead != isHead || old.bg != bg || old.isMerge != isMerge;
}
