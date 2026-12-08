import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/git/repository.dart';

/// "Checkout as local branch" on a remote branch whose local branch already exists.
void main() {
  late Directory dir;
  late GitRepository repo;
  late String a; // older commit
  late String b; // newer commit, child of a

  Future<String> git(List<String> args) async {
    final r = await Process.run('git', args, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    return (r.stdout as String).trim();
  }

  Future<String> head() => git(['rev-parse', 'HEAD']);
  Future<String> branchAt(String name) => git(['rev-parse', 'refs/heads/$name']);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sprig_checkout');
    repo = GitRepository(dir.path);
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.name', 'Tester']);
    await git(['config', 'user.email', 't@example.com']);
    await git(['config', 'commit.gpgsign', 'false']);
    await git(['commit', '-q', '--allow-empty', '-m', 'a']);
    a = await head();
    await git(['commit', '-q', '--allow-empty', '-m', 'b']);
    b = await head();
  });

  tearDown(() => dir.delete(recursive: true));

  test('current local branch behind its remote is fast-forwarded', () async {
    await git(['update-ref', 'refs/remotes/origin/main', b]);
    await git(['reset', '-q', '--hard', a]);

    expect(await repo.compareWithRemote('origin/main'), (ahead: 0, behind: 1));
    expect(await repo.checkoutRemote('origin/main'), RemoteCheckout.fastForwarded);

    expect(await head(), b);
    expect(await git(['branch', '--show-current']), 'main');
  });

  test('other local branch behind its remote is switched to and fast-forwarded', () async {
    await git(['update-ref', 'refs/remotes/origin/main', b]);
    await git(['branch', 'other', b]);
    await git(['checkout', '-q', 'other']);
    await git(['branch', '-f', 'main', a]);

    expect(await repo.checkoutRemote('origin/main'), RemoteCheckout.fastForwarded);

    expect(await git(['branch', '--show-current']), 'main');
    expect(await head(), b);
  });

  test('local branch ahead of its remote is switched to unchanged', () async {
    await git(['update-ref', 'refs/remotes/origin/main', a]);
    await git(['checkout', '-q', '-b', 'other', a]);

    expect(await repo.compareWithRemote('origin/main'), (ahead: 1, behind: 0));
    expect(await repo.checkoutRemote('origin/main'), RemoteCheckout.switched);

    expect(await git(['branch', '--show-current']), 'main');
    expect(await branchAt('main'), b);
  });

  group('diverged local branch', () {
    late String remote;

    setUp(() async {
      // origin/main gets its own commit on top of a; main keeps b.
      await git(['checkout', '-q', '--detach', a]);
      await git(['commit', '-q', '--allow-empty', '-m', 'remote']);
      remote = await head();
      await git(['update-ref', 'refs/remotes/origin/main', remote]);
      await git(['checkout', '-q', 'main']);
    });

    test('is left alone by default', () async {
      expect(await repo.compareWithRemote('origin/main'), (ahead: 1, behind: 1));
      expect(await repo.checkoutRemote('origin/main'), RemoteCheckout.switched);
      expect(await branchAt('main'), b);
    });

    test('is moved to the remote with resetLocal', () async {
      expect(await repo.checkoutRemote('origin/main', resetLocal: true), RemoteCheckout.reset);
      expect(await branchAt('main'), remote);
      expect(await git(['branch', '--show-current']), 'main');
    });
  });

  test('missing local branch is created tracking the remote', () async {
    // --track needs the remote to be configured, not just its refs.
    await git(['remote', 'add', 'origin', 'https://example.invalid/repo.git']);
    await git(['update-ref', 'refs/remotes/origin/feature/x', a]);

    expect(await repo.compareWithRemote('origin/feature/x'), isNull);
    expect(await repo.checkoutRemote('origin/feature/x'), RemoteCheckout.created);

    expect(await git(['branch', '--show-current']), 'feature/x');
    expect(await head(), a);
    expect(await git(['rev-parse', '--abbrev-ref', 'feature/x@{upstream}']), 'origin/feature/x');
  });

  test('uncommitted changes that would be overwritten stop the fast-forward', () async {
    File('${dir.path}/f.txt').writeAsStringSync('remote\n');
    await git(['add', 'f.txt']);
    await git(['commit', '-q', '-m', 'add f']);
    await git(['update-ref', 'refs/remotes/origin/main', await head()]);
    await git(['reset', '-q', '--hard', b]);
    File('${dir.path}/f.txt').writeAsStringSync('mine\n');

    await expectLater(repo.checkoutRemote('origin/main'), throwsA(isA<GitException>()));
    expect(await branchAt('main'), b);
    expect(File('${dir.path}/f.txt').readAsStringSync(), 'mine\n');
  });
}
