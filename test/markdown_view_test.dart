import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/files/file_browser.dart';
import 'package:sprig/files/file_contents.dart';
import 'package:sprig/files/file_tree.dart';
import 'package:sprig/files/markdown_file.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/notes/markdown_blocks.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/tickets/models.dart';
import 'package:sprig/ui/diff_view.dart';
import 'package:sprig/ui/file_view.dart';
import 'package:sprig/ui/markdown_view.dart';
import 'package:sprig/ui/theme.dart';
import 'package:sprig/ui/ticket_chip.dart';

void main() {
  test('Markdown is known by its name', () {
    expect(['README.md', 'docs/A.MD', 'b.markdown'].every(isMarkdown), isTrue);
    expect(['md', 'a.md.txt', 'a.dart', 'x.md/file'].any(isMarkdown), isFalse);
  });

  test('links lead to files in the repository, or nowhere', () {
    expect(linkedPath('README.md', 'docs/guide.md'), 'docs/guide.md');
    expect(linkedPath('docs/guide.md', '../README.md#install'), 'README.md');
    expect(linkedPath('docs/guide.md', './my%20file.md?raw=1'), 'docs/my file.md');
    expect(linkedPath('docs/guide.md', '/LICENSE'), 'LICENSE');
    expect(linkedPath('README.md', '/../secret'), 'secret', reason: 'there is nothing above the root');
    for (final out in ['../secret', '//server/share/a.png', 'https://x.org/a.md', 'file:///C:/a.exe', 'C:/a.exe', '#here', '', 'a%FF']) {
      expect(linkedPath('README.md', out), isNull, reason: out);
    }
  });

  test('a link can name a heading', () {
    expect(linkedHeading('#The-End'), 'the-end');
    expect(linkedHeading('#%C3%BCber'), 'über');
    expect(['#', 'a.md', '#%FF'].map(linkedHeading), everyElement(isNull));
    expect(linkedHeading('#50%'), '50%');
  });

  test('only web and mail links leave the app', () {
    expect(['https://x.org', 'http://x.org', 'mailto:a@x.org'].every(isWebLink), isTrue);
    expect(['file:///C:/a.exe', 'C:/a.exe', 'ms-settings:', 'javascript:x', 'a.md'].any(isWebLink), isFalse);
  });

  test('headings are named as on GitHub', () {
    expect(headingAnchor('Releasing from Sprig'), 'releasing-from-sprig');
    expect(headingAnchor("What's new? (v1.2)"), 'whats-new-v12');
    expect(headingAnchor('Über_uns & mehr'), 'über_uns--mehr');
  });

  test('settings at the start of a file are shown as code', () {
    expect(frontMatterAsCode('---\nid: T-1\n---\n# Title'), '```yaml\nid: T-1\n```\n\n# Title');
    expect(frontMatterAsCode('# Title\n\n---\n\ntext\n---\n'), '# Title\n\n---\n\ntext\n---\n');
  });

  group('the view', () {
    Future<List<String>> show(WidgetTester tester, String text, {List<String>? images}) async {
      tester.view.physicalSize = const Size(1000, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final followed = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            body: MarkdownView(
              text,
              imageFile: (link) {
                images?.add(link);
                return null;
              },
              onLink: followed.add,
            ),
          ),
        ),
      );
      return followed;
    }

    /// Clicks the link [label], which is part of a longer text.
    Future<void> click(WidgetTester tester, String label) async {
      TapGestureRecognizer? link;
      for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
        text.text.visitChildren((s) {
          if (s is TextSpan && s.text == label && s.recognizer is TapGestureRecognizer) link = s.recognizer! as TapGestureRecognizer;
          return link == null;
        });
      }
      link!.onTap!();
      await tester.pumpAndSettle();
    }

    testWidgets('tables, nested lists and wrapped lines are laid out', (tester) async {
      await show(tester, 'one\ntwo\n\n| Key | Action |\n| --- | --- |\n| `F5` | Refresh |\n\n- a\n  - b\n');
      expect(find.text('one two', findRichText: true), findsOneWidget);
      expect(find.byType(Table), findsOneWidget);
      double left(String s) => tester.getTopLeft(find.text(s, findRichText: true)).dx;
      expect(left('b'), greaterThan(left('a')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('check boxes show in lists with and without blank lines', (tester) async {
      for (final list in ['- [x] one\n- [ ] two\n- three\n', '- [x] one\n\n- [ ] two\n\n- three\n', '1. [x] one\n\n2. [ ] two\n']) {
        await show(tester, list);
        expect(find.byIcon(Icons.check_box), findsOneWidget, reason: list);
        expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget, reason: list);
        expect(find.text('one', findRichText: true), findsOneWidget, reason: list);
      }
    });

    testWidgets('an image that is not in the repository is replaced by its description', (tester) async {
      final asked = <String>[];
      await show(tester, '![build status](https://x.org/badge.svg) and ![](gone.png)', images: asked);
      expect(asked, ['https://x.org/badge.svg', 'gone.png']);
      expect(find.byType(Image), findsNothing);
      expect(find.text('[build status]'), findsOneWidget);
      expect(find.text('[image]'), findsOneWidget);
    });

    testWidgets('a link to a heading scrolls to it, any other is passed on', (tester) async {
      final followed = await show(tester, 'See [below](#the-end) and [guide](docs/guide.md).\n\n${'filler\n\n' * 60}## The end\n\n${'more\n\n' * 60}');
      final heading = find.text('The end', findRichText: true);
      expect(tester.getTopLeft(heading).dy, greaterThan(400));
      await click(tester, 'below');
      expect(tester.getTopLeft(heading).dy, inInclusiveRange(0, 40));
      await click(tester, 'guide');
      expect(followed, ['docs/guide.md']);
    });
  });

  group('what people write', () {
    Future<void> show(WidgetTester tester, Widget text) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(body: SingleChildScrollView(child: text)),
      ),
    );

    testWidgets('line breaks are kept, and HTML is shown as typed', (tester) async {
      await show(tester, const MarkdownText('one\ntwo\n\n- a\n  b\n\n<details>\nlong <b>log</b>\n</details>\n\nuse <T> here'));
      expect(find.text('one\ntwo'), findsOneWidget);
      expect(find.text('a\nb'), findsOneWidget);
      expect(find.text('<details>\nlong <b>log</b>\n</details>'), findsOneWidget);
      expect(find.text('use <T> here'), findsOneWidget);
    });

    testWidgets('a check box is level with its text', (tester) async {
      for (final isFile in [true, false]) {
        await show(tester, MarkdownText('- [x] task\n- point', isFile: isFile));
        final box = tester.getCenter(find.byIcon(Icons.check_box)), text = tester.getCenter(find.text('task'));
        expect(box.dy, closeTo(text.dy, 1.5));
        expect(box.dx, closeTo(tester.getCenter(find.text('•')).dx, 3));
      }
    });

    testWidgets('a check box calls what it stands for now, not when it was first drawn', (tester) async {
      final calls = <String>[];
      await show(tester, MarkdownText('- [ ] task', onCheck: () => calls.add('before')));
      await show(tester, MarkdownText('- [ ] task', onCheck: () => calls.add('after')));
      await tester.tap(find.byIcon(Icons.check_box_outline_blank));
      expect(calls, ['after']);
    });

    testWidgets('ticket ids are chips in the line, except in code', (tester) async {
      final dir = Directory.systemTemp.createTempSync('sprig_chips');
      addTearDown(() => dir.deleteSync(recursive: true));
      final c = RepoController(GitRepository(dir.path));
      addTearDown(c.dispose);
      Ticket ticket(String id, TicketStatus status) => Ticket(id: id, title: 'Title of $id', status: status, created: DateTime(2026));
      void set(TicketStatus status) {
        c.tickets = [ticket('T-1', status), ticket('T-2', TicketStatus.done)];
        c.ticketsById = {for (final t in c.tickets) t.id: t};
      }

      set(TicketStatus.open);
      const text = '## About T-1\n\nSee t-2, **T-1** and T-9, not `T-1` or SPRINT-1.\n\n- after T-2\n\n| a |\n| - |\n| T-1 |';
      await show(tester, ticketMarkdown(c, text));
      expect(tester.widgetList<TicketChip>(find.byType(TicketChip)).map((chip) => chip.label), ['T-1', 't-2', 'T-1', 'T-2', 'T-1']);
      // The line goes on after a chip: it is all one text.
      final line = tester.widgetList<RichText>(find.byType(RichText)).map((t) => t.text.toPlainText()).firstWhere((t) => t.startsWith('See'));
      expect(line, 'See \uFFFC, \uFFFC and T-9, not T-1 or SPRINT-1.');

      Color? color() => tester.widget<Icon>(find.descendant(of: find.byType(TicketChip).first, matching: find.byType(Icon))).color;
      expect(color(), ticketStatusStyle(TicketStatus.open).color);
      set(TicketStatus.done);
      await show(tester, ticketMarkdown(c, text));
      expect(color(), ticketStatusStyle(TicketStatus.done).color);

      await tester.tap(find.byType(TicketChip).first);
      expect(c.selectedTicket?.id, 'T-1');
    });

    testWidgets('a piece of the notes looks the same by itself', (tester) async {
      final blocks = splitBlocks('- a\n    - [x] nested\n      more\n\n[1]: https://x.org\n');
      expect(blocks.map((b) => b.indent), [0, 4, 0]);
      await show(tester, Column(children: [for (final b in blocks) MarkdownText(b.alone)]));
      expect(find.byIcon(Icons.check_box), findsOneWidget);
      expect(find.text('nested\nmore'), findsOneWidget);
      expect(find.text('[1]: https://x.org'), findsOneWidget);
    });
  });

  testWidgets('the Files view shows Markdown formatted, its source on request, and follows links', (tester) async {
    final dir = Directory.systemTemp.createTempSync('sprig_md');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory('${dir.path}/docs').createSync();
    File('${dir.path}/docs/guide.md').writeAsStringSync('# The guide\n');
    final c = RepoController(GitRepository(dir.path));
    addTearDown(c.dispose);
    final messages = <String>[];
    c.onMessage = (m, {isError = false}) => messages.add(m);
    final b = c.browser
      ..tree = FileTree(['README.md', 'docs/guide.md'])
      ..selected = 'README.md'
      ..contents = FileContents.of(File('${dir.path}/docs/guide.md').readAsBytesSync());

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FileView(c: c))));
    expect(find.text('The guide', findRichText: true), findsOneWidget);
    expect(find.byType(DiffView), findsNothing);
    await tester.tap(find.byTooltip('Show the source'));
    await tester.pump();
    expect(find.text('# The guide'), findsOneWidget);
    await tester.tap(find.byTooltip('Show formatted'));
    await tester.pump();

    // A very long file is shown as it is written.
    b.contents = FileContents.of(utf8.encode('text\n' * (FileBrowser.maxFormattedLines + 1)));
    b.setFilter('');
    await tester.pump();
    expect(find.byType(DiffView), findsOneWidget);
    expect(find.byTooltip('Show the source'), findsNothing);
    b.contents = FileContents.of(utf8.encode('short'));
    b.setFilter('');
    await tester.pump();

    final follow = tester.widget<MarkdownView>(find.byType(MarkdownView)).onLink;
    follow('gone.md');
    follow('file:///C:/a.exe');
    expect(messages, ['No such file here: gone.md', 'No such file here: file:///C:/a.exe']);
    await tester.runAsync(() async {
      follow('docs/guide.md');
      await Future.delayed(const Duration(milliseconds: 200));
    });
    expect(b.selected, 'docs/guide.md');
    expect(b.rows.map((r) => r.path), ['docs', 'docs/guide.md', 'README.md']);
  });
}
