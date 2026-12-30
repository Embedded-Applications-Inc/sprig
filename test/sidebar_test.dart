import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';

/// Sidebar compaction (collapsible remotes, the per-section row limit) and the order of its rows.
void main() {
  late Directory dir;
  late RepoController c;

  Future<void> git(List<String> a) async {
    final r = await Process.run('git', a, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> pumpSidebar(WidgetTester tester, {required int maxRows}) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => c.refresh(selectHead: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Sidebar(c: c, maxRows: maxRows),
        ),
      ),
    );
    await settle(tester);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_sidebar');
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    await git(['commit', '-q', '--allow-empty', '-m', 'first']);
    for (var i = 1; i <= 12; i++) {
      await git(['branch', 'b$i']);
    }
    // Remote-tracking refs for two remotes, without needing a real fetch.
    for (final r in ['origin/one', 'origin/two', 'upstream/three']) {
      await git(['update-ref', 'refs/remotes/$r', 'HEAD']);
    }
    c = RepoController(GitRepository(dir.path));
  });

  tearDown(() async {
    c.dispose();
    await dir.delete(recursive: true);
  });

  testWidgets('clicking a remote collapses only its branches', (tester) async {
    await pumpSidebar(tester, maxRows: 0);
    expect(find.text('one'), findsOneWidget);
    expect(find.text('three'), findsOneWidget);

    await tester.tap(find.text('origin'));
    await tester.pump();
    expect(find.text('one'), findsNothing);
    expect(find.text('two'), findsNothing);
    expect(find.text('three'), findsOneWidget);

    await tester.tap(find.text('origin'));
    await tester.pump();
    expect(find.text('one'), findsOneWidget);
  });

  testWidgets('a section over the row limit scrolls until "Show all"', (tester) async {
    await pumpSidebar(tester, maxRows: 5);
    // 13 local branches: main + b1..b12.
    expect(find.text('Show all 13'), findsOneWidget);
    expect(find.byType(Scrollbar), findsOneWidget);
    // main is checked out and comes first; the rest sort by name (b1, b10, ..., b9), so b9 sits below the 5-row box.
    expect(find.text('b9').hitTestable(), findsNothing);

    await tester.tap(find.text('Show all 13'));
    await tester.pump();
    expect(find.text('Show fewer'), findsOneWidget);
    expect(find.text('b9').hitTestable(), findsOneWidget);
  });

  testWidgets('a limit of 0 shows every row', (tester) async {
    await pumpSidebar(tester, maxRows: 0);
    expect(find.textContaining('Show all'), findsNothing);
    expect(find.text('b12'), findsOneWidget);
  });

  testWidgets('the current branch comes first, and tags go from the newest version down', (tester) async {
    await tester.runAsync(() async {
      for (final t in ['v1.9', 'v1.10', 'v1.10-rc1', 'v1.2']) {
        await git(['tag', t]);
      }
    });
    await pumpSidebar(tester, maxRows: 0);
    await tester.tap(find.text('TAGS'));
    await tester.pump();
    void inOrder(List<String> labels) {
      final ys = [for (final l in labels) tester.getTopLeft(find.text(l)).dy];
      expect(ys, [...ys]..sort(), reason: labels.join(', '));
    }

    inOrder(['main', 'b1', 'b10', 'b2']);
    inOrder(['v1.10', 'v1.10-rc1', 'v1.9', 'v1.2']);
  });

  test('tag names compare by version', () {
    final sorted = [
      'nightly', 'release/2.0', 'release/10.0', //
      'v0.9', 'v1.0-beta2', 'v1.0-rc1', 'v1.0-rc2', 'v1.0-rc10', 'v1.0', 'v1.0.1', 'v1.2', 'v1.10', 'v1.10-hotfix', 'v20261221123456789012',
    ];
    expect([...sorted.reversed]..sort(compareTagNames), sorted);
    // Same version written differently: still a fixed order.
    expect(compareTagNames('v1.01', 'v1.1'), isNot(0));
  });
}
