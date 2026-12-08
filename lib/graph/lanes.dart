import '../git/models.dart';

/// Where a graph line segment starts or ends vertically within a row.
enum Edge { top, mid, bottom }

class GraphLine {
  final int fromCol;
  final Edge fromY;
  final int toCol;
  final Edge toY;
  final int color;
  const GraphLine(this.fromCol, this.fromY, this.toCol, this.toY, this.color);
}

class GraphRow {
  final int nodeCol;
  final int nodeColor;
  final List<GraphLine> lines;
  final int width; // number of columns used by this row
  const GraphRow(this.nodeCol, this.nodeColor, this.lines, this.width);
}

/// Assigns commits (in topological order, newest first) to lanes and returns
/// per-row drawing instructions. Lanes are kept stable between rows so lines
/// are straight; freed slots are reused by new branches.
List<GraphRow> computeGraph(List<Commit> commits) {
  final lanes = <String?>[]; // the commit hash each lane is waiting for
  final colors = <int>[];
  var nextColor = 0;
  final rows = <GraphRow>[];

  int freeSlot() {
    final i = lanes.indexOf(null);
    if (i >= 0) return i;
    lanes.add(null);
    colors.add(0);
    return lanes.length - 1;
  }

  for (final c in commits) {
    final before = List<String?>.from(lanes);
    final beforeColors = List<int>.from(colors);

    var col = lanes.indexOf(c.hash);
    if (col < 0) {
      col = freeSlot();
      colors[col] = nextColor++;
    }
    final nodeColor = colors[col];

    // Any other lanes waiting for this commit merge into the node.
    for (var j = 0; j < lanes.length; j++) {
      if (j != col && lanes[j] == c.hash) lanes[j] = null;
    }

    // Parents: the first parent continues this lane, others get their own.
    final parentCols = <int>[];
    lanes[col] = null;
    for (var pi = 0; pi < c.parents.length; pi++) {
      final ph = c.parents[pi];
      final existing = lanes.indexOf(ph);
      if (existing >= 0) {
        parentCols.add(existing);
      } else if (pi == 0) {
        lanes[col] = ph;
        parentCols.add(col);
      } else {
        final s = freeSlot();
        lanes[s] = ph;
        colors[s] = nextColor++;
        parentCols.add(s);
      }
    }

    final lines = <GraphLine>[];
    for (var j = 0; j < before.length; j++) {
      final h = before[j];
      if (h == null) continue;
      if (h == c.hash) {
        lines.add(GraphLine(j, Edge.top, col, Edge.mid, j == col ? nodeColor : beforeColors[j]));
      } else {
        lines.add(GraphLine(j, Edge.top, j, Edge.bottom, beforeColors[j]));
      }
    }
    for (final pc in parentCols) {
      lines.add(GraphLine(col, Edge.mid, pc, Edge.bottom, colors[pc]));
    }

    while (lanes.isNotEmpty && lanes.last == null) {
      lanes.removeLast();
      colors.removeLast();
    }

    var width = col + 1;
    for (final l in lines) {
      if (l.fromCol + 1 > width) width = l.fromCol + 1;
      if (l.toCol + 1 > width) width = l.toCol + 1;
    }
    rows.add(GraphRow(col, nodeColor, lines, width));
  }
  return rows;
}
