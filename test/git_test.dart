import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/graph/lanes.dart';

Commit _c(String h, List<String> parents) => Commit(
  hash: h,
  parents: parents,
  authorName: 'a',
  authorEmail: 'a@x',
  authorDate: DateTime(2020),
  committerName: 'a',
  commitDate: DateTime(2020),
  subject: h,
  body: '',
);

void main() {
  group('graph lanes', () {
    test('linear history stays in lane 0', () {
      final rows = computeGraph([
        _c('c', ['b']),
        _c('b', ['a']),
        _c('a', []),
      ]);
      expect(rows.map((r) => r.nodeCol), [0, 0, 0]);
      expect(rows.last.lines.where((l) => l.fromY == Edge.mid), isEmpty);
    });

    test('branch and merge use two lanes and reconverge', () {
      //   m (merge of b1, f1)
      //   |\
      //   b1 f1
      //   |/
      //   a
      final rows = computeGraph([
        _c('m', ['b1', 'f1']),
        _c('f1', ['a']),
        _c('b1', ['a']),
        _c('a', []),
      ]);
      expect(rows[0].nodeCol, 0);
      expect(rows[0].width, 2);
      expect(rows[1].nodeCol, 1); // f1 on second lane
      expect(rows[2].nodeCol, 0);
      // f1's parent 'a' is first claimed by lane 1, then b1 joins it.
      expect(rows[3].nodeCol, anyOf(0, 1));
      expect(rows[3].width, 1 + rows[3].nodeCol);
    });

    test('two branch heads get different colors', () {
      final rows = computeGraph([
        _c('x', ['a']),
        _c('y', ['a']),
        _c('a', []),
      ]);
      expect(rows[0].nodeColor, isNot(rows[1].nodeColor));
    });
  });

  group('parsers', () {
    test('name-status -z with rename', () {
      final f = GitRepository.parseNameStatusZ('M\x00a.txt\x00R100\x00old.txt\x00new.txt\x00A\x00b.txt\x00');
      expect(f.map((e) => e.path), ['a.txt', 'new.txt', 'b.txt']);
      expect(f[1].oldPath, 'old.txt');
      expect(f[1].kind, ChangeKind.renamed);
    });

    test('numstat -z with rename and binary', () {
      final m = GitRepository.parseNumstatZ('3\t1\ta.txt\x00-\t-\timg.png\x000\t0\t\x00old.txt\x00new.txt\x00');
      expect(m['a.txt'], (3, 1));
      expect(m['img.png'], (null, null));
      expect(m['new.txt'], (0, 0));
    });

    test('status -z', () {
      final f = GitRepository.parseStatusZ(' M mod.txt\x00?? new.txt\x00R  to.txt\x00from.txt\x00UU c.txt\x00');
      final byPath = {for (final x in f) x.path: x};
      expect(byPath['mod.txt']!.kind, ChangeKind.modified);
      expect(byPath['new.txt']!.kind, ChangeKind.untracked);
      expect(byPath['to.txt']!.oldPath, 'from.txt');
      expect(byPath['c.txt']!.kind, ChangeKind.conflicted);
    });

    test('unified diff line numbers', () {
      final d = GitRepository.parseDiff('diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n');
      expect(d.added, 1);
      expect(d.removed, 1);
      final added = d.lines.firstWhere((l) => l.kind == DiffLineKind.added);
      expect(added.newNo, 2);
      expect(added.text, 'TWO');
    });
  });

  group('against a real repository', () {
    late Directory dir;
    late GitRepository repo;

    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: dir.path);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sprig_test');
      repo = GitRepository(dir.path);
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      // Git for Windows turns this on by default, which would check files out with \r\n.
      await git(['config', 'core.autocrlf', 'false']);
    });

    tearDown(() => dir.delete(recursive: true));

    test('init creates a repo, optionally with an initial commit', () async {
      final empty = '${dir.path}/fresh';
      final r1 = await GitRepository.init(empty, branch: 'trunk', initialCommit: true);
      final log = await r1.log();
      expect(log.single.subject, 'Initial commit');
      expect(File('$empty/README.md').existsSync(), isTrue);
      expect((await r1.state()).currentBranch, 'trunk');

      final bare = '${dir.path}/nocommit';
      final r2 = await GitRepository.init(bare);
      expect(await r2.log(), isEmpty);
      // Compared as folders: on Windows git writes the path with / and without 8.3 short names.
      final root = await GitRepository.findRoot(bare);
      expect(root, isNotNull);
      expect(await FileSystemEntity.identical(root!, bare), isTrue, reason: '$root is not $bare');
    });

    test('empty repo has no commits', () async {
      expect(await repo.log(), isEmpty);
      final s = await repo.state();
      expect(s.headHash, isEmpty);
    });

    test('commit, branch, merge, and read it back', () async {
      File('${dir.path}/a.txt').writeAsStringSync('one\ntwo\n');
      expect((await repo.status()).single.kind, ChangeKind.untracked);
      await repo.commit('first\n\nbody text', await repo.status());

      await repo.createBranch('feature', 'HEAD', checkout: true);
      File('${dir.path}/a.txt').writeAsStringSync('one\nTWO\n');
      File('${dir.path}/b.txt').writeAsStringSync('b\n');
      await repo.commit('feature work', await repo.status());
      await repo.checkout('main');
      File('${dir.path}/c.txt').writeAsStringSync('c\n');
      await repo.commit('main work', await repo.status());
      await repo.merge('feature', noFf: true);

      final log = await repo.log();
      expect(log, hasLength(4));
      expect(log.first.isMerge, isTrue);
      expect(log.last.subject, 'first');
      expect(log.last.body, 'body text');

      final rows = computeGraph(log);
      expect(rows.map((r) => r.width).reduce((a, b) => a > b ? a : b), 2);

      final refs = await repo.refs();
      expect(refs.where((r) => r.isCurrent).single.name, 'main');

      final featureCommit = log.firstWhere((c) => c.subject == 'feature work');
      final files = await repo.commitFiles(featureCommit);
      expect(files.map((f) => f.path).toSet(), {'a.txt', 'b.txt'});
      final a = files.firstWhere((f) => f.path == 'a.txt');
      expect((a.added, a.deleted), (1, 1));
      final diff = await repo.commitFileDiff(featureCommit, a);
      expect(diff.lines.where((l) => l.kind == DiffLineKind.added).single.text, 'TWO');

      // Root commit files work too.
      expect((await repo.commitFiles(log.last)).single.path, 'a.txt');
    });

    test('working tree diff, discard, stash', () async {
      File('${dir.path}/a.txt').writeAsStringSync('one\n');
      await repo.commit('init', await repo.status());
      File('${dir.path}/a.txt').writeAsStringSync('one\nmore\n');
      File('${dir.path}/new.txt').writeAsStringSync('n\n');
      final st = await repo.status();
      expect(st, hasLength(2));
      final d = await repo.workingFileDiff(st.firstWhere((f) => f.path == 'a.txt'));
      expect(d.added, 1);
      final dn = await repo.workingFileDiff(st.firstWhere((f) => f.path == 'new.txt'));
      expect(dn.added, 1);

      await repo.stashPush(message: 'wip');
      expect(await repo.status(), isEmpty);
      final stashes = await repo.stashes();
      expect(stashes.single.message, contains('wip'));
      await repo.stashApply(stashes.single, pop: true);
      expect(await repo.status(), hasLength(2));

      await repo.discard(await repo.status());
      expect(await repo.status(), isEmpty);
    });

    test('log scopes: current, explicit refs, first parent, compressed', () async {
      File('${dir.path}/a.txt').writeAsStringSync('1\n');
      await repo.commit('base', await repo.status());
      await repo.createBranch('side', 'HEAD', checkout: true);
      File('${dir.path}/s.txt').writeAsStringSync('s\n');
      await repo.commit('side work', await repo.status());
      await repo.checkout('main');
      File('${dir.path}/m.txt').writeAsStringSync('m\n');
      await repo.commit('main work', await repo.status());

      expect((await repo.log()).map((c) => c.subject), ['main work', 'base']);
      expect((await repo.log(revs: ['refs/heads/side'])).map((c) => c.subject), ['side work', 'base']);
      expect(await repo.log(revs: ['--branches', 'HEAD']), hasLength(3));

      await repo.merge('side', noFf: true);
      final fp = await repo.log(firstParent: true);
      expect(fp.map((c) => c.subject), isNot(contains('side work')));
      expect(fp.every((c) => c.parents.length <= 1), isTrue);
      expect((await repo.log(noMerges: true)).any((c) => c.isMerge), isFalse);

      await repo.createTag('v1', 'HEAD~1');
      final compressed = await repo.log(revs: ['--branches', '--tags'], simplifyByDecoration: true);
      expect(compressed.length, lessThan(5));
    });

    test('compare, path history, blame, show, reflog, path search', () async {
      File('${dir.path}/a.txt').writeAsStringSync('one\ntwo\n');
      File('${dir.path}/b.txt').writeAsStringSync('b\n');
      await repo.commit('first', await repo.status());
      File('${dir.path}/b.txt').writeAsStringSync('b2\n');
      await repo.commit('touch b', await repo.status());
      File('${dir.path}/a.txt').writeAsStringSync('one\nTWO\nthree\n');
      await repo.commit('edit a', await repo.status());
      final log = await repo.log();
      final first = log.last.hash, last = log.first.hash;

      final files = await repo.diffFiles(first, last);
      expect(files.map((f) => f.path).toSet(), {'a.txt', 'b.txt'});
      final d = await repo.diffFile(first, last, files.firstWhere((f) => f.path == 'a.txt'));
      expect(d.added, 2);

      File('${dir.path}/a.txt').writeAsStringSync('changed\n');
      expect((await repo.diffFiles(last, null)).single.path, 'a.txt');

      // Path history skips 'touch b' and its parent links are rewritten.
      final hist = await repo.log(path: 'a.txt');
      expect(hist.map((c) => c.subject), ['edit a', 'first']);
      expect(hist.first.parents, [hist.last.hash]);
      expect(computeGraph(hist).every((r) => r.width == 1), isTrue);
      final follow = await repo.log(path: 'a.txt', follow: true);
      expect(follow.first.parents, [follow.last.hash]);

      final blame = await repo.blame(last, 'a.txt');
      expect(blame.map((l) => l.text), ['one', 'TWO', 'three']);
      expect(blame[0].commit.summary, 'first');
      expect(blame[1].commit.summary, 'edit a');
      expect(blame[1].commit.previous, log[1].hash); // the parent of 'edit a'
      expect((await repo.blame(null, 'a.txt')).single.commit.isUncommitted, isTrue);

      expect(String.fromCharCodes(await repo.showFile(first, 'a.txt')), 'one\ntwo\n');

      final rl = await repo.reflog('HEAD');
      expect(rl.first.hash, last);
      expect(rl.first.action, startsWith('commit'));

      expect(await repo.hashesTouchingPath(['HEAD'], 'B.TX'), {log[1].hash, first});
    });

    test('resolve conflicts with ours/theirs and continue a cherry-pick', () async {
      File('${dir.path}/c.txt').writeAsStringSync('base\n');
      await repo.commit('base', await repo.status());
      await repo.createBranch('other', 'HEAD');
      File('${dir.path}/c.txt').writeAsStringSync('mine\n');
      await repo.commit('mine', await repo.status());
      await repo.checkout('other');
      File('${dir.path}/c.txt').writeAsStringSync('theirs\n');
      await repo.commit('theirs', await repo.status());
      final theirs = (await repo.log()).first.hash;
      await repo.checkout('main');

      await expectLater(repo.cherryPick(theirs), throwsA(isA<GitException>()));
      expect((await repo.state()).operation, 'CHERRY-PICKING');
      expect((await repo.status()).single.kind, ChangeKind.conflicted);

      await repo.resolveWith('c.txt', ours: false);
      expect(File('${dir.path}/c.txt').readAsStringSync(), 'theirs\n');
      expect((await repo.status()).single.kind, isNot(ChangeKind.conflicted));
      await repo.continueOperation('CHERRY-PICKING');
      expect((await repo.state()).operation, isNull);
      expect((await repo.log()).first.subject, 'theirs');
    });

    test('amend replaces last commit', () async {
      File('${dir.path}/a.txt').writeAsStringSync('1\n');
      await repo.commit('typo', await repo.status());
      await repo.commit('fixed', const [], amend: true);
      final log = await repo.log();
      expect(log.single.subject, 'fixed');
    });
  });
}
