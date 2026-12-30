import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

class GitException implements Exception {
  final List<String> args;
  final int exitCode;
  final String stderr;
  GitException(this.args, this.exitCode, this.stderr);

  String get message {
    final s = stderr.trim();
    return s.isEmpty ? 'git ${args.join(' ')} failed (exit $exitCode)' : s;
  }

  @override
  String toString() => message;
}

const _fs = '\x1f';
const _rs = '\x1e';

/// What [GitRepository.checkoutRemote] did with the local branch.
enum RemoteCheckout {
  /// No local branch existed; a tracking branch was created.
  created,

  /// Switched to the local branch as it was (already up to date, or it has its own commits).
  switched,

  /// The local branch was behind and was moved forward to the remote.
  fastForwarded,

  /// The local branch was moved to the remote, dropping its own commits.
  reset,
}

/// Thin wrapper over the `git` command line. All calls are async and safe to
/// run from the UI isolate; git does the heavy lifting in its own process.
class GitRepository {
  final String path;
  GitRepository(this.path);

  static const _env = {
    'GIT_TERMINAL_PROMPT': '0', // never hang waiting for a password on stdin
    'GIT_OPTIONAL_LOCKS': '0', // read-only commands shouldn't fight the user's shell
  };

  static const _baseArgs = ['-c', 'core.quotepath=off', '-c', 'color.ui=false'];

  String get name => p.basename(path);

  Future<String> run(List<String> args, {bool allowFail = false, String? stdin, Set<int> okCodes = const {0}}) async {
    final ProcessResult r;
    if (stdin == null) {
      r = await Process.run(
        'git',
        [..._baseArgs, ...args],
        workingDirectory: path,
        environment: _env,
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      );
    } else {
      final proc = await Process.start('git', [..._baseArgs, ...args], workingDirectory: path, environment: _env);
      proc.stdin.add(utf8.encode(stdin));
      await proc.stdin.close();
      final out = proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
      final err = proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
      r = ProcessResult(proc.pid, await proc.exitCode, await out, await err);
    }
    if (!okCodes.contains(r.exitCode) && !allowFail) {
      throw GitException(args, r.exitCode, r.stderr as String);
    }
    return r.stdout as String;
  }

  /// Runs a long operation (fetch/pull/push...) and streams its output.
  Future<int> stream(List<String> args, void Function(String line) onLine) async {
    final proc = await Process.start('git', [..._baseArgs, ...args], workingDirectory: path, environment: _env);
    void pump(Stream<List<int>> s) {
      // git progress uses \r to redraw; treat it as a line break.
      s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((l) {
        for (final part in l.split('\r')) {
          if (part.trim().isNotEmpty) onLine(part);
        }
      });
    }

    pump(proc.stdout);
    pump(proc.stderr);
    return proc.exitCode;
  }

  // ---------------------------------------------------------------- discovery

  /// Returns the top-level directory of the work tree containing [dir], or null.
  static Future<String?> findRoot(String dir) async {
    try {
      final r = await Process.run('git', ['rev-parse', '--show-toplevel'], workingDirectory: dir);
      if (r.exitCode != 0) return null;
      return (r.stdout as String).trim();
    } catch (_) {
      return null;
    }
  }

  /// The branch name `git init` would use (from init.defaultBranch), or "main".
  static Future<String> defaultBranchName() async {
    try {
      final r = await Process.run('git', ['config', '--get', 'init.defaultBranch']);
      final v = (r.stdout as String).trim();
      return v.isEmpty ? 'main' : v;
    } catch (_) {
      return 'main';
    }
  }

  /// Creates a new repository in [dir] (created if missing) and returns it.
  /// With [initialCommit], everything already in the folder is committed;
  /// an empty folder gets a README.md so the first commit isn't empty.
  static Future<GitRepository> init(String dir, {String branch = 'main', bool initialCommit = false}) async {
    await Directory(dir).create(recursive: true);
    final r = await Process.run('git', ['init', '-b', branch, dir], environment: _env);
    if (r.exitCode != 0) throw GitException(['init', '-b', branch, dir], r.exitCode, r.stderr as String);
    final repo = GitRepository(dir);
    if (initialCommit) {
      final hasFiles = Directory(dir).listSync().any((e) => p.basename(e.path) != '.git');
      if (!hasFiles) File(p.join(dir, 'README.md')).writeAsStringSync('# ${p.basename(dir)}\n');
      await repo.run(['add', '-A']);
      await repo.run(['commit', '-m', 'Initial commit']);
    }
    return repo;
  }

  static Future<int> clone(String url, String dest, void Function(String) onLine) async {
    final proc = await Process.start('git', ['clone', '--progress', url, dest], environment: _env);
    for (final s in [proc.stdout, proc.stderr]) {
      s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((l) {
        for (final part in l.split('\r')) {
          if (part.trim().isNotEmpty) onLine(part);
        }
      });
    }
    return proc.exitCode;
  }

  // ---------------------------------------------------------------- reading

  static const _logFormat = '%H$_fs%P$_fs%an$_fs%ae$_fs%at$_fs%cn$_fs%ct$_fs%s$_fs%b$_rs';

  /// [revs] are the starting points, e.g. `['HEAD']`, `['--branches', '--remotes']`
  /// or explicit ref names. [exclude] drops commits that only touch those paths.
  Future<List<Commit>> log({
    List<String> revs = const ['HEAD'],
    int limit = 2000,
    int skip = 0,
    bool firstParent = false,
    bool noMerges = false,
    bool simplifyByDecoration = false,
    String? path,
    bool follow = false,
    String? grep,
    String? author,
    List<String> exclude = const [],
  }) async {
    final args = [
      'log',
      '--topo-order',
      '--format=$_logFormat',
      '-n',
      '$limit',
      if (skip > 0) '--skip=$skip',
      if (grep != null && grep.isNotEmpty) ...['--regexp-ignore-case', '--grep=$grep'],
      if (author != null && author.isNotEmpty) '--author=$author',
      if (firstParent) '--first-parent',
      if (noMerges) '--no-merges',
      if (simplifyByDecoration) '--simplify-by-decoration',
      // For path-limited logs, --parents makes %P show rewritten parents
      // (the previous commit that touched the path), so the graph stays connected.
      // --follow can't rewrite parents; the caller prunes them instead.
      if (path != null) follow ? '--follow' : '--parents',
      ...revs,
      if (path != null) ...['--', path],
      // Leaves out commits that change nothing outside these paths.
      if (path == null && exclude.isNotEmpty) ...['--', '.', for (final e in exclude) ':(exclude)$e'],
    ];
    try {
      var commits = parseLog(await run(args));
      if (path != null && follow) commits = pruneParents(commits);
      if (!firstParent) return commits;
      // Only follow first parents so the graph doesn't open lanes for merged-in branches.
      return [
        for (final c in commits) c.parents.length > 1 ? c.withParents([c.parents.first]) : c,
      ];
    } on GitException catch (e) {
      // Fresh repository without commits.
      if (e.stderr.contains('does not have any commits') || e.stderr.contains("ambiguous argument 'HEAD'")) {
        return const [];
      }
      rethrow;
    }
  }

  /// Drops parents that aren't in [commits], so graph lanes end instead of dangling.
  static List<Commit> pruneParents(List<Commit> commits) {
    final have = {for (final c in commits) c.hash};
    final out = <Commit>[];
    for (var i = 0; i < commits.length; i++) {
      final c = commits[i];
      var ps = c.parents.where(have.contains).toList();
      // With --follow, link to the next listed commit to keep a continuous line.
      if (ps.isEmpty && i + 1 < commits.length) ps = [commits[i + 1].hash];
      out.add(ps.length == c.parents.length && ps.every(c.parents.contains) ? c : c.withParents(ps));
    }
    return out;
  }

  static List<Commit> parseLog(String out) {
    final commits = <Commit>[];
    for (var rec in out.split(_rs)) {
      rec = rec.replaceFirst(RegExp(r'^\n+'), '');
      if (rec.isEmpty) continue;
      final f = rec.split(_fs);
      if (f.length < 9) continue;
      commits.add(
        Commit(
          hash: f[0],
          parents: f[1].isEmpty ? const [] : f[1].split(' '),
          authorName: f[2],
          authorEmail: f[3],
          authorDate: DateTime.fromMillisecondsSinceEpoch(int.parse(f[4]) * 1000),
          committerName: f[5],
          commitDate: DateTime.fromMillisecondsSinceEpoch(int.parse(f[6]) * 1000),
          subject: f[7],
          body: f[8].trim(),
        ),
      );
    }
    return commits;
  }

  Future<List<GitRef>> refs() async {
    final out = await run([
      'for-each-ref',
      '--format=%(refname)%1f%(objectname)%1f%(*objectname)%1f%(HEAD)%1f%(upstream:short)%1f%(upstream:track,nobracket)',
      'refs/heads',
      'refs/remotes',
      'refs/tags',
    ]);
    return parseRefs(out);
  }

  /// Branches in the order git lists them (by name), then tags by version, oldest first.
  static List<GitRef> parseRefs(String out) {
    final refs = <GitRef>[];
    for (final line in const LineSplitter().convert(out)) {
      final f = line.split(_fs);
      if (f.length < 6) continue;
      final full = f[0];
      final target = f[2].isNotEmpty ? f[2] : f[1];
      if (full.endsWith('/HEAD')) continue;
      RefKind kind;
      String short;
      if (full.startsWith('refs/heads/')) {
        kind = RefKind.localBranch;
        short = full.substring(11);
      } else if (full.startsWith('refs/remotes/')) {
        kind = RefKind.remoteBranch;
        short = full.substring(13);
      } else if (full.startsWith('refs/tags/')) {
        kind = RefKind.tag;
        short = full.substring(10);
      } else {
        continue;
      }
      var ahead = 0, behind = 0;
      final a = RegExp(r'ahead (\d+)').firstMatch(f[5]);
      final b = RegExp(r'behind (\d+)').firstMatch(f[5]);
      if (a != null) ahead = int.parse(a.group(1)!);
      if (b != null) behind = int.parse(b.group(1)!);
      refs.add(
        GitRef(
          name: short,
          fullName: full,
          kind: kind,
          target: target,
          isCurrent: f[3] == '*',
          upstream: f[4].isEmpty ? null : f[4],
          ahead: ahead,
          behind: behind,
          annotated: kind == RefKind.tag && f[2].isNotEmpty,
        ),
      );
    }
    return [
      ...refs.where((r) => r.kind != RefKind.tag),
      ...refs.where((r) => r.kind == RefKind.tag).toList()..sort((a, b) => compareTagNames(a.name, b.name)),
    ];
  }

  Future<List<StashEntry>> stashes() async {
    final out = await run(['stash', 'list', '--format=%H$_fs%gd$_fs%gs'], allowFail: true);
    final list = <StashEntry>[];
    for (final line in const LineSplitter().convert(out)) {
      final f = line.split(_fs);
      if (f.length < 3) continue;
      final m = RegExp(r'\{(\d+)\}').firstMatch(f[1]);
      list.add(StashEntry(m == null ? list.length : int.parse(m.group(1)!), f[0], f[2]));
    }
    return list;
  }

  Future<RepoState> state() async {
    final branch = (await run(['symbolic-ref', '--short', '-q', 'HEAD'], allowFail: true)).trim();
    final head = (await run(['rev-parse', '-q', '--verify', 'HEAD'], allowFail: true)).trim();
    final gitDir = (await run(['rev-parse', '--absolute-git-dir'])).trim();
    String? op;
    bool has(String n) => FileSystemEntity.typeSync(p.join(gitDir, n)) != FileSystemEntityType.notFound;
    if (has('rebase-merge') || has('rebase-apply')) {
      op = 'REBASING';
    } else if (has('MERGE_HEAD')) {
      op = 'MERGING';
    } else if (has('CHERRY_PICK_HEAD')) {
      op = 'CHERRY-PICKING';
    } else if (has('REVERT_HEAD')) {
      op = 'REVERTING';
    }
    return RepoState(currentBranch: branch.isEmpty ? null : branch, headHash: head, operation: op);
  }

  Future<List<String>> remotes() async => const LineSplitter().convert(await run(['remote'])).where((s) => s.isNotEmpty).toList();

  /// The configured remotes with their fetch and push URLs, in `git remote` order.
  Future<List<RemoteInfo>> remoteList() async {
    final names = await remotes();
    final out = await run(['config', '-z', '--get-regexp', r'^remote\..*\.(url|pushurl)$'], okCodes: {0, 1});
    return parseRemoteConfig(names, out);
  }

  /// Parses `git config -z --get-regexp` output (`key\nvalue\0` records) into
  /// [RemoteInfo]s for [names]. Remote names may contain dots, so the name is
  /// everything between the first and the last dot of the key.
  static List<RemoteInfo> parseRemoteConfig(List<String> names, String out) {
    final urls = <String, String>{};
    final pushUrls = <String, String>{};
    for (final rec in out.split('\x00')) {
      final nl = rec.indexOf('\n');
      if (nl < 0) continue;
      final key = rec.substring(0, nl);
      final value = rec.substring(nl + 1);
      final last = key.lastIndexOf('.');
      if (!key.startsWith('remote.') || last <= 7) continue;
      final name = key.substring(7, last);
      switch (key.substring(last + 1).toLowerCase()) {
        case 'url':
          urls.putIfAbsent(name, () => value);
        case 'pushurl':
          pushUrls.putIfAbsent(name, () => value);
      }
    }
    return [for (final n in names) RemoteInfo(name: n, url: urls[n] ?? '', pushUrl: pushUrls[n])];
  }

  /// Adds remote [name] at [url], pushing to [pushUrl] instead when given.
  Future<void> addRemote(String name, String url, {String? pushUrl}) async {
    await run(['remote', 'add', '--', name, url]);
    if (pushUrl != null && pushUrl.isNotEmpty && pushUrl != url) {
      await run(['config', '--replace-all', 'remote.$name.pushurl', pushUrl]);
    }
  }

  /// Changes remote [name]: renames it to [newName] (moving its remote-tracking
  /// branches and the upstreams that point at them), sets its fetch [url], and
  /// sets or clears its separate [pushUrl] (null or the same as [url] clears it).
  Future<void> updateRemote(String name, {String? newName, required String url, String? pushUrl}) async {
    var n = name;
    if (newName != null && newName != name) {
      // No "--": older git (2.31 at least) counts it as an argument and prints usage.
      // remoteNameProblem() already rejects names that start with "-".
      await run(['remote', 'rename', name, newName]);
      n = newName;
    }
    await run(['remote', 'set-url', '--', n, url]);
    if (pushUrl == null || pushUrl.isEmpty || pushUrl == url) {
      await run(['config', '--unset-all', 'remote.$n.pushurl'], okCodes: {0, 5});
    } else {
      await run(['config', '--replace-all', 'remote.$n.pushurl', pushUrl]);
    }
  }

  /// Removes remote [name] and its remote-tracking branches. Nothing on the server changes.
  /// No "--" here either (see updateRemote); git won't create a remote whose name starts with "-".
  Future<void> removeRemote(String name) => run(['remote', 'remove', name]);

  /// Why [name] can't be used as a new remote name, or null if it can.
  static String? remoteNameProblem(String name, Iterable<String> taken) {
    if (name.isEmpty) return 'Enter a name';
    if (taken.contains(name)) return '"$name" already exists';
    if (name.startsWith('-') ||
        name.startsWith('.') ||
        name.endsWith('.') ||
        name.endsWith('.lock') ||
        name.contains('..') ||
        name.contains('@{') ||
        RegExp(r'[\s~^:?*\[\\/\x00-\x1f\x7f]').hasMatch(name)) {
      return 'Not a valid remote name';
    }
    return null;
  }

  /// Files changed by [commit] (against its first parent; root commits against the empty tree).
  Future<List<FileChange>> commitFiles(Commit commit) async {
    final range = commit.parents.isEmpty ? ['--root', commit.hash] : [commit.parents.first, commit.hash];
    final names = await run(['diff-tree', '-r', '-M', '--no-commit-id', '--name-status', '-z', ...range]);
    final stats = await run(['diff-tree', '-r', '-M', '--no-commit-id', '--numstat', '-z', ...range]);
    return mergeStats(parseNameStatusZ(names), parseNumstatZ(stats));
  }

  static List<FileChange> parseNameStatusZ(String out) {
    final parts = out.split('\x00');
    final files = <FileChange>[];
    var i = 0;
    while (i < parts.length) {
      final status = parts[i];
      if (status.isEmpty) {
        i++;
        continue;
      }
      final kind = changeKindFromLetter(status);
      if (kind == ChangeKind.renamed || kind == ChangeKind.copied) {
        if (i + 2 >= parts.length) break;
        files.add(FileChange(kind: kind, oldPath: parts[i + 1], path: parts[i + 2]));
        i += 3;
      } else {
        if (i + 1 >= parts.length) break;
        files.add(FileChange(kind: kind, path: parts[i + 1]));
        i += 2;
      }
    }
    return files;
  }

  /// Returns path -> (added, deleted); binary files map to (null, null).
  static Map<String, (int?, int?)> parseNumstatZ(String out) {
    final parts = out.split('\x00');
    final map = <String, (int?, int?)>{};
    var i = 0;
    while (i < parts.length) {
      final rec = parts[i];
      if (rec.isEmpty) {
        i++;
        continue;
      }
      final f = rec.split('\t');
      if (f.length < 3) {
        i++;
        continue;
      }
      final a = int.tryParse(f[0]);
      final d = int.tryParse(f[1]);
      if (f[2].isEmpty) {
        // rename: "a\td\t\0old\0new\0"
        if (i + 2 < parts.length) map[parts[i + 2]] = (a, d);
        i += 3;
      } else {
        map[f[2]] = (a, d);
        i++;
      }
    }
    return map;
  }

  static List<FileChange> mergeStats(List<FileChange> files, Map<String, (int?, int?)> stats) => [
    for (final f in files)
      if (stats[f.path] case final s?) f.withStats(s.$1, s.$2) else f,
  ];

  /// Files that differ between [from] and [to] (`null` = working tree).
  Future<List<FileChange>> diffFiles(String from, String? to) async {
    final range = [from, ?to];
    final names = await run(['diff', '-M', '--name-status', '-z', ...range]);
    final stats = await run(['diff', '-M', '--numstat', '-z', ...range]);
    return mergeStats(parseNameStatusZ(names), parseNumstatZ(stats));
  }

  Future<FileDiff> diffFile(String from, String? to, FileChange file, {int context = 3}) async {
    final out = await run(['diff', '-M', '-U$context', from, ?to, '--', ?file.oldPath, file.path]);
    return parseDiff(out);
  }

  /// Raw bytes of [path] at [rev] (binary-safe).
  Future<List<int>> showFile(String rev, String path) async {
    final r = await Process.run(
      'git',
      [..._baseArgs, 'show', '$rev:$path'],
      workingDirectory: this.path,
      environment: _env,
      stdoutEncoding: null,
      stderrEncoding: const Utf8Codec(allowMalformed: true),
    );
    if (r.exitCode != 0) throw GitException(['show', '$rev:$path'], r.exitCode, r.stderr as String);
    return r.stdout as List<int>;
  }

  /// Blames [path] at [rev], or the working-tree file when [rev] is null.
  Future<List<BlameLine>> blame(String? rev, String path) async {
    final out = await run(['blame', '--porcelain', '-M', '-C', ?rev, '--', path]);
    return parseBlame(out);
  }

  static List<BlameLine> parseBlame(String out) {
    final info = <String, BlameCommit>{};
    final lines = <BlameLine>[];
    final headerRe = RegExp(r'^([0-9a-f]{40}) (\d+) (\d+)');
    String? cur;
    var pending = <String, String>{};
    var lineNo = 0;
    for (final l in const LineSplitter().convert(out)) {
      if (l.startsWith('\t')) {
        final h = cur!;
        if (!info.containsKey(h)) {
          info[h] = BlameCommit(
            hash: h,
            author: pending['author'] ?? '',
            authorEmail: (pending['author-mail'] ?? '').replaceAll(RegExp(r'[<>]'), ''),
            date: DateTime.fromMillisecondsSinceEpoch(int.tryParse(pending['author-time'] ?? '0')! * 1000),
            summary: pending['summary'] ?? '',
            previous: pending['previous']?.split(' ').first,
            previousPath: pending['previous']?.split(' ').skip(1).join(' '),
            filename: pending['filename'] ?? '',
          );
        }
        lines.add(BlameLine(info[h]!, lineNo, l.substring(1)));
        pending = {};
        continue;
      }
      final m = headerRe.firstMatch(l);
      if (m != null) {
        cur = m.group(1);
        lineNo = int.parse(m.group(3)!);
        continue;
      }
      final sp = l.indexOf(' ');
      if (sp > 0) {
        pending[l.substring(0, sp)] = l.substring(sp + 1);
      } else {
        pending[l] = '';
      }
    }
    return lines;
  }

  Future<List<ReflogEntry>> reflog(String ref, {int limit = 500}) async {
    final out = await run(['reflog', 'show', '-n', '$limit', '--format=%H$_fs%gd$_fs%gs$_fs%ct$_fs%s', ref, '--'], allowFail: true);
    return [
      for (final l in const LineSplitter().convert(out))
        if (l.split(_fs) case [final h, final sel, final gs, final ct, final subj, ...])
          ReflogEntry(hash: h, selector: sel, action: gs, date: DateTime.fromMillisecondsSinceEpoch((int.tryParse(ct) ?? 0) * 1000), subject: subj),
    ];
  }

  /// Hashes of commits (reachable from [revs]) that touch a path matching [pattern].
  Future<Set<String>> hashesTouchingPath(List<String> revs, String pattern, {int limit = 20000}) async {
    final out = await run(['log', '--format=%H', '-n', '$limit', ...revs, '--', ':(glob,icase)**/*$pattern*'], allowFail: true);
    return const LineSplitter().convert(out).where((s) => s.isNotEmpty).toSet();
  }

  Future<FileDiff> commitFileDiff(Commit commit, FileChange file, {int context = 3}) async {
    final range = commit.parents.isEmpty ? ['--root', commit.hash] : [commit.parents.first, commit.hash];
    final out = await run([
      'diff-tree',
      '-p',
      '-M',
      '--no-commit-id',
      '-U$context',
      ...range,
      '--',
      if (file.oldPath != null) file.oldPath!,
      file.path,
    ]);
    return parseDiff(out);
  }

  /// The files of the checked-out branch and new ones, without those that are ignored. A submodule, or another
  /// repository inside this one, is listed like a file.
  Future<Set<String>> listFiles() async => parseFileList(await run(['ls-files', '-z', '--cached', '--others', '--exclude-standard']));

  /// Git lists a conflicted file once for each version, and ends another repository with a slash.
  static Set<String> parseFileList(String out) => {
    for (final f in out.split('\x00'))
      if (f.isNotEmpty) f.endsWith('/') ? f.substring(0, f.length - 1) : f,
  };

  /// Working tree status (staged + unstaged + untracked).
  Future<List<FileChange>> status() async {
    final out = await run(['status', '--porcelain=v1', '-z', '--untracked-files=all']);
    final files = parseStatusZ(out);
    if (files.isEmpty) return files;
    final hasHead = (await run(['rev-parse', '-q', '--verify', 'HEAD'], allowFail: true)).trim().isNotEmpty;
    if (!hasHead) return files;
    final stats = parseNumstatZ(await run(['diff', 'HEAD', '-M', '--numstat', '-z'], allowFail: true));
    return mergeStats(files, stats);
  }

  static List<FileChange> parseStatusZ(String out) {
    final parts = out.split('\x00');
    final files = <FileChange>[];
    var i = 0;
    while (i < parts.length) {
      final rec = parts[i];
      if (rec.length < 4) {
        i++;
        continue;
      }
      final x = rec[0], y = rec[1];
      final path = rec.substring(3);
      String? oldPath;
      if (x == 'R' || x == 'C' || y == 'R' || y == 'C') {
        oldPath = i + 1 < parts.length ? parts[i + 1] : null;
        i += 2;
      } else {
        i++;
      }
      ChangeKind kind;
      if (x == '?' && y == '?') {
        kind = ChangeKind.untracked;
      } else if (x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D')) {
        kind = ChangeKind.conflicted;
      } else {
        kind = changeKindFromLetter(x != ' ' ? x : y);
      }
      files.add(FileChange(path: path, oldPath: oldPath, kind: kind, staged: x != ' ' && x != '?', unstaged: y != ' '));
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<FileDiff> workingFileDiff(FileChange file, {int context = 3}) async {
    if (file.kind == ChangeKind.untracked) {
      final out = await run(['diff', '--no-index', '-U$context', '--', '/dev/null', file.path], okCodes: {0, 1});
      return parseDiff(out);
    }
    final hasHead = (await run(['rev-parse', '-q', '--verify', 'HEAD'], allowFail: true)).trim().isNotEmpty;
    final out = await run([
      'diff',
      if (hasHead) 'HEAD' else '--cached',
      '-M',
      '-U$context',
      '--',
      if (file.oldPath != null) file.oldPath!,
      file.path,
    ]);
    return parseDiff(out);
  }

  static FileDiff parseDiff(String out) {
    final lines = <DiffLine>[];
    var oldNo = 0, newNo = 0, added = 0, removed = 0;
    var binary = false;
    var inHunk = false;
    final hunkRe = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
    for (final l in const LineSplitter().convert(out)) {
      if (l.startsWith('@@')) {
        final m = hunkRe.firstMatch(l);
        if (m != null) {
          oldNo = int.parse(m.group(1)!);
          newNo = int.parse(m.group(2)!);
        }
        inHunk = true;
        lines.add(DiffLine(DiffLineKind.hunkHeader, l));
        continue;
      }
      if (l.startsWith('diff --git')) {
        inHunk = false;
        continue;
      }
      if (!inHunk) {
        if (l.startsWith('Binary files')) binary = true;
        // Hide the noisy header lines but keep renames/mode changes visible.
        if (l.startsWith('rename ') ||
            l.startsWith('new file') ||
            l.startsWith('deleted file') ||
            l.startsWith('old mode') ||
            l.startsWith('new mode') ||
            l.startsWith('Binary files') ||
            l.startsWith('similarity')) {
          lines.add(DiffLine(DiffLineKind.meta, l));
        }
        continue;
      }
      if (l.startsWith('+')) {
        lines.add(DiffLine(DiffLineKind.added, l.substring(1), newNo: newNo++));
        added++;
      } else if (l.startsWith('-')) {
        lines.add(DiffLine(DiffLineKind.removed, l.substring(1), oldNo: oldNo++));
        removed++;
      } else if (l.startsWith('\\')) {
        lines.add(DiffLine(DiffLineKind.meta, l));
      } else {
        lines.add(DiffLine(DiffLineKind.context, l.isEmpty ? '' : l.substring(1), oldNo: oldNo++, newNo: newNo++));
      }
    }
    return FileDiff(lines, isBinary: binary, added: added, removed: removed);
  }

  /// What `git add -A` would pick up right now (respecting .gitignore), and
  /// what is being ignored (collapsed to directories). Sizes are in bytes;
  /// a size of -1 marks a nested repository.
  Future<({List<(String, int)> included, List<String> ignored})> previewUntracked() async {
    final inc = await run(['ls-files', '-o', '--exclude-standard', '-z']);
    final ign = await run(['ls-files', '-o', '-i', '--exclude-standard', '--directory', '-z']);
    final included = <(String, int)>[];
    for (final f in inc.split('\x00')) {
      if (f.isEmpty) continue;
      final full = p.join(path, f);
      if (f.endsWith('/')) {
        included.add((f, -1));
      } else {
        int size;
        try {
          size = File(full).lengthSync();
        } catch (_) {
          size = 0;
        }
        included.add((f, size));
      }
    }
    return (included: included, ignored: ign.split('\x00').where((s) => s.isNotEmpty).toList());
  }

  /// Stages everything (respecting .gitignore) and makes the first commit.
  Future<void> commitAll(String message) async {
    await run(['add', '-A']);
    await run(['commit', '-F', '-'], stdin: message);
  }

  Future<String> lastCommitMessage() async => (await run(['log', '-1', '--format=%B'], allowFail: true)).trim();

  // ---------------------------------------------------------------- writing

  /// Whether the upstream branch already has the current commit, so that amending it needs a force push.
  Future<bool> headIsPushed() async {
    try {
      await run(['merge-base', '--is-ancestor', 'HEAD', '@{upstream}']);
      return true;
    } on GitException {
      return false; // Not there, or there is no upstream.
    }
  }

  Future<void> commit(String message, List<FileChange> files, {bool amend = false}) async {
    final paths = <String>{
      for (final f in files) ...[f.path, if (f.oldPath != null) f.oldPath!],
    }.toList();
    if (paths.isNotEmpty) await run(['add', '-A', '--', ...paths]);
    await run([
      'commit',
      if (amend) '--amend',
      // Without files only the message changes, even if something is staged.
      if (amend && paths.isEmpty) '--only',
      '-F',
      '-',
      if (paths.isNotEmpty) ...['--', ...paths],
    ], stdin: message);
  }

  Future<void> discard(List<FileChange> files) async {
    final untracked = files.where((f) => f.kind == ChangeKind.untracked).map((f) => f.path).toList();
    final tracked = <String>{
      for (final f in files.where((f) => f.kind != ChangeKind.untracked)) ...[f.path, if (f.oldPath != null) f.oldPath!],
    }.toList();
    if (tracked.isNotEmpty) {
      // Unstage added files first so restore doesn't complain about them.
      await run(['reset', '-q', '--', ...tracked], allowFail: true);
      await run(['checkout', 'HEAD', '--', ...tracked], allowFail: true);
      // Files added in the index (not in HEAD) are now untracked leftovers.
      await run(['clean', '-f', '-q', '--', ...tracked], allowFail: true);
    }
    if (untracked.isNotEmpty) await run(['clean', '-f', '-q', '--', ...untracked]);
  }

  Future<void> checkout(String ref) => run(['checkout', ref]);

  /// The local branch name for a remote branch: `origin/feature/x` → `feature/x`.
  static String localNameFor(String remoteBranch) => remoteBranch.substring(remoteBranch.indexOf('/') + 1);

  /// Compares the local branch named after [remoteBranch] with it: commits only
  /// the local branch has ([ahead]) and only the remote has ([behind]).
  /// Returns null if there is no such local branch.
  Future<({int ahead, int behind})?> compareWithRemote(String remoteBranch) async {
    final local = localNameFor(remoteBranch);
    final exists = (await run(['rev-parse', '-q', '--verify', 'refs/heads/$local'], allowFail: true)).trim().isNotEmpty;
    if (!exists) return null;
    final counts = (await run([
      'rev-list',
      '--left-right',
      '--count',
      'refs/heads/$local...refs/remotes/$remoteBranch',
    ])).trim().split(RegExp(r'\s+'));
    return (ahead: int.parse(counts[0]), behind: int.parse(counts[1]));
  }

  /// Checks out [remoteBranch] as the local branch of the same name.
  ///
  /// Creates a tracking branch if there is none. An existing local branch that
  /// is only behind is fast-forwarded to the remote. One with commits of its own
  /// stays where it is, unless [resetLocal] moves it to the remote, dropping them.
  Future<RemoteCheckout> checkoutRemote(String remoteBranch, {bool resetLocal = false}) async {
    final local = localNameFor(remoteBranch);
    final cmp = await compareWithRemote(remoteBranch);
    if (cmp == null) {
      await run(['checkout', '-b', local, '--track', remoteBranch]);
      return RemoteCheckout.created;
    }
    if (cmp.behind == 0 || (cmp.ahead > 0 && !resetLocal)) {
      await run(['checkout', local]);
      return RemoteCheckout.switched;
    }
    // -B moves the branch and switches to it in one step; like any checkout it
    // refuses rather than overwrite uncommitted changes.
    await run(['checkout', '-B', local, 'refs/remotes/$remoteBranch']);
    return cmp.ahead == 0 ? RemoteCheckout.fastForwarded : RemoteCheckout.reset;
  }

  Future<void> createBranch(String name, String at, {bool checkout = false}) =>
      checkout ? run(['checkout', '-b', name, at]) : run(['branch', name, at]);

  Future<void> deleteBranch(String name, {bool force = false}) => run(['branch', force ? '-D' : '-d', name]);

  Future<void> deleteRemoteBranch(String remoteBranch) {
    final i = remoteBranch.indexOf('/');
    return run(['push', remoteBranch.substring(0, i), '--delete', remoteBranch.substring(i + 1)]);
  }

  Future<void> renameBranch(String from, String to) => run(['branch', '-m', from, to]);

  Future<void> createTag(String name, String at, {String? message}) =>
      message == null || message.isEmpty ? run(['tag', name, at]) : run(['tag', '-a', name, '-F', '-', at], stdin: message);

  /// The message of the annotated tag [name], without its signature.
  Future<TagNotes> tagNotes(String name) async {
    final args = [
      'for-each-ref',
      '--format=%(objecttype)%1f%(taggername)%1f%(taggerdate:unix)%1f%(contents:signature)%1f%(contents)',
      'refs/tags/$name',
    ];
    final f = (await run(args)).split(_fs);
    if (f.length < 5 || f[0] != 'tag') throw GitException(args, 0, 'There is no annotated tag "$name".');
    final seconds = int.tryParse(f[2]);
    final text = f.skip(4).join(_fs);
    return TagNotes(
      text: (f[3].isEmpty ? text : text.replaceFirst(f[3], '')).trim(),
      tagger: f[1],
      date: seconds == null ? null : DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
    );
  }

  Future<void> deleteTag(String name) => run(['tag', '-d', name]);

  Future<void> merge(String ref, {bool noFf = false}) => run(['merge', if (noFf) '--no-ff', '--no-edit', ref]);

  Future<void> rebase(String onto) => run(['rebase', onto]);

  Future<void> cherryPick(String hash) => run(['cherry-pick', hash]);

  Future<void> revert(String hash, {bool isMerge = false}) => run([
    'revert',
    '--no-edit',
    if (isMerge) ...['-m', '1'],
    hash,
  ]);

  Future<void> reset(String hash, String mode) => run(['reset', '--$mode', hash]);

  /// Resolves a conflicted file by taking one side. A side that deleted the file removes it.
  Future<void> resolveWith(String path, {required bool ours}) async {
    try {
      await run(['checkout', ours ? '--ours' : '--theirs', '--', path]);
      await run(['add', '--', path]);
    } on GitException catch (e) {
      if (e.stderr.contains('does not have') || e.stderr.contains('version')) {
        await run(['rm', '-q', '--', path]);
      } else {
        rethrow;
      }
    }
  }

  Future<void> markResolved(List<String> paths) => run(['add', '--', ...paths]);

  /// Merge tool to use: the configured merge.tool, else the first installed one we know.
  Future<String?> mergeTool() async {
    final configured = (await run(['config', '--get', 'merge.tool'], allowFail: true)).trim();
    if (configured.isNotEmpty) return configured;
    final candidates = Platform.isWindows
        ? const {'tortoisemerge': 'TortoiseGitMerge', 'kdiff3': 'kdiff3', 'meld': 'meld', 'bc': 'BComp', 'p4merge': 'p4merge'}
        : const {'meld': 'meld', 'kdiff3': 'kdiff3', 'bc': 'bcompare', 'p4merge': 'p4merge'};
    for (final e in candidates.entries) {
      try {
        final r = await Process.run(Platform.isWindows ? 'where' : 'which', [e.value]);
        if (r.exitCode == 0) return e.key;
      } catch (_) {}
    }
    return null;
  }

  Future<int> runMergeTool(String tool, String path, void Function(String) onLine) =>
      stream(['-c', 'mergetool.keepBackup=false', 'mergetool', '--no-prompt', '--tool=$tool', '--', path], onLine);

  /// Continues a rebase/cherry-pick/revert after conflicts are resolved (no editor).
  Future<void> continueOperation(String op) {
    final cmd = switch (op) {
      'REBASING' => 'rebase',
      'CHERRY-PICKING' => 'cherry-pick',
      'REVERTING' => 'revert',
      _ => 'merge',
    };
    return run(['-c', 'core.editor=true', cmd, '--continue']);
  }

  Future<void> abortOperation(String op) {
    switch (op) {
      case 'REBASING':
        return run(['rebase', '--abort']);
      case 'MERGING':
        return run(['merge', '--abort']);
      case 'CHERRY-PICKING':
        return run(['cherry-pick', '--abort']);
      case 'REVERTING':
        return run(['revert', '--abort']);
    }
    return Future.value();
  }

  Future<void> stashPush({String? message, bool includeUntracked = true}) => run([
    'stash',
    'push',
    if (includeUntracked) '--include-untracked',
    if (message != null && message.isNotEmpty) ...['-m', message],
  ]);

  Future<void> stashApply(StashEntry s, {bool pop = false}) => run(['stash', pop ? 'pop' : 'apply', s.ref]);

  Future<void> stashDrop(StashEntry s) => run(['stash', 'drop', s.ref]);

  Future<int> fetch(void Function(String) onLine) => stream(['fetch', '--all', '--prune', '--progress'], onLine);

  Future<int> fetchRemote(String remote, void Function(String) onLine) => stream(['fetch', '--prune', '--progress', '--', remote], onLine);

  Future<int> pull(void Function(String) onLine, {bool rebase = false}) =>
      stream(['pull', '--progress', rebase ? '--rebase' : '--no-rebase'], onLine);

  Future<int> push(void Function(String) onLine, {String? setUpstreamRemote, String? branch, PushForce force = PushForce.none, bool tags = false}) =>
      stream([
        'push',
        '--progress',
        if (force == PushForce.withLease) '--force-with-lease',
        if (force == PushForce.always) '--force',
        if (tags) '--follow-tags',
        if (setUpstreamRemote != null && branch != null) ...['-u', setUpstreamRemote, branch],
      ], onLine);

  Future<int> pushTag(String tag, String remote, void Function(String) onLine) => stream(['push', '--progress', remote, 'refs/tags/$tag'], onLine);
}
