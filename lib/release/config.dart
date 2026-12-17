import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The release settings of one repository, read from `.release.json` in its root.
///
/// The file is committed with the code, so everyone who releases builds the
/// same way. Anything that differs between machines (where a shared drive is
/// mounted, say) is overridden per machine in Sprig's own settings instead.
///
/// deploytool's `.releaser` is read too when there is no `.release.json`.
class ReleaseConfig {
  /// Build command for each platform ("windows", "linux", "macos"), run from
  /// the repo root. The key "any" applies to every platform without its own.
  final Map<String, String> build;

  /// Branches a release is expected from; empty allows any branch.
  final List<String> releaseBranches;

  /// Paths (or glob patterns) that may have local changes during a release.
  final List<String> allowedDirtyPaths;

  /// The file that holds the version number, checked against the new tag.
  final VersionFile? versionFile;

  final List<ReleaseArtifact> artifacts;
  final DeployName deployName;
  final List<TargetConfig> targets;

  /// Things to check by hand before releasing, shown as a checklist.
  final List<String> instructions;

  /// Extra guidance for whoever writes the release notes (person or AI).
  final List<String> notesInstructions;

  /// Prefix of release tags, "v" for v1.2.3.
  final String tagPrefix;

  /// Which file this came from: ".release.json" or ".releaser".
  final String source;

  const ReleaseConfig({
    this.build = const {},
    this.releaseBranches = const [],
    this.allowedDirtyPaths = const [],
    this.versionFile,
    this.artifacts = const [],
    this.deployName = const DeployName(),
    this.targets = const [],
    this.instructions = const [],
    this.notesInstructions = const [],
    this.tagPrefix = 'v',
    this.source = fileName,
  });

  static const fileName = '.release.json';
  static const legacyFileName = '.releaser';

  /// True when [repoPath] has release settings, without reading them.
  static bool existsIn(String repoPath) => File(p.join(repoPath, fileName)).existsSync() || File(p.join(repoPath, legacyFileName)).existsSync();

  /// Reads the settings of [repoPath], or null when it has none.
  ///
  /// Throws a [FormatException] naming the file when it isn't valid.
  static Future<ReleaseConfig?> load(String repoPath) async {
    for (final (name, parse) in [(fileName, ReleaseConfig.fromJson), (legacyFileName, ReleaseConfig.fromReleaser)]) {
      final f = File(p.join(repoPath, name));
      if (!await f.exists()) continue;
      final Object? json;
      try {
        json = jsonDecode(await f.readAsString());
      } on FormatException catch (e) {
        throw FormatException('$name is not valid JSON: ${e.message}');
      }
      if (json is! Map<String, dynamic>) throw FormatException('$name must hold a JSON object');
      return parse(json);
    }
    return null;
  }

  /// Keys this version of Sprig writes; others found in the file are kept as they are.
  static const _keys = {
    'build',
    'releaseBranches',
    'allowedDirtyPaths',
    'versionFile',
    'artifacts',
    'deployName',
    'targets',
    'instructions',
    'notesInstructions',
    'tagPrefix',
  };

  /// Keys of the older format, replaced by [_keys] when the file is saved.
  static const _oldKeys = {'buildCommand', 'localDeployPath', 'remoteDeployPath', 'deployToRemote', 'deployToLocal'};

  Map<String, dynamic> toJson() {
    final builds = {
      for (final e in build.entries)
        if (e.value.trim().isNotEmpty) e.key: e.value.trim(),
    };
    return {
      if (builds.isNotEmpty) 'build': builds.length == 1 && builds.containsKey('any') ? builds['any'] : builds,
      'releaseBranches': releaseBranches,
      'allowedDirtyPaths': allowedDirtyPaths,
      if (versionFile != null) 'versionFile': versionFile!.toJson(),
      'artifacts': [for (final a in artifacts) a.toJson()],
      'deployName': deployName.toJson(),
      'targets': [for (final t in targets) t.toJson()],
      'instructions': instructions,
      'notesInstructions': notesInstructions,
      if (tagPrefix != 'v') 'tagPrefix': tagPrefix,
    };
  }

  /// Writes these settings to `.release.json` in [repoPath], keeping any keys
  /// Sprig doesn't know about. Settings read from `.releaser` move to `.release.json`;
  /// the `.releaser` file is left alone.
  Future<void> save(String repoPath) async {
    final file = File(p.join(repoPath, fileName));
    var kept = <String, dynamic>{};
    if (await file.exists()) {
      try {
        final old = jsonDecode(await file.readAsString());
        if (old is Map<String, dynamic>) {
          kept = {
            for (final e in old.entries)
              if (!_keys.contains(e.key) && !_oldKeys.contains(e.key)) e.key: e.value,
          };
        }
      } on FormatException {
        // An unreadable file is replaced.
      }
    }
    await file.writeAsString('${const JsonEncoder.withIndent('  ').convert({...toJson(), ...kept})}\n');
  }

  /// Settings to start from in a repository that has none, from what is in it:
  /// a version file it recognises, build.cmd / build.sh, and [branch] when it is main or master.
  static Future<ReleaseConfig> suggest(String repoPath, {String? branch}) async {
    bool has(String name) => File(p.join(repoPath, name)).existsSync();
    VersionFile? version;
    for (final v in knownVersionFiles) {
      final f = File(p.join(repoPath, v.path));
      if (await f.exists() && v.regExp.hasMatch(await f.readAsString())) {
        version = v;
        break;
      }
    }
    return ReleaseConfig(
      build: {
        if (has('build.cmd')) 'windows': 'build.cmd',
        if (has('build.sh')) 'linux': 'bash build.sh',
      },
      releaseBranches: [if (branch == 'main' || branch == 'master') branch!],
      versionFile: version,
      targets: const [
        TargetConfig(type: 'folder', name: 'Local', options: {'path': '_deploy/'}),
      ],
    );
  }

  /// Version files Sprig recognises when it suggests settings.
  static const knownVersionFiles = [
    VersionFile(path: 'pubspec.yaml', pattern: r'^version:\s*([^+\s]+)'),
    VersionFile(path: 'package.json', pattern: r'"version"\s*:\s*"([^"]+)"'),
    VersionFile(path: 'Cargo.toml', pattern: r'^version\s*=\s*"([^"]+)"'),
    VersionFile(path: 'CMakeLists.txt', pattern: r'project\([^)]*VERSION\s+([0-9.]+)'),
  ];

  /// The build command for [platform] (defaults to this machine's).
  String? buildFor([String? platform]) {
    final cmd = build[platform ?? Platform.operatingSystem] ?? build['any'];
    return cmd == null || cmd.trim().isEmpty ? null : cmd.trim();
  }

  /// The artifacts built on [platform] (defaults to this machine's).
  List<ReleaseArtifact> artifactsFor([String? platform]) =>
      artifacts.where((a) => a.platforms.isEmpty || a.platforms.contains(platform ?? Platform.operatingSystem)).toList();

  factory ReleaseConfig.fromJson(Map<String, dynamic> j) {
    final build = <String, String>{};
    final b = j['build'];
    if (b is String) {
      build['any'] = b;
    } else if (b is Map) {
      b.forEach((k, v) {
        if (v is String) build['$k'] = v;
      });
    }
    // Older files have one buildCommand for every platform.
    if (build.isEmpty && j['buildCommand'] is String) build['any'] = j['buildCommand'] as String;

    final targets = [for (final t in _list(j['targets'])) TargetConfig.fromJson(_map(t))];
    // Older files name a local and a remote folder instead of a target list.
    if (targets.isEmpty) {
      final local = j['localDeployPath'];
      if (local is String && local.isNotEmpty) targets.add(TargetConfig(type: 'folder', name: 'Local', options: {'path': local}));
      final remote = j['remoteDeployPath'];
      if (remote is String && remote.isNotEmpty) {
        targets.add(TargetConfig(type: 'folder', name: 'Remote', enabled: j['deployToRemote'] != false, options: {'path': remote}));
      }
    }

    final vf = j['versionFile'];
    return ReleaseConfig(
      build: build,
      releaseBranches: _strings(j['releaseBranches']),
      allowedDirtyPaths: _strings(j['allowedDirtyPaths']),
      versionFile: vf is Map ? VersionFile.fromJson(_map(vf)) : null,
      artifacts: [for (final a in _list(j['artifacts'])) ReleaseArtifact.fromJson(_map(a))],
      deployName: DeployName.fromJson(_map(j['deployName'])),
      targets: targets,
      instructions: _strings(j['instructions']),
      notesInstructions: _strings(j['notesInstructions']),
      tagPrefix: j['tagPrefix'] is String ? j['tagPrefix'] as String : 'v',
    );
  }

  /// Reads deploytool's `.releaser` format.
  factory ReleaseConfig.fromReleaser(Map<String, dynamic> j) {
    String s(String k) => j[k] is String ? (j[k] as String).trim() : '';
    final artifacts = <ReleaseArtifact>[
      if (s('executablePath').isNotEmpty) ReleaseArtifact(source: s('executablePath'), suffix: s('primaryArtifactSuffix')),
    ];
    final count = j['artifactCount'] is int ? j['artifactCount'] as int : 1;
    final extra = _list(j['additionalArtifacts']);
    for (var i = 0; i < count - 1 && i < extra.length; i++) {
      final a = _map(extra[i]);
      if ('${a['sourcePath'] ?? ''}'.trim().isEmpty) continue;
      artifacts.add(ReleaseArtifact(source: '${a['sourcePath']}'.trim(), suffix: '${a['suffix'] ?? ''}'.trim()));
    }
    return ReleaseConfig(
      build: {if (s('buildInstructions').isNotEmpty) 'any': s('buildInstructions')},
      artifacts: artifacts,
      deployName: DeployName.fromJson(_map(j['deployNameConfig'])),
      targets: [
        if (s('localDeployPath').isNotEmpty)
          TargetConfig(type: 'folder', name: 'Local', enabled: j['deployToLocal'] != false, options: {'path': s('localDeployPath')}),
        if (s('remoteDeployPath').isNotEmpty)
          TargetConfig(type: 'folder', name: 'Remote', enabled: j['deployToRemote'] != false, options: {'path': s('remoteDeployPath')}),
      ],
      source: legacyFileName,
    );
  }
}

/// A file whose version must match the tag, such as `pubspec.yaml`.
class VersionFile {
  final String path;

  /// Regular expression (multi-line) whose first group is the version.
  final String pattern;

  const VersionFile({required this.path, required this.pattern});

  factory VersionFile.fromJson(Map<String, dynamic> j) => VersionFile(path: '${j['path'] ?? ''}', pattern: '${j['pattern'] ?? r'^version:\s*([^+\s]+)'}');

  RegExp get regExp => RegExp(pattern, multiLine: true);

  Map<String, dynamic> toJson() => {'path': path, 'pattern': pattern};
}

/// A build output to deploy, found by a glob pattern relative to the repo root.
class ReleaseArtifact {
  final String source;

  /// Added to the deploy name, "windows-x64" gives "…-windows-x64.zip".
  final String suffix;
  final String description;

  /// Platforms that build this artifact; empty means every platform.
  final List<String> platforms;

  const ReleaseArtifact({required this.source, this.suffix = '', this.description = '', this.platforms = const []});

  factory ReleaseArtifact.fromJson(Map<String, dynamic> j) {
    final pf = j['platform'];
    return ReleaseArtifact(
      source: '${j['source'] ?? ''}',
      suffix: '${j['suffix'] ?? ''}',
      description: '${j['description'] ?? ''}',
      platforms: pf is String ? [pf] : _strings(pf),
    );
  }

  Map<String, dynamic> toJson() => {
    'source': source,
    if (suffix.isNotEmpty) 'suffix': suffix,
    if (platforms.length == 1) 'platform': platforms.single else if (platforms.length > 1) 'platform': platforms,
    if (description.isNotEmpty) 'description': description,
  };
}

/// Which parts make up the deployed file names: sprig-v0.3.0-0-main-ab12cd3-20261217.
class DeployName {
  final bool includeTag, includeCommitCount, includeBranch, includeShortSha, includeDate;

  const DeployName({
    this.includeTag = true,
    this.includeCommitCount = true,
    this.includeBranch = true,
    this.includeShortSha = true,
    this.includeDate = true,
  });

  factory DeployName.fromJson(Map<String, dynamic> j) => DeployName(
    includeTag: j['includeTag'] != false,
    includeCommitCount: j['includeCommitCount'] != false,
    includeBranch: j['includeBranch'] != false,
    includeShortSha: j['includeShortSha'] != false,
    includeDate: j['includeDate'] != false,
  );

  Map<String, dynamic> toJson() => {
    'includeTag': includeTag,
    'includeCommitCount': includeCommitCount,
    'includeBranch': includeBranch,
    'includeShortSha': includeShortSha,
    'includeDate': includeDate,
  };

  DeployName copyWith({bool? includeTag, bool? includeCommitCount, bool? includeBranch, bool? includeShortSha, bool? includeDate}) => DeployName(
    includeTag: includeTag ?? this.includeTag,
    includeCommitCount: includeCommitCount ?? this.includeCommitCount,
    includeBranch: includeBranch ?? this.includeBranch,
    includeShortSha: includeShortSha ?? this.includeShortSha,
    includeDate: includeDate ?? this.includeDate,
  );
}

/// One place a release is deployed to. [type] picks the kind of target
/// ("folder" today); [options] holds that kind's own settings.
class TargetConfig {
  final String type;
  final String name;

  /// Ticked by default in the deploy step.
  final bool enabled;
  final Map<String, dynamic> options;

  const TargetConfig({required this.type, required this.name, this.enabled = true, this.options = const {}});

  factory TargetConfig.fromJson(Map<String, dynamic> j) {
    final type = '${j['type'] ?? 'folder'}';
    return TargetConfig(
      type: type,
      name: '${j['name'] ?? type}',
      enabled: j['enabled'] != false,
      options: {
        for (final e in j.entries)
          if (!const {'type', 'name', 'enabled'}.contains(e.key)) e.key: e.value,
      },
    );
  }

  Map<String, dynamic> toJson() => {'type': type, 'name': name, if (!enabled) 'enabled': false, ...options};
}

List<Object?> _list(Object? v) => v is List ? v : const [];
Map<String, dynamic> _map(Object? v) => v is Map ? v.map((k, v) => MapEntry('$k', v)) : const {};
List<String> _strings(Object? v) => [
  for (final s in _list(v))
    if (s is String) s,
];
