import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/notes/markdown_blocks.dart';
import 'package:sprig/notes/notes_file.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/notes_dialog.dart';
import 'package:sprig/ui/theme.dart';

const _doc = '''
# TODO

Some **ideas** for
the next release.

- [ ] First
  carried on
  - [x] Nested
* [ ] Second
1) Numbered

> quoted
> twice

```
- [ ] not an item

# not a heading
```
| a | b |
|---|---|
''';

/// TODO.md: splitting it into pieces, saving it without touching the rest, and the window that edits it.
void main() {
  group('pieces', () {
    test('each heading, item, quote, code block and paragraph is one', () {
      final blocks = splitBlocks(_doc);
      expect(
        [for (final b in blocks) b.source],
        [
          '# TODO',
          'Some **ideas** for\nthe next release.',
          '- [ ] First\n  carried on',
          '  - [x] Nested',
          '* [ ] Second',
          '1) Numbered',
          '> quoted\n> twice',
          '```\n- [ ] not an item\n\n# not a heading\n```',
          '| a | b |\n|---|---|',
        ],
      );
      for (final b in blocks) {
        expect(_doc.substring(b.start, b.end), b.source);
      }
    });

    test('odd texts split without losing anything', () {
      for (final s in ['', '\n\n', 'a', '```\nnever closed\n\n', '-', '- ', '   \n x', '- a\n\n\n- b\n']) {
        final rest = StringBuffer();
        var at = 0;
        for (final b in splitBlocks(s)) {
          expect(s.substring(b.start, b.end), b.source);
          rest.write(s.substring(at, b.start));
          at = b.end;
        }
        rest.write(s.substring(at));
        expect('$rest'.trim(), isEmpty, reason: jsonEncode(s));
      }
    });

    test('a check changes one character', () {
      final blocks = splitBlocks(_doc);
      expect(toggleCheck(_doc, blocks[2]), _doc.replaceFirst('- [ ] First', '- [x] First'));
      expect(toggleCheck(_doc, blocks[3]), _doc.replaceFirst('- [x] Nested', '- [ ] Nested'));
      expect(toggleCheck(_doc, blocks[0]), _doc);
    });

    test('the next item continues the list, after nested items', () {
      String next(String s) => nextItemMarker(splitBlocks(s).first.item!);
      expect(next('- [x] a'), '- [ ] ');
      expect(next('  * a'), '  * ');
      expect(next('9. a'), '10. ');
      expect(next('1) a'), '2) ');
      final blocks = splitBlocks(_doc);
      expect(endOfItem(blocks, 2), blocks[3].end);
      expect(endOfItem(blocks, 4), blocks[4].end);
    });

    test('removing a piece leaves one blank line', () {
      String without(String s, int i) {
        final b = splitBlocks(s)[i];
        return removeBlock(s, b.start, b.end);
      }

      expect(without('a\n\nb\n\nc\n', 1), 'a\n\nc\n');
      expect(without('- a\n- b\n- c\n', 1), '- a\n- c\n');
      expect(without('# a\n\nb\n', 0), 'b\n');
      expect(without('a\n\nb\n', 1), 'a\n');
      expect(without('- a\n- b', 1), '- a\n');
      expect(without('a', 0), '');
    });
  });

  group('file', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('sprig_notes'));
    tearDown(() => dir.deleteSync(recursive: true));
    File file([String name = 'TODO.md']) => File(p.join(dir.path, name));

    test('line endings, also mixed ones, and the byte order mark are kept', () {
      file().writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('# Größe\r\n\r\n- a\r\n- b\n- c')]);
      final f = NotesFile.of(dir.path);
      expect(f.read(), '# Größe\n\n- a\n- b\n- c');
      f.save('# Größe\n\n- a\n- new\n- b\n- c');
      expect(file().readAsBytesSync(), [0xEF, 0xBB, 0xBF, ...utf8.encode('# Größe\r\n\r\n- a\r\n- new\r\n- b\n- c')]);
      f.save('# Größe\n');
      expect(file().readAsBytesSync(), [0xEF, 0xBB, 0xBF, ...utf8.encode('# Größe\r\n')]);
    });

    test('a file with Unix line endings stays that way', () {
      expect(keepLineEndings('a\nb\n', 'a\nc\nb\n'), 'a\nc\nb\n');
      expect(keepLineEndings('', 'a\n'), 'a\n');
    });

    test('a change by another program is not overwritten unasked', () {
      final f = NotesFile.of(dir.path)..read();
      expect(f.exists, isFalse);
      file().writeAsStringSync('theirs');
      expect(() => f.save('mine'), throwsA(isA<NotesChangedException>()));
      expect(file().readAsStringSync(), 'theirs');
      f.save('mine', overwrite: true);
      expect(file().readAsStringSync(), 'mine');
      file().deleteSync();
      expect(() => f.save('again'), throwsA(isA<NotesChangedException>()));
    });

    test('a file in another encoding is refused, and another spelling is found', () {
      file('todo.md').writeAsBytesSync([0xFF, 0xFE, 0x41, 0x00]);
      final f = NotesFile.of(dir.path);
      expect(f.read, throwsFormatException);
      expect(f.exists, isFalse);
      expect(f.name.toLowerCase(), 'todo.md');
      expect(dir.listSync(), hasLength(1));
    });

    test('the nearest notes above a repository are found, not its own', () {
      final repo = Directory(p.join(dir.path, 'group', 'repo'))..createSync(recursive: true);
      File(p.join(repo.path, 'TODO.md')).writeAsStringSync('own');
      file().writeAsStringSync('far');
      expect(NotesFile.findAbove(repo.path), file().path);
      final near = File(p.join(dir.path, 'group', 'TODO.md'))..writeAsStringSync('near');
      expect(NotesFile.findAbove(repo.path), near.path);
    });
  });

  group('window', () {
    late Directory dir;
    late RepoController c;

    /// The repository is a folder in [dir], so that notes above it stay in the test's own folder.
    String repoPath() => p.join(dir.path, 'repo');
    File file() => File(p.join(repoPath(), 'TODO.md'));
    String saved() => file().readAsStringSync();

    setUp(() {
      dir = Directory.systemTemp.createTempSync('sprig_notes');
      Directory(repoPath()).createSync();
      c = RepoController(GitRepository(repoPath()));
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() {
      c.dispose();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // A git process may still be winding down.
      }
    });

    Future<void> open(WidgetTester tester, [String? text]) async {
      if (text != null) file().writeAsStringSync(text);
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Builder(
            builder: (context) => TextButton(onPressed: () => NotesDialog.show(context, c), child: const Text('open')),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    TextField field(WidgetTester tester) => tester.widget(find.byType(TextField));

    testWidgets('a click on a piece edits its Markdown, and a click elsewhere saves it', (tester) async {
      await open(tester, _doc);
      expect(find.byType(TextField), findsNothing);
      await tap(tester, find.text('Some ideas for\nthe next release.'));
      expect(field(tester).controller!.text, 'Some **ideas** for\nthe next release.');
      expect(field(tester).focusNode!.hasFocus, isTrue);

      await tester.enterText(find.byType(TextField), 'Other ideas.\n\nIn two paragraphs.');
      // The next piece has moved by then, and still is the one that opens.
      await tap(tester, find.text('Second'));
      expect(saved(), _doc.replaceFirst('Some **ideas** for\nthe next release.', 'Other ideas.\n\nIn two paragraphs.'));
      expect(field(tester).controller!.text, '* [ ] Second');
    });

    testWidgets('looking at pieces without changing them writes nothing', (tester) async {
      await open(tester, _doc);
      final before = file().lastModifiedSync();
      await tap(tester, find.text('TODO'));
      await tap(tester, find.text('Second'));
      await tap(tester, find.byTooltip('Edit the whole file as text'));
      await tap(tester, find.text('Close'));
      expect(saved(), _doc);
      expect(file().lastModifiedSync(), before);
    });

    testWidgets('a check box is ticked with a click, also while another piece is edited', (tester) async {
      await open(tester, '- [ ] a\n- [ ] b\n');
      await tap(tester, find.byIcon(Icons.check_box_outline_blank).last);
      expect(saved(), '- [ ] a\n- [x] b\n');
      expect(find.byType(TextField), findsNothing);

      await tap(tester, find.text('a'));
      await tester.enterText(find.byType(TextField), '- [ ] longer');
      await tap(tester, find.byIcon(Icons.check_box));
      expect(saved(), '- [ ] longer\n- [ ] b\n');
      await tap(tester, find.byTooltip('Undo the last change'));
      expect(saved(), '- [ ] longer\n- [x] b\n');
    });

    testWidgets('Enter adds the next item, and on an empty one ends the list', (tester) async {
      await open(tester, '- [x] a\n  - [ ] nested\n- [ ] b\n');
      await tap(tester, find.text('a'));
      await key(tester, LogicalKeyboardKey.enter);
      expect(field(tester).controller!.text, '- [ ] ');
      await tester.enterText(find.byType(TextField), '- [ ] new');
      await key(tester, LogicalKeyboardKey.enter);
      expect(saved(), '- [x] a\n  - [ ] nested\n- [ ] new\n- [ ] b\n');
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.byType(TextField), findsNothing);
      expect(saved(), '- [x] a\n  - [ ] nested\n- [ ] new\n- [ ] b\n');
    });

    testWidgets('Escape drops the edit and keeps the window; blanking a piece removes it', (tester) async {
      await open(tester, '# T\n\n- a\n- b\n');
      await tap(tester, find.text('a'));
      await tester.enterText(find.byType(TextField), '- changed');
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('a'), findsOneWidget);
      expect(saved(), '# T\n\n- a\n- b\n');

      await tap(tester, find.text('a'));
      await tester.enterText(find.byType(TextField), '');
      await tap(tester, find.text('b'));
      expect(field(tester).controller!.text, '- b');
      expect(saved(), '# T\n\n- b\n');
    });

    testWidgets('the first item creates the file; without one there is none', (tester) async {
      await open(tester);
      expect(find.textContaining('no TODO.md yet'), findsOneWidget);
      await tap(tester, find.text('Add item'));
      await tap(tester, find.text('Close'));
      expect(file().existsSync(), isFalse);

      await tap(tester, find.text('open'));
      await tap(tester, find.text('Add item'));
      await tester.enterText(find.byType(TextField), '- [ ] first');
      // Escape would drop it; closing keeps it.
      await tester.runAsync(() => tester.tap(find.text('Close')));
      await tester.pumpAndSettle();
      expect(find.byType(NotesDialog), findsNothing);
      expect(saved(), '- [ ] first\n');
      await tester.runAsync(() async {
        while (c.loading) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
    });

    testWidgets('the whole file can be edited as text', (tester) async {
      await open(tester, '# T\r\n\r\n- a\r\n');
      await tap(tester, find.byTooltip('Edit the whole file as text'));
      expect(field(tester).controller!.text, '# T\n\n- a\n');
      await tester.enterText(find.byType(TextField), '# T\n\n- a\n- b\n');
      await tap(tester, find.byTooltip('Show formatted'));
      expect(find.text('b'), findsOneWidget);
      expect(saved(), '# T\r\n\r\n- a\r\n- b\r\n');
    });

    testWidgets('a change by another program is shown, or asks when it would be lost', (tester) async {
      await open(tester, '- a\n');
      file().writeAsStringSync('- theirs\n');
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('theirs'), findsOneWidget);

      await tap(tester, find.text('theirs'));
      await tester.enterText(find.byType(TextField), '- mine');
      file().writeAsStringSync('- theirs again\n');
      await tap(tester, find.text('Add item'));
      expect(saved(), '- theirs again\n');
      expect(find.textContaining('changed by another program'), findsOneWidget);

      await key(tester, LogicalKeyboardKey.escape);
      await tap(tester, find.text('Close'));
      expect(find.text('Close without saving?'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(find.byType(NotesDialog), findsOneWidget);

      await tap(tester, find.text('Save mine'));
      expect(saved(), '- mine\n');
      expect(find.textContaining('changed by another program'), findsNothing);
    });

    testWidgets('notes in a folder above are offered, remembered, and can be left again', (tester) async {
      final shared = File(p.join(dir.path, 'TODO.md'))..writeAsStringSync('- shared\n');
      await open(tester);
      expect(find.text('shared'), findsNothing);
      await tap(tester, find.text('Use this file'));
      expect(find.text('in ${dir.path}'), findsOneWidget);
      await tap(tester, find.text('shared'));
      await tester.enterText(find.byType(TextField), '- edited');
      await tester.runAsync(() => tester.tap(find.text('Close')));
      await tester.pumpAndSettle();
      expect(shared.readAsStringSync(), '- edited\n');
      expect(file().existsSync(), isFalse);

      await tap(tester, find.text('open'));
      expect(find.text('edited'), findsOneWidget);
      await tap(tester, find.byTooltip('Which file to use'));
      await tap(tester, find.text('Use this repository\'s own TODO.md'));
      expect(find.text('edited'), findsNothing);
      expect(find.text('Use this file'), findsOneWidget);
      await tester.runAsync(() async {
        while (c.loading) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
    });

    testWidgets('the repository\'s own notes come first, and any file can be chosen', (tester) async {
      File(p.join(dir.path, 'TODO.md')).writeAsStringSync('- shared\n');
      final other = File(p.join(dir.path, 'plans.md'))..writeAsStringSync('- planned\n');
      const picker = MethodChannel('plugins.flutter.io/file_selector');
      String? picked = other.path;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(picker, (call) async => picked == null ? null : [picked]);
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(picker, null));
      Future<void> choose() async {
        await tap(tester, find.byTooltip('Which file to use'));
        await tap(tester, find.text('Choose file…'));
      }

      await open(tester, '- own\n');
      expect(find.text('own'), findsOneWidget);
      expect(find.text('Use this file'), findsNothing);

      // An edit in progress goes into the file it was made in.
      await tap(tester, find.text('own'));
      await tester.enterText(find.byType(TextField), '- own, edited');
      await choose();
      expect(find.text('planned'), findsOneWidget);
      expect(saved(), '- own, edited\n');
      expect(other.readAsStringSync(), '- planned\n');
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo)).onPressed, isNull);

      picked = null; // cancelled
      await choose();
      expect(find.text('planned'), findsOneWidget);
      picked = file().path; // choosing the repository's own file is the same as going back to it
      await choose();
      expect(find.text('own, edited'), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });

    testWidgets('changes that could not be saved keep their file open', (tester) async {
      File(p.join(dir.path, 'TODO.md')).writeAsStringSync('- shared\n');
      SharedPreferences.setMockInitialValues({'notesFile:${repoPath()}': p.join(dir.path, 'TODO.md')});
      await open(tester);
      await tap(tester, find.text('shared'));
      await tester.enterText(find.byType(TextField), '- mine');
      File(p.join(dir.path, 'TODO.md')).writeAsStringSync('- theirs\n');
      await tap(tester, find.byTooltip('Which file to use'));
      await tap(tester, find.text('Use this repository\'s own TODO.md'));
      expect(find.textContaining('changed by another program'), findsOneWidget);
      expect(find.text('mine'), findsOneWidget);
    });

    testWidgets('a chosen file that is gone says where it was', (tester) async {
      final gone = p.join(dir.path, 'gone', 'TODO.md');
      SharedPreferences.setMockInitialValues({'notesFile:${repoPath()}': gone});
      await open(tester);
      expect(find.textContaining('There is no file at $gone'), findsOneWidget);
      await tap(tester, find.text('Add item'));
      await tester.enterText(find.byType(TextField), '- [ ] x');
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.textContaining('Can\'t save TODO.md'), findsOneWidget);
    });

    testWidgets('typing in a long file stays quick', (tester) async {
      await open(tester, [for (var i = 0; i < 1000; i++) i % 10 == 0 ? '## Section $i' : '- [ ] Task $i with **bold** and `code`'].join('\n'));
      await tap(tester, find.text('Task 3 with bold and code'));
      final times = <int>[];
      for (var i = 0; i < 15; i++) {
        final w = Stopwatch()..start();
        await tester.enterText(find.byType(TextField), '- [ ] Task 3 ${'a' * i}');
        await tester.pump();
        times.add(w.elapsedMilliseconds);
      }
      times.sort();
      debugPrint('typing in 1000 lines: median ${times[7]} ms, max ${times.last} ms');
      // Laying out the whole file took over 600 ms per key; the limit leaves room for a slow build machine.
      expect(times[7], lessThan(200));
    });
  });
}
