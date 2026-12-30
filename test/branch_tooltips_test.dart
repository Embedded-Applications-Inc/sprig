import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/commit_list.dart';
import 'package:sprig/ui/details_panel.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';

/// Hovering over a branch says what its cloud icon means, wherever the branch is shown.
void main() {
  const inSync = 'In sync with origin/main, as of the last fetch';
  const remoteBranch = 'Remote branch, as of the last fetch';
  late Directory dir;
  late RepoController c;

  Future<void> git(List<String> a) async {
    final r = await Process.run('git', a, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_tooltips');
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    await git(['remote', 'add', 'origin', 'https://example.com/x.git']);
    await git(['commit', '-q', '--allow-empty', '-m', 'first']);
    await git(['branch', 'behind']);
    await git(['commit', '-q', '--allow-empty', '-m', 'second']);
    // Remote-tracking refs without a real fetch: main is in sync, behind isn't, and only is remote only.
    for (final r in ['main', 'behind', 'only']) {
      await git(['update-ref', 'refs/remotes/origin/$r', 'main']);
    }
    for (final b in ['main', 'behind']) {
      await git(['branch', '-q', '--set-upstream-to=origin/$b', b]);
    }
    c = RepoController(GitRepository(dir.path));
  });

  tearDown(() async {
    c.dispose();
    await dir.delete(recursive: true);
  });

  Future<void> show(WidgetTester tester, Widget panel) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => c.refresh(selectHead: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: panel),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  /// Rests the mouse on [label]; the tooltip that opens is then on screen.
  Future<void> hover(WidgetTester tester, Finder label) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(label));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('commit list, branch in sync', (tester) async {
    await show(tester, CommitList(c: c));
    await hover(tester, find.text('main'));
    expect(find.textContaining(inSync), findsOneWidget);
  });

  testWidgets('commit list, remote branch', (tester) async {
    await show(tester, CommitList(c: c));
    await hover(tester, find.text('origin/only'));
    expect(find.textContaining(remoteBranch), findsOneWidget);
  });

  testWidgets('details panel, branch in sync', (tester) async {
    await show(tester, DetailsPanel(c: c));
    await hover(tester, find.text('main'));
    expect(find.textContaining(inSync), findsOneWidget);
  });

  testWidgets('sidebar, branch in sync', (tester) async {
    await show(tester, Sidebar(c: c, maxRows: 0));
    await hover(tester, find.text('main').first);
    expect(find.textContaining(inSync), findsOneWidget);
  });

  testWidgets('sidebar, remote branch', (tester) async {
    await show(tester, Sidebar(c: c, maxRows: 0));
    await hover(tester, find.text('only'));
    expect(find.textContaining(remoteBranch), findsOneWidget);
  });

  testWidgets('a branch behind its upstream does not say it is in sync', (tester) async {
    await show(tester, Sidebar(c: c, maxRows: 0));
    await hover(tester, find.text('behind').first);
    expect(find.textContaining('refs/heads/behind'), findsOneWidget);
    expect(find.textContaining('In sync'), findsNothing);
  });
}
