import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../git/repository.dart';
import 'config.dart';
import 'notes.dart';

/// What git says about the release about to be made.
class ReleaseFacts {
  /// The newest release tag behind HEAD (the previous release), or null for a first release.
  final String? lastTag;

  /// A release tag already on HEAD, when HEAD has been released (or tagged in this run).
  final String? headTag;

  /// The current branch, or null when HEAD is detached.
  final String? branch;
  final String headHash;

  /// Commits since [lastTag], merges left out, oldest first.
  final List<ReleaseCommit> commits;

  /// Changed files that `allowedDirtyPaths` doesn't cover.
  final List<String> dirty;

  /// "MERGING", "REBASING", … when one is in progress.
  final String? operation;

  final String? upstream;
  final int ahead, behind;
  final List<String> remotes;

  /// The version in the configured version file, or null when there is none or it doesn't match.
  final String? fileVersion;

  /// Commits from the release an intermediate build counts from to HEAD, merges included, as
  /// `git describe` counts them: 0 when HEAD is tagged. The fourth number of an intermediate build.
  final int buildNumber;

  const ReleaseFacts({
    required this.lastTag,
    required this.headTag,
    required this.branch,
    required this.headHash,
    required this.commits,
    required this.dirty,
    required this.operation,
    required this.upstream,
    required this.ahead,
    required this.behind,
    required this.remotes,
    required this.fileVersion,
    required this.buildNumber,
  });

  String get shortHash => headHash.length > 7 ? headHash.substring(0, 7) : headHash;
}

enum CheckLevel { ok, warning, error }

class ReleaseCheck {
  final CheckLevel level;
  final String text;
  const ReleaseCheck(this.level, this.text);
}

/// The steps of a release for one repository. The dialog drives these in order.
class ReleaseRunner {
  final GitRepository repo;
  final ReleaseConfig config;
  ReleaseRunner(this.repo, this.config);

  String get _tagGlob => '${config.tagPrefix}[0-9]*';

  // ---------------------------------------------------------------- facts

  Future<ReleaseFacts> gather() async {
    final state = await repo.state();
    final headTag = await tagAt('HEAD');
    // When HEAD is already tagged, this release runs from the tag before it.
    final lastTag = await _describe(headTag == null ? 'HEAD' : 'HEAD^');
    final upstreamOut = (await repo.run(['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}'], allowFail: true)).trim();
    final upstream = upstreamOut.isEmpty || upstreamOut.contains('@{') ? null : upstreamOut;
    var ahead = 0, behind = 0;
    if (upstream != null) {
      final counts = (await repo.run(['rev-list', '--left-right', '--count', 'HEAD...@{upstream}'], allowFail: true)).trim().split(RegExp(r'\s+'));
      if (counts.length == 2) {
        ahead = int.tryParse(counts[0]) ?? 0;
        behind = int.tryParse(counts[1]) ?? 0;
      }
    }
    final changed = await repo.status();
    final allowed = [for (final g in config.allowedDirtyPaths) globToRegExp(g)];
    return ReleaseFacts(
      lastTag: lastTag,
      headTag: headTag,
      branch: state.currentBranch,
      headHash: state.headHash,
      commits: state.headHash.isEmpty ? const [] : await commitsSince(lastTag),
      dirty: [
        for (final f in changed)
          if (!allowed.any((r) => r.hasMatch(f.path))) f.path,
      ],
      operation: state.operation,
      upstream: upstream,
      ahead: ahead,
      behind: behind,
      remotes: await repo.remotes(),
      fileVersion: await readFileVersion(),
      buildNumber: headTag != null || state.headHash.isEmpty ? 0 : await _countTo(lastTag),
    );
  }

  /// The highest release tag pointing at [rev], or null.
  Future<String?> tagAt(String rev) async {
    final out = await repo.run(['tag', '--points-at', rev, '--list', _tagGlob], allowFail: true);
    final tags = const LineSplitter().convert(out).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (tags.isEmpty) return null;
    tags.sort((a, b) => _compareTags(b, a));
    return tags.first;
  }

  /// The nearest release tag reachable from [rev], following history rather than tag dates.
  Future<String?> _describe(String rev) async {
    final out = (await repo.run(['describe', '--tags', '--abbrev=0', '--match', _tagGlob, rev], allowFail: true)).trim();
    return out.isEmpty || out.contains(' ') ? null : out;
  }

  /// How many commits [tag]..HEAD holds, merges included: the count `git describe` puts after a tag.
  Future<int> _countTo(String? tag) async {
    final out = await repo.run(['rev-list', '--count', tag == null ? 'HEAD' : '$tag..HEAD'], allowFail: true);
    return int.tryParse(out.trim()) ?? 0;
  }

  /// Commits after [tag] up to HEAD, merges left out, oldest first.
  Future<List<ReleaseCommit>> commitsSince(String? tag) async {
    const us = '\x1f', rs = '\x1e';
    final out = await repo.run(['log', '--no-merges', '--reverse', '--format=%H$us%an$us%s$us%b$rs', tag == null ? 'HEAD' : '$tag..HEAD']);
    return [
      for (final rec in out.split(rs))
        if (rec.trim().isNotEmpty)
          (() {
            final f = rec.trimLeft().split(us);
            return ReleaseCommit(hash: f[0], author: f.length > 1 ? f[1] : '', subject: f.length > 2 ? f[2] : '', body: f.length > 3 ? f[3].trim() : '');
          })(),
    ];
  }

  static int _compareTags(String a, String b) {
    final va = Version.parse(a), vb = Version.parse(b);
    if (va == null || vb == null) return a.compareTo(b);
    return [va.major - vb.major, va.minor - vb.minor, va.patch - vb.patch].firstWhere((d) => d != 0, orElse: () => 0);
  }

  /// The version suggested for the next release.
  Version suggestVersion(ReleaseFacts f) {
    final last = f.lastTag == null ? null : Version.parse(f.lastTag!);
    if (last == null) return Version(config.tagPrefix, 0, 1, 0);
    // A new feature or a breaking change moves the minor number; fixes move the patch.
    final feature = f.commits.any((c) => c.breaking || c.type == 'feat');
    return feature ? last.bumpMinor() : last.bumpPatch();
  }

  // ---------------------------------------------------------------- checks

  List<ReleaseCheck> checks(ReleaseFacts f, {required String tag}) {
    final out = <ReleaseCheck>[];
    void add(CheckLevel l, String t) => out.add(ReleaseCheck(l, t));

    if (f.operation != null) add(CheckLevel.error, 'A ${f.operation!.toLowerCase()} is in progress. Finish or abort it first.');
    if (f.headHash.isEmpty) add(CheckLevel.error, 'The repository has no commits yet.');

    if (f.branch == null) {
      add(CheckLevel.warning, 'HEAD is detached, so there is no branch to push with the tag.');
    } else if (config.releaseBranches.isNotEmpty && !config.releaseBranches.contains(f.branch)) {
      add(CheckLevel.warning, 'You are on ${f.branch}; releases normally come from ${config.releaseBranches.join(' or ')}.');
    } else {
      add(CheckLevel.ok, 'On ${f.branch}.');
    }

    if (f.dirty.isEmpty) {
      add(CheckLevel.ok, 'No uncommitted changes.');
    } else {
      final list = f.dirty.take(4).join(', ') + (f.dirty.length > 4 ? ' and ${f.dirty.length - 4} more' : '');
      add(CheckLevel.warning, '${f.dirty.length} uncommitted change${f.dirty.length == 1 ? '' : 's'} won\'t be in the release: $list.');
    }

    if (f.remotes.isEmpty) {
      add(CheckLevel.warning, 'No remote to push the tag to.');
    } else if (f.upstream == null) {
      add(CheckLevel.warning, 'The branch has no upstream; the push step will ask where to push.');
    } else if (f.behind > 0) {
      add(CheckLevel.warning, '${f.upstream} has ${f.behind} commit${f.behind == 1 ? '' : 's'} you haven\'t pulled.');
    } else {
      add(CheckLevel.ok, f.ahead > 0 ? '${f.ahead} commit${f.ahead == 1 ? '' : 's'} to push to ${f.upstream} with the tag.' : 'Up to date with ${f.upstream}.');
    }

    if (f.headTag != null) add(CheckLevel.warning, 'HEAD is already tagged ${f.headTag}.');
    if (f.commits.isEmpty && f.headTag == null && f.headHash.isNotEmpty) add(CheckLevel.warning, 'No commits since ${f.lastTag}.');

    final vf = config.versionFile;
    if (vf != null) {
      final want = Version.parse(tag)?.number;
      if (f.fileVersion == null) {
        add(CheckLevel.warning, 'No version found in ${vf.path}.');
      } else if (want != null && f.fileVersion != want) {
        add(CheckLevel.warning, '${vf.path} says ${f.fileVersion}, not $want. Update it in the Version step.');
      } else {
        add(CheckLevel.ok, '${vf.path} says ${f.fileVersion}.');
      }
    }

    out.add(_buildCommandCheck(skipped: true));
    return out;
  }

  /// Checks for an intermediate build, which is built and deployed without a tag or a push.
  List<ReleaseCheck> intermediateChecks(ReleaseFacts f) {
    if (f.headHash.isEmpty) return const [ReleaseCheck(CheckLevel.error, 'The repository has no commits yet.')];
    final at = '${f.shortHash}${f.branch == null ? '' : ' on ${f.branch}'}';
    final since = f.headTag != null
        ? ', tagged ${f.headTag}'
        : (f.lastTag == null ? '' : ', ${f.buildNumber} commit${f.buildNumber == 1 ? '' : 's'} after ${f.lastTag}');
    final list = f.dirty.take(4).join(', ') + (f.dirty.length > 4 ? ' and ${f.dirty.length - 4} more' : '');
    return [
      ReleaseCheck(CheckLevel.ok, 'Builds $at$since.'),
      ReleaseCheck(
        CheckLevel.ok,
        f.dirty.isEmpty ? 'No uncommitted changes.' : '${f.dirty.length} uncommitted change${f.dirty.length == 1 ? '' : 's'} will be in the build: $list.',
      ),
      _buildCommandCheck(skipped: false),
    ];
  }

  ReleaseCheck _buildCommandCheck({required bool skipped}) {
    final build = config.buildFor();
    if (build != null) return ReleaseCheck(CheckLevel.ok, 'Build command: $build');
    final os = Platform.operatingSystem;
    return skipped
        ? ReleaseCheck(CheckLevel.warning, 'No build command for $os; the build step will be skipped.')
        : ReleaseCheck(CheckLevel.error, 'No build command for $os, so there is nothing to build.');
  }

  /// The release an intermediate build of [f] counts from: the tag on HEAD, else the last one.
  String intermediateBase(ReleaseFacts f) => f.headTag ?? f.lastTag ?? '${config.tagPrefix}0.0.0';

  // ---------------------------------------------------------------- version file

  Future<String?> readFileVersion() async {
    final vf = config.versionFile;
    if (vf == null) return null;
    final file = File(p.join(repo.path, vf.path));
    if (!await file.exists()) return null;
    return vf.regExp.firstMatch(await file.readAsString())?.group(1);
  }

  /// Writes [number] into the version file and commits only that file.
  Future<void> commitFileVersion(String number) async {
    final vf = config.versionFile!;
    final file = File(p.join(repo.path, vf.path));
    final text = await file.readAsString();
    final m = vf.regExp.firstMatch(text);
    if (m == null || m.groupCount < 1) throw StateError('No version found in ${vf.path}');
    final start = m.start + m.group(0)!.indexOf(m.group(1)!);
    await file.writeAsString(text.replaceRange(start, start + m.group(1)!.length, number));
    await repo.run(['commit', '-m', 'chore(release): bump version to $number', '--', vf.path]);
  }

  // ---------------------------------------------------------------- tag

  /// Creates the annotated tag [tag] on HEAD with [notes] as its message, kept as written.
  Future<void> createTag(String tag, String notes) =>
      repo.run(['tag', '-a', '--cleanup=whitespace', tag, '-F', '-', 'HEAD'], stdin: notes.trim().isEmpty ? tag : notes);

  Future<void> deleteTag(String tag) => repo.deleteTag(tag);

  // ---------------------------------------------------------------- build

  Process? _build;

  /// Runs the build command in the repo root and streams its output. Returns the exit code.
  ///
  /// Lines keep their ANSI colour codes; other escape sequences are removed.
  /// [environment] is added to the command's environment.
  Future<int> build(void Function(String line) onLine, {Map<String, String> environment = const {}}) async {
    final cmd = config.buildFor();
    if (cmd == null) throw StateError('No build command for ${Platform.operatingSystem}');
    // A build command names a script in the repo root, so make sure the shell looks there
    // (Windows skips the current folder when NoDefaultCurrentDirectoryInExePath is set).
    final env = Map.of(Platform.environment)..removeWhere((k, _) => k.toLowerCase() == 'nodefaultcurrentdirectoryinexepath');
    // Tools leave out colour when their output isn't a terminal unless asked for it.
    env.addAll({'FORCE_COLOR': '1', 'CLICOLOR_FORCE': '1', ...environment});
    File? script;
    final Process proc;
    if (Platform.isWindows) {
      // Run it from a batch file: passing it to cmd /c as an argument mangles any quotes in it.
      final dir = await Directory.systemTemp.createTemp('sprig-build');
      script = File(p.join(dir.path, 'build.cmd'));
      await script.writeAsString('@echo off\r\n$cmd\r\nexit /b %ERRORLEVEL%\r\n');
      proc = await Process.start('cmd', ['/d', '/c', script.path], workingDirectory: repo.path, environment: env, includeParentEnvironment: false);
    } else {
      proc = await Process.start('/bin/sh', ['-c', cmd], workingDirectory: repo.path, environment: env, includeParentEnvironment: false);
    }
    _build = proc;
    unawaited(proc.stdin.close()); // a "pause" in the script sees end of input instead of hanging
    // Colour codes (ending in m) stay; cursor movement, erasing and window titles go.
    final control = RegExp(r'\x1B\[[0-9;?]*[A-Za-ln-z]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)');
    final colour = RegExp(r'\x1B\[[0-9;:]*m');
    Future<void> pump(Stream<List<int>> s) => s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).forEach((l) {
      for (final part in l.split('\r')) {
        final clean = part.replaceAll(control, '');
        if (clean.replaceAll(colour, '').trim().isNotEmpty) onLine(clean);
      }
    });
    await Future.wait([pump(proc.stdout), pump(proc.stderr)]);
    final code = await proc.exitCode;
    _build = null;
    if (script != null) await script.parent.delete(recursive: true).catchError((_) => script!.parent);
    return code;
  }

  bool get building => _build != null;

  /// Stops a running build and everything it started.
  Future<void> cancelBuild() async {
    final proc = _build;
    if (proc == null) return;
    if (Platform.isWindows) {
      await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
    } else {
      await Process.run('pkill', ['-TERM', '-P', '${proc.pid}']);
      proc.kill();
    }
  }

  // ---------------------------------------------------------------- deploy

  /// The newest file matching each artifact of this platform.
  ///
  /// Throws a [StateError] naming the pattern when nothing matches.
  Future<List<(ReleaseArtifact, File)>> findArtifacts() async {
    final out = <(ReleaseArtifact, File)>[];
    for (final a in config.artifactsFor()) {
      final matches = await findFiles(repo.path, a.source);
      if (matches.isEmpty) throw StateError('Nothing matches ${a.source}. Did the build put it somewhere else?');
      matches.sort((x, y) => y.lastModifiedSync().compareTo(x.lastModifiedSync()));
      out.add((a, matches.first));
    }
    return out;
  }

  /// The base of the deployed file names, sprig-v0.3.0-0-main-ab12cd3-20261217.
  ///
  /// [version] takes the place of the tag, for an intermediate build such as v0.3.0.4.
  Future<String> deployName({DateTime? now, String? version}) async {
    final n = config.deployName;
    final tag = await tagAt('HEAD') ?? await _describe('HEAD');
    final count = tag == null ? null : (await repo.run(['rev-list', '--count', '$tag..HEAD'], allowFail: true)).trim();
    final branch = (await repo.state()).currentBranch;
    final sha = (await repo.run(['rev-parse', '--short', 'HEAD'])).trim();
    final d = now ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final parts = [
      repo.name,
      if (n.includeTag || version != null) version ?? tag ?? 'untagged',
      if (n.includeCommitCount && count != null && count.isNotEmpty) count,
      if (n.includeBranch) branch ?? 'detached',
      if (n.includeShortSha) sha,
      if (n.includeDate) '${d.year}${two(d.month)}${two(d.day)}',
    ];
    return parts.join('-').replaceAll(RegExp(r'[<>:"/\\|?*\s]'), '-');
  }

  /// The file name an artifact is deployed as: base name, suffix, then its extension.
  static String artifactName(String base, ReleaseArtifact a, File f) {
    final name = p.basename(f.path);
    final lower = name.toLowerCase();
    final ext = const ['.tar.gz', '.tar.xz', '.tar.bz2'].where(lower.endsWith).firstOrNull ?? p.extension(name);
    final suffix = a.suffix.trim();
    final sep = suffix.isEmpty || suffix.startsWith('-') || suffix.startsWith('_') ? '' : '-';
    return '$base$sep$suffix$ext';
  }

  // ---------------------------------------------------------------- push

  /// Pushes [branch] (when given) and [tag] to [remote] together.
  Future<int> push(String remote, String? branch, String tag, void Function(String) onLine) =>
      repo.stream(['push', '--progress', remote, if (branch != null) 'refs/heads/$branch', 'refs/tags/$tag'], onLine);
}

/// The notes deployed with an intermediate build: what it was built from, and what it has since [base].
String intermediateNotes(String title, ReleaseFacts f, {required String base, required String date}) {
  String s(int n) => n == 1 ? '' : 's';
  // When HEAD is tagged, f.commits lead up to that tag rather than coming after it.
  final commits = f.headTag != null ? const <ReleaseCommit>[] : f.commits;
  final b = StringBuffer('# $title (incremental build)\n\n');
  b.write('Built $date from ${f.shortHash}${f.branch == null ? '' : ' on ${f.branch}'}');
  if (f.dirty.isNotEmpty) b.write(' with ${f.dirty.length} uncommitted change${s(f.dirty.length)}');
  b.write('. This is not a release: nothing was tagged or pushed.\n');
  if (commits.isNotEmpty) {
    b.write('\n## Commits since $base\n\n');
    for (final c in commits) {
      b.write('- ${c.shortHash} ${c.subject}\n');
    }
  }
  if (f.dirty.isNotEmpty) {
    b.write('\n## Uncommitted changes\n\n');
    for (final path in f.dirty) {
      b.write('- $path\n');
    }
  }
  return b.toString();
}

/// Files under [root] whose path relative to it matches [pattern].
///
/// `*` matches within one folder, `**` across folders, `?` one character.
/// The search starts in the deepest folder named before any wildcard.
Future<List<File>> findFiles(String root, String pattern) async {
  final norm = pattern.replaceAll('\\', '/');
  if (!norm.contains(RegExp(r'[*?]'))) {
    final f = File(p.join(root, norm));
    return await f.exists() ? [f] : [];
  }
  final segments = norm.split('/');
  final fixed = <String>[];
  for (final s in segments) {
    if (s.contains(RegExp(r'[*?]'))) break;
    fixed.add(s);
  }
  final start = Directory(p.joinAll([root, ...fixed]));
  if (!await start.exists()) return [];
  final re = globToRegExp(norm);
  final out = <File>[];
  await for (final e in start.list(recursive: norm.contains('**'), followLinks: false)) {
    if (e is! File) continue;
    final rel = p.relative(e.path, from: root).replaceAll('\\', '/');
    if (re.hasMatch(rel)) out.add(e);
  }
  return out;
}

/// A regular expression for a glob pattern over forward-slash paths.
RegExp globToRegExp(String glob) {
  final g = glob.replaceAll('\\', '/');
  final b = StringBuffer('^');
  for (var i = 0; i < g.length; i++) {
    final c = g[i];
    if (c == '*') {
      if (i + 1 < g.length && g[i + 1] == '*') {
        i++;
        if (i + 1 < g.length && g[i + 1] == '/') {
          i++;
          b.write('(?:.*/)?');
        } else {
          b.write('.*');
        }
      } else {
        b.write('[^/]*');
      }
    } else if (c == '?') {
      b.write('[^/]');
    } else {
      b.write(RegExp.escape(c));
    }
  }
  // A folder pattern ("build/") covers everything inside it.
  if (g.endsWith('/')) b.write('.*');
  b.write(r'$');
  return RegExp(b.toString(), caseSensitive: !Platform.isWindows);
}
