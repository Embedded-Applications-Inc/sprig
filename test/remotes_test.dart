import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/remotes_dialog.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';

/// Adding, editing, renaming and removing remotes.
void main() {
  late Directory dir;
  late GitRepository repo;

  Future<String> git(List<String> a) async {
    final r = await Process.run('git', a, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    return (r.stdout as String).trim();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_remotes');
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    await git(['commit', '-q', '--allow-empty', '-m', 'first']);
    repo = GitRepository(dir.path);
  });

  tearDown(() => dir.delete(recursive: true));

  test('add, edit, rename and remove a remote', () async {
    expect(await repo.remoteList(), isEmpty);

    await repo.addRemote('origin', 'git@host:team/a.git');
    await repo.addRemote('my.fork', 'https://host/me/a.git', pushUrl: 'git@host:me/a.git');
    var list = await repo.remoteList();
    expect(list.map((r) => r.name), ['my.fork', 'origin']);
    expect(list[0].url, 'https://host/me/a.git');
    expect(list[0].pushUrl, 'git@host:me/a.git');
    expect(list[1].pushUrl, isNull);

    // Branches tracking a renamed remote follow it.
    await git(['update-ref', 'refs/remotes/origin/main', 'HEAD']);
    await git(['branch', '--set-upstream-to', 'origin/main']);
    await repo.updateRemote('origin', newName: 'upstream', url: 'git@host:team/b.git', pushUrl: 'git@host:team/push.git');
    list = await repo.remoteList();
    final up = list.firstWhere((r) => r.name == 'upstream');
    expect(up.url, 'git@host:team/b.git');
    expect(up.pushUrl, 'git@host:team/push.git');
    expect(await git(['rev-parse', '--abbrev-ref', 'main@{upstream}']), 'upstream/main');

    // A push URL equal to the fetch URL (or none) clears the separate one.
    await repo.updateRemote('upstream', url: 'git@host:team/b.git');
    expect((await repo.remoteList()).firstWhere((r) => r.name == 'upstream').pushUrl, isNull);

    await repo.removeRemote('upstream');
    expect((await repo.remoteList()).map((r) => r.name), ['my.fork']);
    expect(await git(['for-each-ref', 'refs/remotes/upstream']), isEmpty);
  });

  test('remote name checks', () {
    expect(GitRepository.remoteNameProblem('origin', ['origin']), contains('already exists'));
    expect(GitRepository.remoteNameProblem('', []), isNotNull);
    for (final bad in ['-x', 'a b', 'a..b', 'a/b', 'x.lock', '.x', 'a:b']) {
      expect(GitRepository.remoteNameProblem(bad, []), isNotNull, reason: bad);
    }
    for (final ok in ['origin', 'my.fork', 'up_stream-2']) {
      expect(GitRepository.remoteNameProblem(ok, ['origin2']), isNull, reason: ok);
    }
  });

  test('pasted clone commands are reduced to the URL', () {
    expect(cleanRemoteUrl('  git@host:t/r.git \n'), 'git@host:t/r.git');
    expect(cleanRemoteUrl('git clone git@host:t/r.git'), 'git@host:t/r.git');
    expect(cleanRemoteUrl('git clone --depth 1 https://host/t/r.git dir'), 'https://host/t/r.git');
  });

  testWidgets('a remote with no branches yet shows in the sidebar', (tester) async {
    await tester.runAsync(() => repo.addRemote('origin', 'git@host:team/a.git'));
    final c = RepoController(repo);
    addTearDown(c.dispose);
    await tester.runAsync(() => c.refresh(selectHead: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Sidebar(c: c, maxRows: 0)),
      ),
    );
    await tester.pump();
    expect(find.text('origin'), findsOneWidget);
    expect(find.byTooltip('Manage remotes'), findsOneWidget);
  });

  testWidgets('the editor validates and returns the cleaned remote', (tester) async {
    RemoteEdit? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showRemoteEditor(context, taken: const ['upstream']),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Name defaults to origin; an empty URL is refused.
    expect(find.widgetWithText(TextField, 'Name'), findsOneWidget);
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Enter the URL'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'URL'), 'git clone git@host:team/a.git');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.name, 'origin');
    expect(result!.url, 'git@host:team/a.git');
    expect(result!.pushUrl, isNull);
    expect(result!.fetch, isTrue);
  });
}
