import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/ignore_templates.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/ui/first_commit_dialog.dart';
import 'package:sprig/ui/theme.dart';

void _touch(String path, [String content = 'x']) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('sprig_ignore'));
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

  test('detects project types from marker files', () {
    _touch('${dir.path}/app/pubspec.yaml');
    _touch('${dir.path}/hw/board.kicad_pro');
    _touch('${dir.path}/fw/main.c');
    _touch('${dir.path}/fw/platformio.ini');
    final names = detectTemplates(dir.path).map((t) => t.name).toSet();
    expect(names, containsAll(['OS & editor junk', 'Secrets & logs', 'Flutter / Dart', 'KiCad', 'C / C++ / CMake', 'Embedded firmware']));
    expect(names, isNot(contains('Node / JavaScript')));
  });

  test('blocks toggle on and off and keep existing rules', () {
    final flutter = ignoreTemplates.firstWhere((t) => t.name == 'Flutter / Dart');
    final node = ignoreTemplates.firstWhere((t) => t.name == 'Node / JavaScript');
    var t = buildGitignore('my-secret.txt\n', [flutter]);
    expect(t, startsWith('my-secret.txt'));
    expect(t, contains('.dart_tool/'));
    t = toggleBlock(t, node, true);
    expect(t, contains('node_modules/'));
    t = toggleBlock(t, flutter, false);
    expect(t, isNot(contains('.dart_tool/')));
    expect(t, contains('node_modules/'));
    expect(t, contains('my-secret.txt'));

    t = setLargeFileIgnored(t, 'media/big file.mp4', true);
    expect(t, contains(r'/media/big\ file.mp4'));
    t = setLargeFileIgnored(t, 'media/big file.mp4', false);
    expect(t, isNot(contains(largeFilesHeader)));
  });

  testWidgets('first commit dialog leaves out build output and big files', (tester) async {
    late GitRepository repo;
    await tester.runAsync(() async {
      repo = await GitRepository.init(dir.path);
      await repo.run(['config', 'user.name', 'Tester']);
      await repo.run(['config', 'user.email', 't@example.com']);
      await repo.run(['config', 'commit.gpgsign', 'false']);
      _touch('${dir.path}/pubspec.yaml', 'name: demo');
      _touch('${dir.path}/lib/main.dart', 'void main() {}');
      _touch('${dir.path}/build/app.so');
      _touch('${dir.path}/.dart_tool/cache');
      _touch('${dir.path}/.env', 'TOKEN=secret');
      final big = File('${dir.path}/assets/video.mp4')..createSync(recursive: true);
      final raf = big.openSync(mode: FileMode.write)..setPositionSync(30 * 1024 * 1024);
      raf
        ..writeByteSync(0)
        ..closeSync();
    });

    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Real git processes must be started outside the test's fake-async zone.
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(body: FirstCommitDialog(repo: repo)),
        ),
      ),
    );

    /// Pumps until [done] holds; the real git processes are slow when the whole suite runs.
    Future<void> waitFor(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (!done() && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    // The scans.
    await waitFor(() => find.text('Commit 3 files').evaluate().isNotEmpty && find.text('Large files (1)').evaluate().isNotEmpty);
    // .gitignore, pubspec.yaml, lib/main.dart
    expect(find.text('Commit 3 files'), findsOneWidget);
    expect(find.text('Large files (1)'), findsOneWidget);

    await tester.runAsync(() async => tester.tap(find.text('Commit 3 files')));
    // It closes when the commit is made.
    await waitFor(() => find.byType(FirstCommitDialog).evaluate().isEmpty);
    expect(find.byType(FirstCommitDialog), findsNothing);
    final tracked = await tester.runAsync(() => repo.run(['ls-files']));
    expect(tracked!.trim().split('\n').toSet(), {'.gitignore', 'lib/main.dart', 'pubspec.yaml'});
    final ignore = File('${dir.path}/.gitignore').readAsStringSync();
    expect(ignore, contains('.dart_tool/'));
    expect(ignore, contains('/assets/video.mp4'));
  });
}
