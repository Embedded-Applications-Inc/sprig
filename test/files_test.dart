import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sprig/files/file_browser.dart';
import 'package:sprig/files/file_contents.dart';
import 'package:sprig/files/file_tree.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/diff_view.dart';
import 'package:sprig/ui/files_sidebar.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';

/// Each row as its name, indented by its depth, with a slash after a folder.
List<String> _show(List<FileRow> rows) => [for (final r in rows) '${'  ' * r.depth}${r.name}${r.isFolder ? '/' : ''}'];

void main() {
  group('the tree', () {
    final tree = FileTree(['README.md', 'lib/ui/b.dart', 'lib/ui/A.dart', 'lib/main.dart', 'docs/über uns.md', 'build.cmd', 'lib/main.dart']);

    test('folders come first, then files, by name whatever the case', () {
      expect(_show(tree.rows()), ['docs/', 'lib/', 'build.cmd', 'README.md']);
      expect(_show(tree.rows(open: {'lib', 'lib/ui'})), [
        'docs/', 'lib/', '  ui/', '    A.dart', '    b.dart', '  main.dart', 'build.cmd', 'README.md', //
      ]);
    });

    test('a folder that is open inside a closed one is not shown', () {
      expect(_show(tree.rows(open: {'lib/ui'})), ['docs/', 'lib/', 'build.cmd', 'README.md']);
    });

    test('a filter finds files by any part of the path, in open folders', () {
      expect(_show(tree.rows(filter: 'A.DART')), ['lib/', '  ui/', '    A.dart']);
      expect(_show(tree.rows(filter: ' über uns ')), ['docs/', '  über uns.md']);
      expect(_show(tree.rows(filter: 'ui/')), ['lib/', '  ui/', '    A.dart', '    b.dart']);
      expect(tree.rows(filter: 'nothing'), isEmpty);
    });

    test('a file that became a folder is listed as both', () {
      expect(_show(FileTree(['a', 'a/b']).rows(open: {'a'})), ['a/', '  b', 'a']);
    });
  });

  test('a conflicted file is listed once, and another repository without its slash', () {
    expect(GitRepository.parseFileList('a.txt\x00a.txt\x00a.txt\x00nested/\x00with space.txt\x00'), {'a.txt', 'nested', 'with space.txt'});
    expect(GitRepository.parseFileList(''), isEmpty);
  });

  group('contents', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('sprig_contents'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<FileContents> read(String name, List<int> bytes) {
      File(p.join(dir.path, name)).writeAsBytesSync(bytes);
      return FileContents.read(dir.path, name);
    }

    test('text is numbered from 1, whatever its line endings', () async {
      final c = await read('a.txt', utf8.encode('\uFEFFone\r\ntwo\n\nfour'));
      expect(c.kind, FileKind.text);
      expect(c.text.lines.map((l) => '${l.newNo} ${l.text}'), ['1 one', '2 two', '3 ', '4 four']);
      expect((await read('empty', [])).text.lines, isEmpty);
    });

    test('text that is not UTF-8 is still shown', () async {
      final c = await read('latin.txt', latin1.encode('caf\u00e9 au lait'));
      expect(c.kind, FileKind.text);
      expect(c.text.lines.single.text, 'caf\uFFFD au lait');
    });

    test('what is not shown is told apart', () async {
      expect((await read('a.bin', [1, 2, 0, 3])).kind, FileKind.binary);
      expect((await read('big.txt', Uint8List(FileContents.maxBytes + 1)..fillRange(0, FileContents.maxBytes + 1, 65))).kind, FileKind.tooLarge);
      expect((await read('min.js', List.filled(FileContents.maxLine + 1, 65))).kind, FileKind.longLines);
      expect((await FileContents.read(dir.path, 'gone.txt')).kind, FileKind.missing);
      Directory(p.join(dir.path, 'sub')).createSync();
      expect((await FileContents.read(dir.path, 'sub')).kind, FileKind.repository);
    });

    test('a link is not followed', () async {
      try {
        Link(p.join(dir.path, 'link')).createSync('../outside.txt');
      } on FileSystemException {
        return markTestSkipped('Windows only lets administrators and developers make links');
      }
      final c = await FileContents.read(dir.path, 'link');
      expect(c.kind, FileKind.link);
      expect(p.split(c.detail), ['..', 'outside.txt']);
    });
  });

  group('in a repository', () {
    const slow = Timeout(Duration(minutes: 2));
    late Directory dir;
    late GitRepository repo;

    Future<void> git(List<String> a, {String? at, bool fails = false}) async {
      final r = await Process.run('git', a, workingDirectory: at ?? dir.path);
      if (!fails && r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    void write(String path, String text) => File(p.join(dir.path, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sprig_files');
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      write('.gitignore', 'build/\n');
      write('lib/main.dart', [for (var i = 1; i <= 200; i++) 'var line$i = $i;\n'].join());
      write('notes.txt', 'one\n');
      await git(['add', '-A']);
      await git(['commit', '-qm', 'first']);
      repo = GitRepository(dir.path);
    });

    tearDown(() async {
      for (var i = 0; ; i++) {
        try {
          return dir.deleteSync(recursive: true);
        } on FileSystemException {
          if (i == 20) rethrow; // a git process may still be winding down
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }
    });

    test('new and deleted files are listed, ignored ones are not', () async {
      write('build/out.bin', 'x');
      write('new folder/é.txt', 'x');
      File(p.join(dir.path, 'notes.txt')).deleteSync();
      Directory(p.join(dir.path, 'nested')).createSync();
      await git(['init', '-q'], at: p.join(dir.path, 'nested'));
      write('nested/inside.txt', 'x');
      expect(await repo.listFiles(), {'.gitignore', 'lib/main.dart', 'notes.txt', 'new folder/é.txt', 'nested'});
    }, timeout: slow);

    test('a conflicted file is listed once', () async {
      await git(['checkout', '-qb', 'other']);
      write('notes.txt', 'theirs\n');
      await git(['commit', '-qam', 'theirs']);
      await git(['checkout', '-q', 'main']);
      write('notes.txt', 'ours\n');
      await git(['commit', '-qam', 'ours']);
      await git(['merge', 'other'], fails: true);
      expect((await repo.status()).single.kind, ChangeKind.conflicted);
      expect((await repo.listFiles()).toList()..sort(), ['.gitignore', 'lib/main.dart', 'notes.txt']);
    }, timeout: slow);

    test('loading again keeps the file and its text, reads a change, and drops a file that is gone', () async {
      final b = FileBrowser(repo);
      addTearDown(b.dispose);
      await b.load();
      b.toggleFolder('lib');
      await b.select('notes.txt');
      final before = b.contents;
      expect(before!.text.lines.single.text, 'one');

      await b.load();
      expect(b.contents, same(before));
      expect(_show(b.rows), ['lib/', '  main.dart', '.gitignore', 'notes.txt']);

      write('notes.txt', 'two\n');
      await b.load();
      expect(b.contents!.text.lines.single.text, 'two');

      await git(['rm', '-qf', 'notes.txt']);
      await b.load();
      expect(b.selected, isNull);
      expect(b.contents, isNull);
    }, timeout: slow);

    test('of two files chosen quickly, the last one is shown', () async {
      final b = FileBrowser(repo);
      addTearDown(b.dispose);
      await b.load();
      await Future.wait([b.select('lib/main.dart'), b.select('notes.txt')]);
      expect(b.selected, 'notes.txt');
      expect(b.contents!.text.lines.single.text, 'one');
    }, timeout: slow);

    // Inside runAsync, as real git processes only finish on the real clock.
    testWidgets('the Files view: tree, file, filter, menu and history', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = RepoController(repo);
      addTearDown(c.dispose);

      Future<void> waitFor(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await Future.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        expect(done(), isTrue);
        await tester.pump(const Duration(milliseconds: 500));
      }

      bool shows(String text) => find.text(text).evaluate().isNotEmpty;

      await tester.runAsync(() async {
        write('notes.txt', 'changed\n');
        write('logo.bin', 'a\x00b');
        await c.refresh(selectHead: true);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(c.browser.tree.paths, isEmpty, reason: 'nothing is listed before it is shown');

        await tester.tap(find.text('Files'));
        await waitFor(() => shows('4 files'));
        expect(find.text('Select a file'), findsOneWidget);
        expect(find.descendant(of: find.byType(FilesSidebar), matching: find.text('M')), findsOneWidget);
        expect(find.descendant(of: find.byType(FilesSidebar), matching: find.text('?')), findsOneWidget);

        await tester.tap(find.text('logo.bin'));
        await waitFor(() => shows('Binary file'));
        expect(find.text('Open'), findsOneWidget);

        await tester.tap(find.text('lib'));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('main.dart'));
        await waitFor(() => find.textContaining('line1 ').evaluate().isNotEmpty);
        expect(find.text('1'), findsOneWidget, reason: 'one column of line numbers');

        // An edit in another program shows after a refresh, and the view stays where it is.
        final list = find.descendant(of: find.byType(DiffView), matching: find.byType(ListView));
        final scroll = tester.widget<ListView>(list).controller!..jumpTo(1900);
        write('lib/main.dart', [for (var i = 1; i <= 200; i++) 'var edited$i = $i;\n'].join());
        await c.refresh();
        await waitFor(() => find.textContaining('edited105 ').evaluate().isNotEmpty);
        expect(scroll.offset, 1900);

        final box = find.byKey(const ValueKey('file filter'));
        final height = tester.getSize(box).height;
        await tester.enterText(box, 'NOTES');
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.getSize(box).height, height, reason: 'the tree does not jump');
        expect(find.text('lib'), findsNothing);

        // History goes to the log, narrowed to the file.
        await tester.tap(find.text('notes.txt'), buttons: kSecondaryButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('Show history of this file'));
        await waitFor(() => c.mode == RepoMode.git && !c.loading);
        expect(c.pathFilter, 'notes.txt');
        expect(find.byType(Sidebar), findsOneWidget);
      });
    }, timeout: slow);
  });
}
