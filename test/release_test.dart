import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/main.dart';
import 'package:sprig/release/ai.dart';
import 'package:sprig/release/config.dart';
import 'package:sprig/release/notes.dart';
import 'package:sprig/release/runner.dart';
import 'package:sprig/release/targets.dart';
import 'package:sprig/release/writers/claude_writer.dart';
import 'package:sprig/ui/sidebar.dart';

/// The Release view: `.release.json`, notes, version, tag, build, deploy and push.
void main() {
  Future<String> git(String dir, List<String> args) async {
    final r = await Process.run('git', args, workingDirectory: dir);
    if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    return (r.stdout as String).trim();
  }

  /// A repo with v0.1.0 tagged, then a feature and a fix after it.
  Future<Directory> released({Map<String, Object?>? config}) async {
    final d = await Directory.systemTemp.createTemp('sprig_release');
    addTearDown(() => d.delete(recursive: true).catchError((_) => d));
    await git(d.path, ['init', '-q', '-b', 'main']);
    await git(d.path, ['config', 'user.name', 'Tester']);
    await git(d.path, ['config', 'user.email', 'tester@example.com']);
    File(p.join(d.path, 'pubspec.yaml')).writeAsStringSync('name: demo\nversion: 0.1.0+1\n');
    if (config != null) File(p.join(d.path, '.release.json')).writeAsStringSync(jsonEncode(config));
    await git(d.path, ['add', '-A']);
    await git(d.path, ['commit', '-q', '-m', 'first']);
    await git(d.path, ['tag', 'v0.1.0']);
    File(p.join(d.path, 'a.txt')).writeAsStringSync('a');
    await git(d.path, ['add', '-A']);
    await git(d.path, ['commit', '-q', '-m', 'feat(tabs): pin a tab', '-m', 'Pinned tabs can\'t be closed by accident.']);
    File(p.join(d.path, 'b.txt')).writeAsStringSync('b');
    await git(d.path, ['add', '-A']);
    await git(d.path, ['commit', '-q', '-m', 'fix: crash on empty repo']);
    return d;
  }

  const pubspecVersion = {'path': 'pubspec.yaml', 'pattern': r'^version:\s*([^+\s]+)'};

  group('ReleaseConfig', () {
    test('reads the targets, build commands and artifacts of .release.json', () {
      final c = ReleaseConfig.fromJson({
        'build': {'windows': 'build.cmd', 'linux': './build.sh'},
        'releaseBranches': ['main'],
        'versionFile': pubspecVersion,
        'artifacts': [
          {'source': 'dist/*.zip', 'suffix': 'win', 'platform': 'windows'},
          {'source': 'dist/*.tar.gz', 'suffix': 'linux', 'platform': 'linux'},
          {'source': 'README.md'},
        ],
        'targets': [
          {'type': 'folder', 'name': 'Drive', 'path': 'G:/Releases', 'enabled': false},
        ],
        'notesInstructions': ['Plain words'],
      });
      expect(c.buildFor('windows'), 'build.cmd');
      expect(c.buildFor('linux'), './build.sh');
      expect(c.buildFor('macos'), isNull);
      expect(c.artifactsFor('windows').map((a) => a.source), ['dist/*.zip', 'README.md']);
      final t = c.targets.single;
      expect((t.type, t.name, t.enabled, t.options['path']), ('folder', 'Drive', false, 'G:/Releases'));
      expect(c.versionFile!.regExp.firstMatch('name: x\nversion: 1.2.3+4\n')!.group(1), '1.2.3');
      expect(c.notesInstructions, ['Plain words']);
    });

    test('turns the older keys into a build for every platform and folder targets', () {
      final c = ReleaseConfig.fromJson({
        'buildCommand': 'make',
        'localDeployPath': '_deploy/',
        'deployToRemote': false,
        'remoteDeployPath': r'\\server\share',
      });
      expect(c.buildFor('linux'), 'make');
      expect([for (final t in c.targets) '${t.name}:${t.enabled}:${t.options['path']}'], ['Local:true:_deploy/', r'Remote:false:\\server\share']);
    });

    test("reads deploytool's .releaser when there is no .release.json", () async {
      final d = await Directory.systemTemp.createTemp('sprig_releaser');
      addTearDown(() => d.delete(recursive: true));
      File(p.join(d.path, '.releaser')).writeAsStringSync(
        jsonEncode({
          'buildInstructions': 'build.bat',
          'executablePath': 'out/app.exe',
          'primaryArtifactSuffix': 'win',
          'artifactCount': 2,
          'additionalArtifacts': [
            {'sourcePath': 'out/app.pdb', 'suffix': 'symbols'},
          ],
          'localDeployPath': '_deploy',
          'remoteDeployPath': '',
          'deployNameConfig': {'includeDate': false},
        }),
      );
      expect(ReleaseConfig.existsIn(d.path), isTrue);
      final c = (await ReleaseConfig.load(d.path))!;
      expect(c.source, '.releaser');
      expect(c.buildFor('windows'), 'build.bat');
      expect([for (final a in c.artifacts) '${a.source}:${a.suffix}'], ['out/app.exe:win', 'out/app.pdb:symbols']);
      expect(c.targets.single.options['path'], '_deploy');
      expect(c.deployName.includeDate, isFalse);
    });

    test('saves in the new format, keeping keys Sprig does not know and dropping the old ones', () async {
      final d = await Directory.systemTemp.createTemp('sprig_save');
      addTearDown(() => d.delete(recursive: true));
      final file = File(p.join(d.path, '.release.json'));
      file.writeAsStringSync(jsonEncode({'buildCommand': 'make', 'localDeployPath': '_deploy/', 'team': 'firmware'}));
      final c = (await ReleaseConfig.load(d.path))!;
      await c.save(d.path);
      final saved = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(saved['build'], 'make', reason: 'one command for every platform is written as a string');
      expect(saved['targets'], [
        {'type': 'folder', 'name': 'Local', 'path': '_deploy/'},
      ]);
      expect(saved['team'], 'firmware');
      expect(saved.containsKey('buildCommand') || saved.containsKey('localDeployPath'), isFalse);
      expect(file.readAsStringSync(), endsWith('}\n'));

      // What was saved reads back the same.
      final again = (await ReleaseConfig.load(d.path))!;
      expect(jsonEncode(again.toJson()), jsonEncode(c.toJson()));
    });

    test('suggests settings from what is in the repository', () async {
      final d = await Directory.systemTemp.createTemp('sprig_suggest');
      addTearDown(() => d.delete(recursive: true));
      File(p.join(d.path, 'package.json')).writeAsStringSync('{\n  "name": "x",\n  "version": "2.1.0"\n}\n');
      File(p.join(d.path, 'build.cmd')).writeAsStringSync('@echo off');
      final c = await ReleaseConfig.suggest(d.path, branch: 'main');
      expect(c.versionFile!.path, 'package.json');
      expect(c.versionFile!.regExp.firstMatch(File(p.join(d.path, 'package.json')).readAsStringSync())!.group(1), '2.1.0');
      expect(c.build, {'windows': 'build.cmd'});
      expect(c.releaseBranches, ['main']);
      expect(c.targets.single.options['path'], '_deploy/');
      expect((await ReleaseConfig.suggest(d.path, branch: 'feature/x')).releaseBranches, isEmpty);
    });

    test('names the file when it is not valid JSON', () async {
      final d = await Directory.systemTemp.createTemp('sprig_badjson');
      addTearDown(() => d.delete(recursive: true));
      File(p.join(d.path, '.release.json')).writeAsStringSync('{ nope');
      expect(() => ReleaseConfig.load(d.path), throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('.release.json'))));
      expect(await ReleaseConfig.load((await Directory.systemTemp.createTemp('sprig_none')).path), isNull);
    });
  });

  group('notes', () {
    final commits = [
      ReleaseCommit(hash: 'a' * 40, subject: 'feat(tabs): pin a tab'),
      ReleaseCommit(hash: 'b' * 40, subject: 'fix: crash on empty repo'),
      ReleaseCommit(hash: 'c' * 40, subject: 'Tidy the toolbar'),
      ReleaseCommit(hash: 'd' * 40, subject: 'feat!: new settings file'),
    ];

    test('parses conventional commits', () {
      final c = commits.first;
      expect((c.type, c.scope, c.summary, c.breaking), ('feat', 'tabs', 'Pin a tab', false));
      expect(commits.last.breaking, isTrue);
      expect(commits[2].type, isNull);
      expect(ReleaseCommit(hash: 'e', subject: 'chore(release): bump version to 1.0.0').userFacing, isFalse);
      expect(ReleaseCommit(hash: 'e', subject: 'ci: cache flutter').userFacing, isFalse);
      expect(commits.first.userFacing, isTrue);
    });

    test('groups commits by type, breaking changes first', () {
      expect(
        groupedNotes('Demo 0.2.0', commits, date: '17 December 2026'),
        '# Demo 0.2.0\n\n17 December 2026\n\n'
        '## Breaking changes\n\n- New settings file\n\n'
        '## New\n\n- Pin a tab\n\n'
        '## Fixes\n\n- Crash on empty repo\n\n'
        '## Other changes\n\n- Tidy the toolbar\n',
      );
    });

    test('the AI prompt carries the commits and the project\'s instructions', () {
      expect(notesSystemPrompt(['Readers are installers']), contains('- Readers are installers'));
      final prompt = notesPrompt(
        title: 'Demo 0.2.0',
        date: 'today',
        commits: [ReleaseCommit(hash: 'a' * 40, subject: 'feat: x', body: 'line one\nline two')],
      );
      expect(prompt, contains('- aaaaaaa feat: x\n  line one\n  line two'));
    });

    test('versions parse and bump', () {
      final v = Version.parse('v1.2.3')!;
      expect('${v.bumpPatch()} ${v.bumpMinor()} ${v.bumpMajor()}', 'v1.2.4 v1.3.0 v2.0.0');
      expect(v.number, '1.2.3');
      expect(Version.parse('release-1'), isNull);
    });
  });

  group('files', () {
    test('glob patterns', () {
      expect(globToRegExp('dist/sprig-*-windows-x64.zip').hasMatch('dist/sprig-0.2.2-windows-x64.zip'), isTrue);
      expect(globToRegExp('dist/*.zip').hasMatch('dist/sub/a.zip'), isFalse);
      expect(globToRegExp('build/**/app.exe').hasMatch('build/app.exe'), isTrue);
      expect(globToRegExp('build/**/app.exe').hasMatch('build/x/y/app.exe'), isTrue);
      expect(globToRegExp('pubspec.lock').hasMatch('pubspec.lock'), isTrue);
      expect(globToRegExp('linux/').hasMatch('linux/flutter/a.cc'), isTrue);
    });

    test('finds files and names them for the release', () async {
      final d = await Directory.systemTemp.createTemp('sprig_glob');
      addTearDown(() => d.delete(recursive: true));
      File(p.join(d.path, 'dist', 'x', 'app.tar.gz'))
        ..createSync(recursive: true)
        ..writeAsStringSync('t');
      File(p.join(d.path, 'dist', 'app.zip')).writeAsStringSync('z');
      expect((await findFiles(d.path, 'dist/**/*.tar.gz')).map((f) => p.basename(f.path)), ['app.tar.gz']);
      expect((await findFiles(d.path, 'dist/*.zip')).length, 1);
      expect(await findFiles(d.path, 'nowhere/*.zip'), isEmpty);
      final tgz = File(p.join(d.path, 'dist', 'x', 'app.tar.gz'));
      expect(ReleaseRunner.artifactName('demo-v1.0.0', const ReleaseArtifact(source: '', suffix: 'linux-x64'), tgz), 'demo-v1.0.0-linux-x64.tar.gz');
      expect(ReleaseRunner.artifactName('demo', const ReleaseArtifact(source: ''), File('a.zip')), 'demo.zip');
    });

    test('folder paths expand ~ and environment variables', () {
      final env = {'HOME': '/home/me', 'USERPROFILE': r'C:\Users\me', 'DRIVE': 'G:'};
      expect(expandPath(r'%DRIVE%\Releases', environment: env), r'G:\Releases');
      expect(expandPath(r'${DRIVE}/x', environment: env), 'G:/x');
      expect(expandPath('~/rel', environment: env), '${Platform.isWindows ? r'C:\Users\me' : '/home/me'}/rel');
    });
  });

  group('ReleaseRunner', () {
    test('gathers the commits since the last tag and suggests the next version', () async {
      final d = await released(config: {'versionFile': pubspecVersion});
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      final f = await r.gather();
      expect(f.lastTag, 'v0.1.0');
      expect(f.headTag, isNull);
      expect(f.branch, 'main');
      expect(f.commits.map((c) => c.subject), ['feat(tabs): pin a tab', 'fix: crash on empty repo']);
      expect(f.commits.first.body, "Pinned tabs can't be closed by accident.");
      expect(f.fileVersion, '0.1.0');
      expect('${r.suggestVersion(f)}', 'v0.2.0', reason: 'a feature moves the minor number');

      final checks = r.checks(f, tag: 'v0.2.0');
      expect(checks.where((c) => c.level == CheckLevel.error), isEmpty);
      expect(checks.map((c) => c.text), contains('pubspec.yaml says 0.1.0, not 0.2.0. Update it in the Version step.'));
      expect(checks.map((c) => c.text), contains('No remote to push the tag to.'));
    });

    test('reports uncommitted changes, except allowed ones', () async {
      final d = await released(
        config: {
          'allowedDirtyPaths': ['notes/**'],
        },
      );
      File(p.join(d.path, 'a.txt')).writeAsStringSync('changed');
      File(p.join(d.path, 'notes', 'n.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('n');
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      expect((await r.gather()).dirty, ['a.txt']);
    });

    test('commits the version file, then tags with the notes kept as written', () async {
      final d = await released(config: {'versionFile': pubspecVersion});
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      await r.commitFileVersion('0.2.0');
      expect(File(p.join(d.path, 'pubspec.yaml')).readAsStringSync(), 'name: demo\nversion: 0.2.0+1\n');
      expect(await git(d.path, ['log', '-1', '--format=%s']), 'chore(release): bump version to 0.2.0');
      expect(await git(d.path, ['status', '--porcelain']), isEmpty);

      const notes = '# Demo 0.2.0\n\n## New\n\n- Pin a tab\n';
      await r.createTag('v0.2.0', notes);
      expect(await git(d.path, ['cat-file', '-t', 'v0.2.0']), 'tag', reason: 'annotated');
      expect(await git(d.path, ['tag', '-l', '--format=%(contents)', 'v0.2.0']), notes.trim(), reason: 'Markdown headings are not comments');
      expect(await r.tagAt('HEAD'), 'v0.2.0');
      final f = await r.gather();
      expect((f.headTag, f.lastTag), ('v0.2.0', 'v0.1.0'));
      expect(f.commits.length, 3, reason: 'this release still runs from v0.1.0');

      final sha = await git(d.path, ['rev-parse', '--short', 'HEAD']);
      expect(await r.deployName(now: DateTime(2026, 12, 7)), '${p.basename(d.path)}-v0.2.0-0-main-$sha-20261207');
    });

    test('runs the build command and passes on its output and exit code', () async {
      final d = await released(
        config: {
          'build': Platform.isWindows ? 'echo building "with quotes" & exit /b 3' : 'echo building "with quotes"; exit 3',
        },
      );
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      final lines = <String>[];
      expect(await r.build(lines.add), 3);
      expect(lines.join('\n'), contains(Platform.isWindows ? 'building "with quotes"' : 'building with quotes'));
      expect(r.building, isFalse);
    });

    test('keeps colour codes in the build output, drops other escapes, and asks tools for colour', () async {
      final d = await released(
        config: {
          'build': Platform.isWindows ? 'type out.txt & echo colour %FORCE_COLOR% %CLICOLOR_FORCE%' : r'cat out.txt; echo colour $FORCE_COLOR $CLICOLOR_FORCE',
        },
      );
      File(p.join(d.path, 'out.txt')).writeAsStringSync('\x1B[2K\x1B[1G\x1B[32mgreen\x1B[0m\n\x1B]0;title\x07\x1B[?25l\n');
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      final lines = <String>[];
      expect(await r.build(lines.add), 0);
      expect(lines.map((l) => l.trim()), ['\x1B[32mgreen\x1B[0m', 'colour 1 1'], reason: 'a line of only escapes is left out');
    });

    test('an intermediate build counts from the last release and lists what it holds', () async {
      final d = await released(config: {});
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      File(p.join(d.path, 'a.txt')).writeAsStringSync('changed');
      final f = await r.gather();
      expect(r.intermediateBase(f), 'v0.1.0');
      expect(f.buildNumber, 2);
      expect(r.intermediateChecks(f).map((c) => c.text), [
        'Builds ${f.shortHash} on main, 2 commits after v0.1.0.',
        '1 uncommitted change will be in the build: a.txt.',
        'No build command for ${Platform.operatingSystem}, so there is nothing to build.',
      ]);
      expect(r.intermediateChecks(f).last.level, CheckLevel.error);

      expect(await r.deployName(now: DateTime(2026, 12, 7), version: 'v0.1.0.3'), '${p.basename(d.path)}-v0.1.0.3-2-main-${f.shortHash}-20261207');

      final notes = intermediateNotes('Demo 0.1.0.3', f, base: 'v0.1.0', date: '7 December 2026');
      expect(notes, startsWith('# Demo 0.1.0.3 (intermediate build)\n\nBuilt 7 December 2026 from ${f.shortHash} on main with 1 uncommitted change.'));
      expect(notes, contains('## Commits since v0.1.0\n\n- '));
      expect(notes, contains('fix: crash on empty repo'));
      expect(notes, endsWith('## Uncommitted changes\n\n- a.txt\n'));
    });

    test('the build number is the commit count git describe gives, merges included', () async {
      final d = await released(config: {});
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      await git(d.path, ['checkout', '-q', '-b', 'side', 'HEAD~1']);
      File(p.join(d.path, 'c.txt')).writeAsStringSync('c');
      await git(d.path, ['add', '-A']);
      await git(d.path, ['commit', '-q', '-m', 'side work']);
      await git(d.path, ['checkout', '-q', 'main']);
      await git(d.path, ['merge', '-q', '--no-ff', '-m', 'merge side', 'side']);
      final describe = await git(d.path, ['describe', '--tags', '--long', '--match', 'v*', 'HEAD']);
      final f = await r.gather();
      expect(describe, startsWith('v0.1.0-4-g'));
      expect(f.buildNumber, 4, reason: 'two commits, the side commit and the merge');
      expect(f.commits, hasLength(3), reason: 'the notes still leave the merge out');

      await git(d.path, ['tag', 'v0.2.0']);
      final tagged = await r.gather();
      expect(r.intermediateBase(tagged), 'v0.2.0');
      expect(tagged.buildNumber, 0);
    });

    test('a folder target copies the files and the notes', () async {
      final d = await Directory.systemTemp.createTemp('sprig_deploy');
      addTearDown(() => d.delete(recursive: true));
      final src = File(p.join(d.path, 'app.zip'))..writeAsStringSync('zip');
      final target = DeployTarget.create(const TargetConfig(type: 'folder', name: 'Local', options: {'path': 'out/rel'}), d.path);
      expect(target.problem, isNull);
      final log = <String>[];
      await target.deploy(ReleaseBundle(files: {src: 'demo-v1-win.zip'}, notesFileName: 'demo-v1_notes.md', notes: '# Notes'), log.add);
      expect(File(p.join(d.path, 'out', 'rel', 'demo-v1-win.zip')).readAsStringSync(), 'zip');
      expect(File(p.join(d.path, 'out', 'rel', 'demo-v1_notes.md')).readAsStringSync(), '# Notes');
      expect(log, ['Local: demo-v1-win.zip', 'Local: demo-v1_notes.md']);

      expect(DeployTarget.create(const TargetConfig(type: 'folder', name: 'Drive'), d.path).problem, contains('No folder'));
      expect(DeployTarget.create(const TargetConfig(type: 'github', name: 'GitHub'), d.path).problem, contains('"github"'));
      expect(
        (DeployTarget.create(
                  const TargetConfig(type: 'folder', name: 'D', options: {'path': 'x'}),
                  d.path,
                  pathOverride: 'y',
                )
                as FolderTarget)
            .folder,
        p.join(d.path, 'y'),
      );
    });

    test('pushes the branch and the tag together', () async {
      final d = await released(config: {});
      final bare = await Directory.systemTemp.createTemp('sprig_remote');
      addTearDown(() => bare.delete(recursive: true).catchError((_) => bare));
      await git(bare.path, ['init', '-q', '--bare']);
      await git(d.path, ['remote', 'add', 'origin', bare.path]);
      final r = ReleaseRunner(GitRepository(d.path), (await ReleaseConfig.load(d.path))!);
      await r.createTag('v0.2.0', '# Notes');
      expect(await r.push('origin', 'main', 'v0.2.0', (_) {}), 0);
      expect(await git(bare.path, ['rev-parse', 'main']), await git(d.path, ['rev-parse', 'HEAD']));
      expect(await git(bare.path, ['cat-file', '-t', 'v0.2.0']), 'tag');
    });
  });

  group('ClaudeNotesWriter', () {
    late HttpServer server;
    late Map<String, String> headers;
    late Map<String, dynamic> body;
    late String request;
    late int status;
    late Object reply;

    HttpOverrides? testOverrides;
    setUp(() async {
      // flutter_test answers every HTTP request with a 400; let these reach the local server.
      testOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        headers = {
          for (final h in ['x-api-key', 'authorization', 'anthropic-version', 'anthropic-beta']) h: req.headers.value(h) ?? '',
        };
        request = '${req.method} ${req.uri}';
        final sent = await utf8.decoder.bind(req).join();
        body = sent.isEmpty ? {} : jsonDecode(sent) as Map<String, dynamic>;
        req.response
          ..statusCode = status
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(reply));
        await req.response.close();
      });
      status = 200;
    });
    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = testOverrides;
    });

    ClaudeNotesWriter writer({String apiKey = '', Map<String, String> env = const {}, String? token}) => ClaudeNotesWriter(
      apiKey: apiKey,
      endpoint: Uri.parse('http://127.0.0.1:${server.port}/v1/messages'),
      environment: env,
      antToken: () async => token,
    );

    test('sends the model, effort and fallbacks, and returns the text', () async {
      reply = {
        'stop_reason': 'end_turn',
        'content': [
          {'type': 'thinking', 'thinking': ''},
          {'type': 'text', 'text': '# Demo 0.2.0\n\n- Pin a tab'},
        ],
      };
      final out = await writer(apiKey: 'sk-test').write(system: 'sys', prompt: 'commits');
      expect(out, '# Demo 0.2.0\n\n- Pin a tab');
      expect(headers['x-api-key'], 'sk-test');
      expect(headers['anthropic-version'], ClaudeNotesWriter.apiVersion);
      expect(headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
      expect(body['model'], 'claude-opus-5-5');
      expect(body['fallbacks'], 'default');
      expect(body['output_config'], {'effort': 'medium'});
      expect(body['system'], 'sys');
      expect(body['messages'], [
        {'role': 'user', 'content': 'commits'},
      ]);
      expect(body.containsKey('thinking'), isFalse, reason: 'Opus 5.5 thinks adaptively by default');
    });

    test('uses ANTHROPIC_API_KEY, then an ant sign-in, and says when there is neither', () async {
      reply = {
        'stop_reason': 'end_turn',
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
      };
      await writer(env: {'ANTHROPIC_API_KEY': 'sk-env'}).write(system: '', prompt: '');
      expect(headers['x-api-key'], 'sk-env');
      await writer(token: 'tok').write(system: '', prompt: '');
      expect((headers['x-api-key'], headers['authorization']), ('', 'Bearer tok'));
      expect(
        () => writer().write(system: '', prompt: ''),
        throwsA(isA<NotesWriterException>().having((e) => e.message, 'message', contains('ant auth login'))),
      );
    });

    test('reports refusals and API errors in plain words', () async {
      reply = {'stop_reason': 'refusal', 'content': <Object>[]};
      await expectLater(
        writer(apiKey: 'k').write(system: '', prompt: ''),
        throwsA(isA<NotesWriterException>().having((e) => e.message, 'message', contains('declined'))),
      );
      status = 401;
      reply = {
        'type': 'error',
        'error': {'type': 'authentication_error', 'message': 'invalid x-api-key'},
      };
      await expectLater(
        writer(apiKey: 'k').write(system: '', prompt: ''),
        throwsA(isA<NotesWriterException>().having((e) => e.message, 'message', 'Claude returned 401: invalid x-api-key')),
      );
    });

    test('lists the models that take an effort level', () async {
      Map<String, Object?> model(String id, String name, {bool? effort}) => {
        'type': 'model',
        'id': id,
        'display_name': name,
        'capabilities': effort == null
            ? null
            : {
                'effort': {
                  'supported': effort,
                  'medium': {'supported': effort},
                },
              },
      };
      reply = {
        'data': [
          model('claude-opus-5-6', 'Claude Opus 5.6', effort: true),
          model('claude-haiku-4-5-20251001', 'Claude Haiku 4.5', effort: false),
          model('claude-next', 'Claude Next'),
        ],
        'has_more': false,
      };
      expect(await writer(apiKey: 'sk-test').models(), [
        (id: 'claude-opus-5-6', name: 'Claude Opus 5.6'),
        (id: 'claude-next', name: 'Claude Next'),
      ]);
      expect(request, 'GET /v1/models?limit=1000');
      expect((headers['x-api-key'], headers['anthropic-version'], headers['anthropic-beta']), ('sk-test', ClaudeNotesWriter.apiVersion, ''));
      await writer(token: 'tok').models();
      expect((headers['authorization'], headers['anthropic-beta']), ('Bearer tok', 'oauth-2025-04-20'));
    });

    test('says why a key fails its test', () async {
      Matcher says(String text) => throwsA(isA<NotesWriterException>().having((e) => e.message, 'message', contains(text)));
      status = 401;
      reply = {
        'type': 'error',
        'error': {'type': 'authentication_error', 'message': 'invalid x-api-key'},
      };
      await expectLater(writer(apiKey: 'bad').models(), says('invalid x-api-key'));
      await expectLater(writer(apiKey: 'sk-\u201cquoted\u201d').models(), says('Copy it again'));
      await expectLater(writer().models(), says('No Claude credential'));
    });

    test('AI settings round-trip and pick the writer', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(AiSettings.load(prefs).writer(), isNull);
      await const AiSettings(provider: 'claude', access: ' sk ').save(prefs);
      final s = AiSettings.load(prefs);
      expect((s.provider, s.access, s.effectiveModel), ('claude', 'sk', 'claude-opus-5-5'));
      expect(s.writer(), isA<ClaudeNotesWriter>());
    });
  });

  group('Release dialog', () {
    Future<void> settle(WidgetTester tester, {int rounds = 8}) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      for (var i = 0; i < rounds; i++) {
        await Future.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    }

    Future<void> waitFor(WidgetTester tester, bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      await tester.pump();
      while (!done() && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      await settle(tester);
    }

    Future<void> click(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('shows the Release button for repos with settings and walks through to the tag', (tester) async {
      await tester.runAsync(() async {
        final withConfig = await released(
          config: {
            'versionFile': pubspecVersion,
            'instructions': ['Check the changelog'],
          },
        );
        final without = await released();
        tester.view.physicalSize = const Size(2400, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({
          'open': [withConfig.path, without.path],
          'active': 0,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(SprigApp(prefs: prefs));
        final rocket = find.byIcon(Icons.rocket_launch_outlined);
        await waitFor(tester, () => rocket.evaluate().isNotEmpty);
        expect(rocket, findsOneWidget);
        expect(find.text('2'), findsWidgets, reason: 'two commits since v0.1.0 on the badge');

        await click(tester, find.ancestor(of: rocket, matching: find.byType(TextButton)));
        await waitFor(tester, () => find.text('Before you release').evaluate().isNotEmpty);
        expect(find.text('Check the changelog'), findsOneWidget);
        expect(find.textContaining('pubspec.yaml says 0.1.0, not 0.2.0'), findsOneWidget);

        await click(tester, find.text('Next: version'));
        expect(find.widgetWithText(TextField, 'v0.2.0'), findsOneWidget);
        await click(tester, find.text('Set pubspec.yaml to 0.2.0 and commit'));
        await waitFor(tester, () => find.textContaining('pubspec.yaml says 0.2.0.').evaluate().isNotEmpty);
        expect(await git(withConfig.path, ['log', '-1', '--format=%s']), 'chore(release): bump version to 0.2.0');

        await click(tester, find.text('Next: release notes'));
        final notes = tester.widget<TextField>(find.byWidgetPredicate((w) => w is TextField && w.expands)).controller!.text;
        expect(notes, startsWith('# Sprig_release'));
        expect(notes, contains('## New\n\n- Pin a tab'));
        expect(notes, isNot(contains('bump version')), reason: 'the version bump starts unticked');

        await click(tester, find.text('Next: tag'));
        await click(tester, find.text('Create tag v0.2.0'));
        await waitFor(tester, () => find.text('Delete tag v0.2.0').evaluate().isNotEmpty);
        expect(await git(withConfig.path, ['tag', '-l', '--format=%(contents)', 'v0.2.0']), contains('- Pin a tab'));

        // Closing before the push offers to delete the tag again.
        await click(tester, find.byTooltip('Close').last);
        await waitFor(tester, () => find.text('Keep tag v0.2.0?').evaluate().isNotEmpty);
        await click(tester, find.text('Delete tag'));
        await waitFor(tester, () => find.text('Before you release').evaluate().isEmpty);
        expect(await git(withConfig.path, ['tag', '-l', 'v0.2.0']), isEmpty);

        // The other repo has no release settings, so no Release button.
        await click(tester, find.text(p.basename(without.path)).first);
        await waitFor(tester, () => rocket.evaluate().isEmpty);
        expect(rocket, findsNothing);

        await tester.pumpWidget(const SizedBox());
        await settle(tester, rounds: 40);
      });
    });

    testWidgets('the notes heading follows the chosen version until it is edited', (tester) async {
      await tester.runAsync(() async {
        final repo = await released(config: {});
        tester.view.physicalSize = const Size(2400, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({
          'open': [repo.path],
          'active': 0,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(SprigApp(prefs: prefs));
        final rocket = find.byIcon(Icons.rocket_launch_outlined);
        await waitFor(tester, () => rocket.evaluate().isNotEmpty);
        await click(tester, find.ancestor(of: rocket, matching: find.byType(TextButton)));
        await waitFor(tester, () => find.text('Before you release').evaluate().isNotEmpty);

        TextEditingController notes() => tester.widget<TextField>(find.byWidgetPredicate((w) => w is TextField && w.expands)).controller!;
        String heading() => notes().text.split('\n').first;

        // The suggestion is the next minor version; a patch is chosen instead.
        await click(tester, find.text('Next: version'));
        expect(find.widgetWithText(TextField, 'v0.2.0'), findsOneWidget);
        await click(tester, find.text('Patch  v0.1.1'));
        await click(tester, find.text('Next: release notes'));
        expect(heading(), endsWith(' 0.1.1'));

        // Edits below the heading are kept when the version changes again.
        notes().text = '${notes().text}\nWritten by hand\n';
        await click(tester, find.text('Version'));
        await click(tester, find.text('Major  v1.0.0'));
        await click(tester, find.text('Next: release notes'));
        expect(heading(), endsWith(' 1.0.0'));
        expect(notes().text, contains('Written by hand'));

        // A heading written by hand is left alone.
        notes().text = '# Spring cleaning\n';
        await click(tester, find.text('Version'));
        await click(tester, find.text('Patch  v0.1.1'));
        await click(tester, find.text('Next: release notes'));
        expect(heading(), '# Spring cleaning');

        await click(tester, find.byTooltip('Close').last);
        await waitFor(tester, () => find.text('Release notes').evaluate().isEmpty);
        await tester.pumpWidget(const SizedBox());
        await settle(tester, rounds: 40);
      });
    });

    testWidgets('an intermediate build is built, numbered and deployed without a tag', (tester) async {
      await tester.runAsync(() async {
        final repo = await released(
          config: {
            'build': Platform.isWindows ? r'(if not exist dist mkdir dist) & > dist\app.zip echo built' : r'mkdir -p dist && echo built > dist/app.zip',
            'artifacts': [
              {'source': 'dist/*.zip', 'suffix': 'win'},
            ],
            'targets': [
              {'type': 'folder', 'name': 'Local', 'path': 'out/'},
            ],
          },
        );
        tester.view.physicalSize = const Size(2400, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({
          'open': [repo.path],
          'active': 0,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(SprigApp(prefs: prefs));
        final rocket = find.byIcon(Icons.rocket_launch_outlined);
        await waitFor(tester, () => rocket.evaluate().isNotEmpty);
        await click(tester, find.ancestor(of: rocket, matching: find.byType(TextButton)));
        await waitFor(tester, () => find.text('Before you release').evaluate().isNotEmpty);

        await click(tester, find.text('Intermediate build'));
        expect(find.text('Before you build'), findsOneWidget);
        expect(find.textContaining('as v0.1.0.2, without changing the version'), findsOneWidget, reason: 'two commits after v0.1.0');
        expect(find.text('Next: build'), findsOneWidget, reason: 'no version, notes or tag steps');

        await click(tester, find.text('Next: build'));
        expect(find.text('Next: deploy'), findsOneWidget);
        expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Next: deploy')).onPressed, isNull, reason: 'not built yet');
        await click(tester, find.text('Run build'));
        await waitFor(tester, () => find.text('Build finished.').evaluate().isNotEmpty);
        expect(find.textContaining('Built v0.1.0.2. Running it again rebuilds v0.1.0.2'), findsOneWidget);

        // A commit made with the dialog open moves the number of the next build.
        File(p.join(repo.path, 'c.txt')).writeAsStringSync('c');
        await git(repo.path, ['add', 'c.txt']);
        await git(repo.path, ['commit', '-q', '-m', 'third']);
        await click(tester, find.text('Run again'));
        await waitFor(tester, () => find.textContaining('Built v0.1.0.3.').evaluate().isNotEmpty);
        expect(find.textContaining('Built v0.1.0.3. Running it again rebuilds v0.1.0.3'), findsOneWidget);

        await click(tester, find.text('Next: deploy'));
        await waitFor(tester, () => find.textContaining('-v0.1.0.3-').evaluate().isNotEmpty);
        expect(find.byTooltip('Open folder'), findsOneWidget);
        await click(tester, find.ancestor(of: find.text('Deploy'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
        await waitFor(tester, () => find.text('Deployed.').evaluate().isNotEmpty);

        final out = Directory(p.join(repo.path, 'out')).listSync().map((e) => p.basename(e.path)).toList()..sort();
        expect(out, hasLength(2));
        expect(out.first, matches(RegExp(r'-v0\.1\.0\.3-3-main-[0-9a-f]{7}-\d{8}-win\.zip$')));
        expect(File(p.join(repo.path, 'out', out.first)).readAsStringSync().trim(), 'built');
        expect(File(p.join(repo.path, 'out', out.last)).readAsStringSync(), contains('0.1.0.3 (intermediate build)'));
        expect(await git(repo.path, ['tag', '-l']), 'v0.1.0', reason: 'nothing tagged');

        await click(tester, find.text('Done'));
        await waitFor(tester, () => find.text('Before you build').evaluate().isEmpty);
        await tester.pumpWidget(const SizedBox());
        await settle(tester, rounds: 40);
      });
    });

    testWidgets("a branch's menu checks it out and opens the Build dialog", (tester) async {
      await tester.runAsync(() async {
        final repo = await released(
          config: {
            'build': 'echo built',
            'artifacts': [
              {'source': 'dist/*.zip'},
            ],
          },
        );
        await git(repo.path, ['branch', 'topic']);
        await git(repo.path, ['checkout', '-q', '-b', 'old']);
        await git(repo.path, ['rm', '-q', '.release.json']);
        await git(repo.path, ['commit', '-q', '-m', 'no release settings']);
        await git(repo.path, ['checkout', '-q', 'main']);
        tester.view.physicalSize = const Size(2400, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({
          'open': [repo.path],
          'active': 0,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(SprigApp(prefs: prefs));
        await waitFor(tester, () => find.byIcon(Icons.rocket_launch_outlined).evaluate().isNotEmpty);
        Finder branch(String name) => find.descendant(of: find.byType(Sidebar), matching: find.text(name));
        Future<void> menu(String name) async {
          await tester.tap(branch(name), buttons: kSecondaryButton);
          await settle(tester);
        }

        // The branch that is checked out builds as it is.
        await menu('main');
        expect(find.text('Checkout and build…'), findsNothing);
        await click(tester, find.text('Build…'));
        await waitFor(tester, () => find.text('Before you release').evaluate().isNotEmpty);
        await click(tester, find.byTooltip('Close').last);
        await waitFor(tester, () => find.text('Before you release').evaluate().isEmpty);

        // Another one is checked out first.
        await menu('topic');
        expect(find.text('Build…'), findsNothing);
        await click(tester, find.text('Checkout and build…'));
        await waitFor(tester, () => find.text('Before you release').evaluate().isNotEmpty);
        expect(await git(repo.path, ['branch', '--show-current']), 'topic');
        await click(tester, find.byTooltip('Close').last);
        await waitFor(tester, () => find.text('Before you release').evaluate().isEmpty);

        // One without release settings has nothing to build with.
        await menu('old');
        await click(tester, find.text('Checkout and build…'));
        await waitFor(tester, () => find.text('old has no release settings (.release.json)').evaluate().isNotEmpty);
        expect(find.text('Before you release'), findsNothing);
        await menu('topic');
        expect(find.textContaining('uild…'), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);

        await tester.pumpWidget(const SizedBox());
        await settle(tester, rounds: 40);
      });
    });

    testWidgets('sets up releases from Settings, which shows the Release button', (tester) async {
      await tester.runAsync(() async {
        final repo = await released();
        tester.view.physicalSize = const Size(2400, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({
          'open': [repo.path],
          'active': 0,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(SprigApp(prefs: prefs));
        await waitFor(tester, () => find.text('Fetch').evaluate().isNotEmpty);
        expect(find.byIcon(Icons.rocket_launch_outlined), findsNothing);

        await click(tester, find.byTooltip('Settings'));
        expect(find.textContaining('has no release settings yet'), findsOneWidget);
        await click(tester, find.text('Set up releases…'));
        await waitFor(tester, () => find.textContaining('Release settings for').evaluate().isNotEmpty);
        expect(find.text('Finds version 0.1.0 in pubspec.yaml.'), findsOneWidget, reason: 'suggested from pubspec.yaml');

        await click(tester, find.text('Add file'));
        await tester.enterText(find.widgetWithText(TextField, 'Pattern'), 'dist/*.zip');
        await click(tester, find.text('Create .release.json'));
        await waitFor(tester, () => find.text('Edit release settings…').evaluate().isNotEmpty);

        final saved = jsonDecode(File(p.join(repo.path, '.release.json')).readAsStringSync()) as Map<String, dynamic>;
        expect(saved['versionFile'], {'path': 'pubspec.yaml', 'pattern': r'^version:\s*([^+\s]+)'});
        expect(saved['artifacts'], [
          {'source': 'dist/*.zip'},
        ]);
        expect(saved['releaseBranches'], ['main']);

        await click(tester, find.text('Cancel'));
        await waitFor(tester, () => find.byIcon(Icons.rocket_launch_outlined).evaluate().isNotEmpty);
        expect(find.byIcon(Icons.rocket_launch_outlined), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await settle(tester, rounds: 40);
      });
    });
  });
}
