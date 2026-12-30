import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/actions.dart';
import 'package:sprig/ui/menus.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';

/// Reading release notes back from annotated tags, and the window that shows them.
void main() {
  late Directory dir;
  late GitRepository repo;
  late RepoController c;

  Future<void> git(List<String> a) async {
    final r = await Process.run('git', a, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
  }

  /// Tags HEAD the way the Build dialog does, which keeps lines starting with #.
  Future<void> release(String tag, String notes) => repo.run(['tag', '-a', '--cleanup=whitespace', tag, '-F', '-', 'HEAD'], stdin: notes);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_tag_notes');
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    await git(['config', 'tag.gpgsign', 'false']);
    await git(['commit', '-q', '--allow-empty', '-m', 'first']);
    repo = GitRepository(dir.path);
    await git(['tag', 'v0.1']);
    await release('v0.9', '# App 0.9\n\n## Fixes\n\n- Older fix\n');
    await release('v0.10', '# App 0.10\n\n## New\n\n- Größe with **bold**\n\nLast line\n');
    c = RepoController(repo);
  });

  tearDown(() async {
    c.dispose();
    await dir.delete(recursive: true);
  });

  GitRef tag(String name) => c.refs.firstWhere((r) => r.fullName == 'refs/tags/$name');

  test('only annotated tags are marked as having notes', () async {
    final refs = await repo.refs();
    expect({for (final r in refs) r.name: r.annotated}, {'main': false, 'v0.1': false, 'v0.9': true, 'v0.10': true});
  });

  test('the notes come back as written, with the tagger and date', () async {
    final n = await repo.tagNotes('v0.10');
    expect(n.text, '# App 0.10\n\n## New\n\n- Größe with **bold**\n\nLast line');
    expect(n.tagger, 'Tester');
    expect(DateTime.now().difference(n.date!).inMinutes.abs(), lessThan(5));
  });

  test('a signature is left out of the notes', () async {
    // A tag object with a made-up signature, so the test needs no key.
    final head = (await repo.run(['rev-parse', 'HEAD'])).trim();
    final object =
        'object $head\ntype commit\ntag v1.0\ntagger Tester <t@example.com> 1700000000 +0000\n\n'
        'Signed notes\n-----BEGIN PGP SIGNATURE-----\n\nabc\n-----END PGP SIGNATURE-----\n';
    final hash = (await repo.run(['hash-object', '-t', 'tag', '-w', '--stdin'], stdin: object)).trim();
    await git(['update-ref', 'refs/tags/v1.0', hash]);
    expect((await repo.tagNotes('v1.0')).text, 'Signed notes');
  });

  test('a plain or missing tag has no notes to read', () async {
    await expectLater(repo.tagNotes('v0.1'), throwsA(isA<GitException>()));
    await expectLater(repo.tagNotes('nope'), throwsA(isA<GitException>()));
  });

  Future<void> settle(WidgetTester tester) async {
    // The window starts git from its build, so the frames have to run in real time too.
    await tester.runAsync(() async {
      for (var i = 0; i < 6; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
    });
  }

  Future<void> pumpSidebar(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => c.refresh(selectHead: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Sidebar(c: c, maxRows: 0)),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('TAGS'));
    await tester.pump();
  }

  Future<void> doubleTap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text(label));
    await settle(tester);
  }

  testWidgets('double-clicking a tag shows its notes, and the arrows step by version', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await pumpSidebar(tester);
    await doubleTap(tester, 'v0.10');
    expect(find.text('App 0.10'), findsOneWidget);
    expect(find.text('Größe with bold'), findsOneWidget);
    expect(find.byTooltip('No newer release notes'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, startsWith('# App 0.10\n'));

    await tester.runAsync(() => tester.tap(find.byTooltip('Older: v0.9')));
    await settle(tester);
    expect(find.text('App 0.9'), findsOneWidget);
    expect(find.text('App 0.10'), findsNothing);
    // v0.1 is a plain tag, so there is nothing older to step to.
    expect(find.byTooltip('No older release notes'), findsOneWidget);
    expect(find.byTooltip('Newer: v0.10'), findsOneWidget);
  });

  testWidgets('a plain tag opens nothing and its menu item is off', (tester) async {
    await pumpSidebar(tester);
    await doubleTap(tester, 'v0.1');
    expect(find.byType(AlertDialog), findsNothing);

    final actions = RepoActions(tester.element(find.byType(Sidebar)), c);
    MenuAction item(String name) => refMenu(actions, c, tag(name)).firstWhere((m) => m.label == 'Release notes…');
    expect(item('v0.1').onTap, isNull);
    expect(item('v0.9').onTap, isNotNull);
  });
}
