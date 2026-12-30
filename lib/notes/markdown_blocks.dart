final _headingLine = RegExp(r'^(#{1,6})\s+(.*)$');

/// Groups: indent, bullet or number, check mark (if there is a check box), text.
final itemLine = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(?:\[([ xX])\]\s+)?(.*)$');
final _quoteLine = RegExp(r'^>\s?(.*)$');

/// A link's address on a line of its own, as in `[1]: https://…`.
final _linkDefinition = RegExp(r'^ {0,3}\[[^\]]+\]:\s*\S');

bool _isFence(String line) => line.trimLeft().startsWith('```');

/// Whether [line] carries on the list item above it: indented text that starts nothing of its own.
bool _continuesItem(String line) =>
    line.trim().isNotEmpty && line.startsWith(RegExp(r'\s')) && !_isFence(line) && !itemLine.hasMatch(line);

/// A piece of a Markdown text that is shown and edited on its own: a heading, a list item, a quote, a code block or a
/// paragraph. The blank lines between pieces belong to none.
class MarkdownBlock {
  /// Where the piece is in the text; [end] is before its last line break.
  final int start, end;
  final String source;
  const MarkdownBlock(this.start, this.end, this.source);

  /// The list item's marker, or null for anything else.
  Match? get item => itemLine.firstMatch(source.split('\n').first);

  /// How many spaces a nested list item is indented by.
  int get indent => item?[1]!.replaceAll('\t', '  ').length ?? 0;

  /// The Markdown that shows this piece by itself. A nested item goes without its [indent], as it would be code without
  /// the item it is in. A link definition is made code, as it would show nothing.
  String get alone {
    if (_linkDefinition.hasMatch(source)) return '```\n$source\n```';
    final space = item?[1] ?? '';
    return source.split('\n').map((l) => l.startsWith(space) ? l.substring(space.length) : l).join('\n');
  }
}

/// The pieces of [text], whose line breaks are `\n`.
List<MarkdownBlock> splitBlocks(String text) {
  final lines = text.split('\n');
  final out = <MarkdownBlock>[];
  var at = 0;
  for (var i = 0; i < lines.length;) {
    final count = lines[i].trim().isEmpty ? 1 : _blockLength(lines, i);
    final source = lines.sublist(i, i + count).join('\n');
    if (source.trim().isNotEmpty) out.add(MarkdownBlock(at, at + source.length, source));
    at += source.length + 1;
    i += count;
  }
  return out;
}

/// How many lines the piece starting at line [i] has.
int _blockLength(List<String> lines, int i) {
  int upTo(bool Function(String line) belongs) {
    var end = i + 1;
    while (end < lines.length && belongs(lines[end])) {
      end++;
    }
    return end - i;
  }

  final first = lines[i];
  if (_isFence(first)) {
    final close = lines.indexWhere(_isFence, i + 1);
    return (close < 0 ? lines.length : close + 1) - i;
  }
  if (_headingLine.hasMatch(first)) return 1;
  if (itemLine.hasMatch(first)) return upTo(_continuesItem);
  if (_quoteLine.hasMatch(first)) return upTo(_quoteLine.hasMatch);
  return upTo((l) => l.trim().isNotEmpty && !_isFence(l) && !_headingLine.hasMatch(l) && !itemLine.hasMatch(l) && !_quoteLine.hasMatch(l));
}

/// Whether [source] has nothing worth keeping: it is blank, or a list marker without text.
bool isBlankBlock(String source) => RegExp(r'^\s*(([-*+]|\d+[.)])(\s+\[[ xX]\])?)?\s*$').hasMatch(source);

/// What an item after [item] starts with: the same indent and kind of marker, the next number, and an empty check box
/// if [item] has a check box.
String nextItemMarker(Match item) {
  final marker = item[2]!;
  final number = int.tryParse(marker.substring(0, marker.length - 1));
  final next = number == null ? marker : '${number + 1}${marker[marker.length - 1]}';
  return '${item[1]}$next ${item[3] == null ? '' : '[ ] '}';
}

/// Where an item that follows the one at [index] goes: after the items nested in it.
int endOfItem(List<MarkdownBlock> blocks, int index) {
  final indent = blocks[index].item![1]!.length;
  var last = index;
  while (last + 1 < blocks.length && (blocks[last + 1].item?[1]?.length ?? 0) > indent) {
    last++;
  }
  return blocks[last].end;
}

/// [text] with the check box of the item [block] ticked or cleared.
String toggleCheck(String text, MarkdownBlock block) {
  final item = block.item;
  if (item == null || item[3] == null) return text;
  // The box is the first "[" after the marker.
  final mark = block.start + block.source.indexOf('[', item[1]!.length + item[2]!.length) + 1;
  return text.replaceRange(mark, mark + 1, item[3] == ' ' ? 'x' : ' ');
}

/// [text] without the piece from [start] to [end], its line break, and one of the blank lines it leaves side by side.
String removeBlock(String text, int start, int end) {
  var before = text.substring(0, start);
  var after = text.substring(end);
  if (after.startsWith('\n')) after = after.substring(1);
  if ((before.isEmpty || before.endsWith('\n\n')) && after.startsWith('\n')) after = after.substring(1);
  if (after.isEmpty && before.endsWith('\n\n')) before = before.substring(0, before.length - 1);
  return before + after;
}
