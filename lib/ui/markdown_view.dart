import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../files/markdown_file.dart';
import 'diagram_view.dart';
import 'launch.dart';
import 'theme.dart';

/// A whole Markdown file on a page of its own.
class MarkdownView extends StatelessWidget {
  final String text;

  /// See [MarkdownText].
  final File? Function(String link) imageFile;
  final void Function(String link) onLink;
  const MarkdownView(this.text, {super.key, required this.imageFile, required this.onLink});

  /// Lines wider than this are hard to read.
  static const _maxWidth = 880.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SelectionArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 16, math.max(24, box.maxWidth - _maxWidth), 24),
        child: MarkdownText(frontMatterAsCode(text), isFile: true, imageFile: imageFile, onLink: onLink),
      ),
    ),
  );
}

/// Words to draw as something else, such as the ids of tickets as chips: what they look like, and the widget for one,
/// or null to leave it as text.
typedef MarkdownChips = ({RegExp pattern, Widget? Function(String word) chip});

/// Markdown as formatted text, everywhere in the app.
///
/// What people write in a ticket, a comment or a note is shown closer to how they typed it than a file is: line breaks
/// are kept, HTML is shown as text, and headings are smaller.
class MarkdownText extends StatelessWidget {
  final String text;
  final bool isFile;

  /// The file of an image, or null to show its description instead. Images on the web are never fetched, as showing the
  /// text would tell their servers.
  final File? Function(String link)? imageFile;

  /// Called for a link that leads out of the text. Without it, links to the web open in the browser.
  final void Function(String link)? onLink;

  /// Called when a check box is clicked, if they can be.
  final VoidCallback? onCheck;

  /// Read when the text is laid out. Give this widget another key when they change.
  final MarkdownChips? chips;
  const MarkdownText(this.text, {super.key, this.isFile = false, this.imageFile, this.onLink, this.onCheck, this.chips});

  @override
  Widget build(BuildContext context) => MarkdownBody(
    data: text,
    styleSheet: _style(Theme.of(context)),
    fitContent: false,
    softLineBreak: !isFile,
    imageBuilder: _image,
    checkboxBuilder: _CheckBox.new,
    blockSyntaxes: [const _BulletList(), const _NumberedList(), if (!isFile) const _HtmlAsText()],
    inlineSyntaxes: [if (chips != null) _ChipSyntax(chips!)],
    builders: {
      for (final tag in ['h1', 'h2', 'h3', 'h4', 'h5', 'h6']) tag: _HeadingBuilder(),
      'pre': _CodeBuilder(),
      if (chips != null) _ChipSyntax.tag: _ChipBuilder(chips!),
    },
    onTapLink: (_, link, _) {
      if (link == null) return;
      if (link.startsWith('#')) {
        _scrollTo(context, linkedHeading(link));
      } else if (onLink != null) {
        onLink!(link);
      } else if (isWebLink(link)) {
        launch(link);
      }
    },
  );

  Widget _image(Uri uri, String? title, String? description) {
    final fallback = Text(description == null || description.isEmpty ? '[image]' : '[$description]');
    final file = imageFile?.call(uri.toString());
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

  TextStyle get _body => isFile ? const TextStyle(fontSize: 14, height: 1.5) : const TextStyle(fontSize: 13.5, height: 1.4);

  MarkdownStyleSheet _style(ThemeData theme) {
    final scheme = theme.colorScheme;
    final block = BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6));
    final body = _body;
    TextStyle heading(double size) => TextStyle(fontSize: size, fontWeight: FontWeight.w700, height: 1.3);
    final above = EdgeInsets.only(top: isFile ? 12 : 4);
    return MarkdownStyleSheet(
      p: body,
      listBullet: body,
      tableBody: body,
      tableHead: body.copyWith(fontWeight: FontWeight.w700),
      tableHeadAlign: TextAlign.left,
      tableBorder: TableBorder.all(color: scheme.outlineVariant),
      code: monoStyle.copyWith(backgroundColor: scheme.surfaceContainerHighest),
      codeblockDecoration: block,
      codeblockPadding: EdgeInsets.all(isFile ? 12 : 8),
      blockquote: body.copyWith(color: scheme.onSurfaceVariant),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: scheme.outlineVariant, width: 4)),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      h1: heading(isFile ? 24 : 17),
      h2: heading(isFile ? 20 : 15.5),
      h3: heading(isFile ? 17 : 14),
      h4: heading(isFile ? 15 : 14),
      h5: heading(14),
      h6: heading(14),
      h2Padding: above,
      h3Padding: above,
      h4Padding: above,
      blockSpacing: isFile ? 12 : 6,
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

/// Draws a code block marked `mermaid` as a diagram.
class _CodeBuilder extends MarkdownElementBuilder {
  @override
  Widget? wrapBlockWidget(BuildContext context, md.Element element, Widget child) {
    final code = element.children?.firstOrNull;
    final isDiagram = code is md.Element && code.attributes['class']?.toLowerCase() == 'language-mermaid';
    return isDiagram ? DiagramView(source: code.textContent, code: child) : child;
  }
}

class _CheckBox extends StatelessWidget {
  final bool done;
  const _CheckBox(this.done);

  @override
  Widget build(BuildContext context) {
    // The text is laid out once, but where it is in the notes can change after that. So the click looks up what to call.
    MarkdownText text() => context.findAncestorWidgetOfExactType<MarkdownText>()!;
    final scheme = Theme.of(context).colorScheme;
    final icon = Icon(done ? Icons.check_box : Icons.check_box_outline_blank, size: 16, color: done ? scheme.primary : scheme.outline);
    // In a line of text, as the item is lined up with that.
    Widget inLine(Widget box) => Text.rich(
      TextSpan(children: [WidgetSpan(alignment: PlaceholderAlignment.middle, child: box)]),
      style: text()._body,
      textAlign: TextAlign.center,
    );
    if (text().onCheck == null) return inLine(icon);
    return inLine(
      Semantics(
        checked: done,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => text().onCheck?.call(), child: icon),
        ),
      ),
    );
  }
}

/// Shows a block of HTML as it is written; the widget leaves it out.
class _HtmlAsText extends md.HtmlBlockSyntax {
  const _HtmlAsText();

  @override
  md.Node parse(md.BlockParser parser) => md.Element('p', [md.Text(super.parse(parser).textContent.trim())]);
}

class _ChipSyntax extends md.InlineSyntax {
  static const tag = 'chip';

  final MarkdownChips chips;
  _ChipSyntax(this.chips) : super(chips.pattern.pattern, caseSensitive: chips.pattern.isCaseSensitive);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final word = match[0]!;
    parser.addNode(chips.chip(word) == null ? md.Text(word) : md.Element.text(tag, word));
    return true;
  }
}

class _ChipBuilder extends MarkdownElementBuilder {
  final MarkdownChips chips;
  _ChipBuilder(this.chips);

  /// As a piece of text, so that the line goes on after it.
  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) => Text.rich(
    TextSpan(
      children: [WidgetSpan(alignment: PlaceholderAlignment.middle, child: chips.chip(element.textContent)!)],
    ),
  );
}
