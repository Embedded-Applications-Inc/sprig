import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../files/markdown_file.dart';
import 'theme.dart';

/// A whole Markdown file as formatted text, as GitHub shows it. Tickets and notes use the simpler `MarkdownLite`, which
/// keeps line breaks and can be edited piece by piece.
class MarkdownView extends StatelessWidget {
  final String text;

  /// The file of an image, or null to show its description instead. Images on the web are never fetched, as opening a
  /// file would tell their servers.
  final File? Function(String link) imageFile;

  /// Called for a link that leads out of this file.
  final void Function(String link) onLink;
  const MarkdownView(this.text, {super.key, required this.imageFile, required this.onLink});

  /// Lines wider than this are hard to read.
  static const _maxWidth = 880.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SelectionArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 16, math.max(24, box.maxWidth - _maxWidth), 24),
        child: MarkdownBody(
          data: frontMatterAsCode(text),
          styleSheet: _style(Theme.of(context)),
          fitContent: false,
          imageBuilder: _image,
          blockSyntaxes: const [_BulletList(), _NumberedList()],
          builders: {
            for (final tag in ['h1', 'h2', 'h3', 'h4', 'h5', 'h6']) tag: _HeadingBuilder(),
          },
          onTapLink: (_, link, _) {
            if (link == null) return;
            link.startsWith('#') ? _scrollTo(context, linkedHeading(link)) : onLink(link);
          },
        ),
      ),
    ),
  );

  Widget _image(Uri uri, String? title, String? description) {
    final fallback = Text(description == null || description.isEmpty ? '[image]' : '[$description]');
    final file = imageFile(uri.toString());
    return file == null ? fallback : Image.file(file, errorBuilder: (_, _, _) => fallback);
  }

  /// Scrolls to the first heading with [anchor].
  static void _scrollTo(BuildContext context, String? anchor) {
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      final widget = e.widget;
      if (widget is _Heading && widget.anchor == anchor) {
        found = e;
      } else {
        e.visitChildren(visit);
      }
    }

    context.visitChildElements(visit);
    if (found != null) Scrollable.ensureVisible(found!, duration: const Duration(milliseconds: 200));
  }

  static MarkdownStyleSheet _style(ThemeData theme) {
    final scheme = theme.colorScheme;
    final block = BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6));
    const body = TextStyle(fontSize: 14, height: 1.5);
    TextStyle heading(double size) => TextStyle(fontSize: size, fontWeight: FontWeight.w700, height: 1.3);
    const above = EdgeInsets.only(top: 12);
    return MarkdownStyleSheet(
      p: body,
      listBullet: body,
      tableBody: body,
      tableHead: body.copyWith(fontWeight: FontWeight.w700),
      tableHeadAlign: TextAlign.left,
      tableBorder: TableBorder.all(color: scheme.outlineVariant),
      code: monoStyle.copyWith(backgroundColor: scheme.surfaceContainerHighest),
      codeblockDecoration: block,
      codeblockPadding: const EdgeInsets.all(12),
      blockquote: body.copyWith(color: scheme.onSurfaceVariant),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: scheme.outlineVariant, width: 4)),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      h1: heading(24),
      h2: heading(20),
      h3: heading(17),
      h4: heading(15),
      h5: heading(14),
      h6: heading(14),
      h2Padding: above,
      h3Padding: above,
      h4Padding: above,
      blockSpacing: 12,
    );
  }
}

/// Marks a heading, for links to it to find.
class _Heading extends StatelessWidget {
  final String anchor;
  final Widget child;
  const _Heading(this.anchor, this.child);

  @override
  Widget build(BuildContext context) => child;
}

class _HeadingBuilder extends MarkdownElementBuilder {
  @override
  Widget? wrapBlockWidget(BuildContext context, md.Element element, Widget child) => _Heading(headingAnchor(element.textContent), child);
}

/// With blank lines between the items of a list, the parser puts an item's check box in its first paragraph. The
/// widget only looks for it in the item itself, and would show a bullet instead.
md.Node _withCheckBoxes(md.Node list) {
  for (final item in (list as md.Element).children!.whereType<md.Element>()) {
    final paragraph = item.children?.firstOrNull;
    if (paragraph is! md.Element || paragraph.tag != 'p') continue;
    final box = paragraph.children?.firstOrNull;
    if (box is! md.Element || box.attributes['type'] != 'checkbox') continue;
    paragraph.children!.removeAt(0);
    item.children!.insert(0, box);
  }
  return list;
}

class _BulletList extends md.UnorderedListWithCheckboxSyntax {
  const _BulletList();

  @override
  md.Node parse(md.BlockParser parser) => _withCheckBoxes(super.parse(parser));
}

class _NumberedList extends md.OrderedListWithCheckboxSyntax {
  const _NumberedList();

  @override
  md.Node parse(md.BlockParser parser) => _withCheckBoxes(super.parse(parser));
}
