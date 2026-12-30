import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/ui/dialogs.dart';

/// Answers what the commit dialog asks without running git, and records the commit.
class _FakeRepo extends GitRepository {
  final bool pushed;
  (String, List<String>, bool)? committed;
  _FakeRepo({this.pushed = false}) : super('unused');

  @override
  Future<String> lastCommitMessage() async => 'the last message';

  @override
  Future<bool> headIsPushed() async => pushed;

  @override
  Future<void> commit(String message, List<FileChange> files, {bool amend = false}) async =>
      committed = (message, [for (final f in files) f.path], amend);
}

void main() {
  group('in a repository', () {
    late Directory root;
    late GitRepository repo;
    late GitRepository other; // someone else's clone of the same remote

    Future<String> git(GitRepository r, List<String> args) async {
      final p = await Process.run('git', args, workingDirectory: r.path);
      if (p.exitCode != 0) fail('git ${args.join(' ')}: ${p.stderr}');
      return (p.stdout as String).trim();
    }

    Future<GitRepository> clone(String name) async {
      await Process.run('git', ['clone', '-q', 'remote.git', name], workingDirectory: root.path);
      final r = GitRepository('${root.path}/$name');
      await git(r, ['config', 'user.name', 'Tester']);
      await git(r, ['config', 'user.email', 't@example.com']);
      await git(r, ['config', 'commit.gpgsign', 'false']);
      return r;
    }

    Future<String> remoteSubject() => git(repo, ['--git-dir=../remote.git', 'log', '-1', '--format=%s', 'main']);

    setUp(() async {
      root = await Directory.systemTemp.createTemp('sprig_amend');
      await Process.run('git', ['init', '-q', '--bare', '-b', 'main', 'remote.git'], workingDirectory: root.path);
      repo = await clone('mine');
      await git(repo, ['checkout', '-q', '-B', 'main']);
      File('${repo.path}/a.txt').writeAsStringSync('1\n');
      await git(repo, ['add', '-A']);
      await git(repo, ['commit', '-q', '-m', 'first']);
      await git(repo, ['push', '-q', '-u', 'origin', 'main']);
      other = await clone('theirs');
    });

    tearDown(() => root.delete(recursive: true));

    test('knows whether the last commit is on the upstream branch', () async {
      expect(await repo.headIsPushed(), isTrue);
      await git(repo, ['commit', '-q', '--allow-empty', '-m', 'second']);
      expect(await repo.headIsPushed(), isFalse);
      await git(repo, ['checkout', '-q', '-b', 'no-upstream']);
      expect(await repo.headIsPushed(), isFalse);
    });

    test('amending without files changes only the message, even with something staged', () async {
      File('${repo.path}/staged.txt').writeAsStringSync('x\n');
      await git(repo, ['add', 'staged.txt']);
      await repo.commit('better', const [], amend: true);
      expect(await git(repo, ['log', '--format=%s']), 'better');
      expect(await git(repo, ['show', '--format=', '--name-only', 'HEAD']), 'a.txt');
      expect(await git(repo, ['diff', '--cached', '--name-only']), 'staged.txt');
    });

    test('an amended commit that was pushed needs a force push, and with lease is enough', () async {
      await repo.commit('better', const [], amend: true);
      expect(await repo.push((_) {}), isNot(0));
      expect(await remoteSubject(), 'first');
      expect(await repo.push((_) {}, force: PushForce.withLease), 0);
      expect(await remoteSubject(), 'better');
    });

    test('with lease keeps what others pushed since the last fetch; a plain force push does not', () async {
      await git(other, ['commit', '-q', '--allow-empty', '-m', 'theirs']);
      await git(other, ['push', '-q']);
      await repo.commit('better', const [], amend: true);
      expect(await repo.push((_) {}, force: PushForce.withLease), isNot(0));
      expect(await remoteSubject(), 'theirs');
      expect(await repo.push((_) {}, force: PushForce.always), 0);
      expect(await remoteSubject(), 'better');
    });
  });

  group('commit dialog', () {
    const file = FileChange(path: 'a.txt', kind: ChangeKind.modified);
    const warning = 'The last commit has already been pushed. Amending it replaces it, so the next push has to be a force push.';

    /// Opens the dialog; the returned list gets its result.
    Future<List<CommitResult?>> open(WidgetTester tester, _FakeRepo repo, List<FileChange> files, {bool amend = false}) async {
      final results = <CommitResult?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => results.add(await CommitDialog.show(context, repo, files, 'main', amend: amend)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    testWidgets('amends the message with no local changes', (tester) async {
      final repo = _FakeRepo();
      final results = await open(tester, repo, const [], amend: true);
      expect(find.text('the last message'), findsOneWidget);
      expect(find.text(warning), findsNothing);
      await tester.enterText(find.byType(TextField), 'better');
      await tester.pump();
      await tester.tap(find.text('Amend'));
      await tester.pumpAndSettle();
      expect(repo.committed?.$1, 'better');
      expect(repo.committed?.$3, isTrue);
      expect(results, [(push: false, amended: true, rewrotePushed: false)]);
    });

    testWidgets('amending starts with no files picked, and warns about a pushed commit', (tester) async {
      final repo = _FakeRepo(pushed: true);
      final results = await open(tester, repo, const [file], amend: true);
      expect(find.text('0 of 1 files selected'), findsOneWidget);
      expect(find.text(warning), findsOneWidget);
      await tester.tap(find.text('Amend & Push'));
      await tester.pumpAndSettle();
      expect(repo.committed?.$2, isEmpty);
      expect(results, [(push: true, amended: true, rewrotePushed: true)]);
    });

    testWidgets('a normal commit picks every file and never needs a force push', (tester) async {
      final repo = _FakeRepo(pushed: true);
      final results = await open(tester, repo, const [file]);
      expect(find.text('1 of 1 files selected'), findsOneWidget);
      expect(find.text(warning), findsNothing);
      await tester.enterText(find.byType(TextField), 'new');
      await tester.pump();
      await tester.tap(find.text('Commit & Push'));
      await tester.pumpAndSettle();
      expect(repo.committed?.$2, ['a.txt']);
      expect(results, [(push: true, amended: false, rewrotePushed: false)]);
    });
  });
}
