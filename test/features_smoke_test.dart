import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/actions.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/theme.dart';

/// Drives the real log page against a real repository and checks that each
/// feature's UI appears without layout errors.
void main() {
  late Directory dir;
  late GitRepository repo;
  late RepoController c;

  Future<void> git(List<String> a) async {
    final r = await Process.run('git', a, workingDirectory: dir.path);
    if (r.exitCode != 0 && !a.contains('cherry-pick')) fail('git ${a.join(' ')}: ${r.stderr}');
  }

  Future<void> settle(WidgetTester tester, [int rounds = 8]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_smoke');
    repo = GitRepository(dir.path);
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    File('${dir.path}/a.txt').writeAsStringSync('one\n');
    await git(['add', '-A']);
    await git(['commit', '-qm', 'first']);
    await git(['branch', 'other']);
    File('${dir.path}/a.txt').writeAsStringSync('mine\n');
    await git(['commit', '-qam', 'mine']);
    await git(['checkout', '-q', 'other']);
    File('${dir.path}/a.txt').writeAsStringSync('theirs\n');
    await git(['commit', '-qam', 'theirs']);
    await git(['checkout', '-q', 'main']);
  });

  tearDown(() => _removeTemp(dir));

  testWidgets('compare, history, blame, reflog, search options, conflicts', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    c = RepoController(repo);
    await tester.runAsync(() => c.refresh(selectHead: true));
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('mine'), findsWidgets);

    // 1. Compare two commits.
    final first = c.commits.firstWhere((x) => x.subject == 'first').hash;
    await tester.runAsync(() => c.setCompare(first));
    await settle(tester);
    expect(find.text('Comparing revisions'), findsOneWidget);
    expect(c.files.single.path, 'a.txt');
    await tester.runAsync(() => c.setCompare(null));
    await settle(tester);

    // 2. File history.
    await tester.runAsync(() async => c.showHistory('a.txt'));
    await settle(tester);
    expect(find.text('History of '), findsOneWidget);

    // 3. Blame dialog.
    final ctx = tester.element(find.byType(RepoPage));
    RepoActions(ctx, c).blame(c.state.headHash, 'a.txt');
    await settle(tester);
    expect(find.text('Blame'), findsOneWidget);
    expect(find.text('mine'), findsWidgets);
    Navigator.of(ctx).pop();
    await settle(tester);
    await tester.runAsync(() async => c.showHistory(null));
    await settle(tester);

    // 4. Reflog dialog.
    RepoActions(ctx, c).reflog();
    await settle(tester);
    expect(find.text('Reflog'), findsOneWidget);
    Navigator.of(ctx).pop();
    await settle(tester);

    // 5. Search options menu.
    await tester.tap(find.byTooltip('Search options'));
    await settle(tester, 3);
    expect(find.text('SEARCH IN'), findsOneWidget);
    await tester.tapAt(const Offset(10, 880));
    await settle(tester, 3);

    // 6. Conflict: cherry-pick 'theirs' onto main.
    final theirs = (await tester.runAsync(() => repo.log(revs: ['other'])))!.first.hash;
    await tester.runAsync(() => git(['cherry-pick', theirs]));
    await tester.runAsync(() => c.refresh(selectHead: true));
    await settle(tester);
    expect(c.state.operation, 'CHERRY-PICKING');
    expect(c.selectedFile?.kind, ChangeKind.conflicted);
    expect(find.text('Use mine'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);

    // Let tooltip/menu timers run out before the test ends.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}

/// Deletes a test's temporary repository. On Windows a git process that is still
/// winding down keeps the folder in use for a moment, so this tries for a while.
Future<void> _removeTemp(Directory dir) async {
  for (var i = 0; i < 15; i++) {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }
}
