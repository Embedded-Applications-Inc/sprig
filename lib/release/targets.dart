import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';

/// What gets deployed: the built files under their release names, and the notes.
class ReleaseBundle {
  /// Source file → file name to deploy it as.
  final Map<File, String> files;
  final String notesFileName;
  final String notes;
  const ReleaseBundle({required this.files, required this.notesFileName, required this.notes});
}

/// A place a release is deployed to.
///
/// Folder targets copy files into a folder, which also covers network shares
/// and synced folders such as Google Drive for desktop. New kinds (a GitHub or
/// GitLab release, Bitbucket Downloads, …) are added as subclasses and picked
/// in [DeployTarget.create] by the `type` in `.release.json`.
abstract class DeployTarget {
  final TargetConfig config;
  DeployTarget(this.config);

  String get name => config.name;

  /// One line saying where the files go, for the deploy step.
  String get destination;

  /// A reason this target can't run as configured, or null when it can.
  String? get problem => null;

  /// True for targets that publish to the git host and so need the tag pushed first.
  bool get needsPushedTag => false;

  Future<void> deploy(ReleaseBundle bundle, void Function(String line) log);

  /// The target for [c]. [pathOverride] replaces a folder target's path on this machine.
  static DeployTarget create(TargetConfig c, String repoPath, {String? pathOverride}) => switch (c.type) {
    'folder' => FolderTarget(c, repoPath, pathOverride: pathOverride),
    _ => UnsupportedTarget(c),
  };
}

/// Copies the release into a folder; a relative path is taken from the repo root.
class FolderTarget extends DeployTarget {
  final String repoPath;
  final String? pathOverride;
  FolderTarget(super.config, this.repoPath, {this.pathOverride});

  /// The path from `.release.json`, before any override on this machine.
  String get configuredPath => '${config.options['path'] ?? ''}'.trim();

  String get rawPath => (pathOverride ?? '').trim().isNotEmpty ? pathOverride!.trim() : configuredPath;

  /// The folder after expanding `~`, `%NAME%` and `${NAME}`, made absolute.
  String get folder {
    final expanded = expandPath(rawPath);
    return p.normalize(p.isAbsolute(expanded) ? expanded : p.join(repoPath, expanded));
  }

  @override
  String get destination => rawPath.isEmpty ? '(no folder set)' : folder;

  @override
  String? get problem => rawPath.isEmpty ? 'No folder is set for $name.' : null;

  @override
  Future<void> deploy(ReleaseBundle bundle, void Function(String line) log) async {
    final dir = Directory(folder);
    await dir.create(recursive: true);
    for (final e in bundle.files.entries) {
      final dest = p.join(dir.path, e.value);
      await e.key.copy(dest);
      log('$name: ${e.value}');
    }
    await File(p.join(dir.path, bundle.notesFileName)).writeAsString(bundle.notes);
    log('$name: ${bundle.notesFileName}');
  }
}

/// A target whose type this version of Sprig doesn't know; it is listed but can't run.
class UnsupportedTarget extends DeployTarget {
  UnsupportedTarget(super.config);

  @override
  String get destination => '"${config.type}" target';

  @override
  String? get problem => 'Sprig can\'t deploy to "${config.type}" targets yet.';

  @override
  Future<void> deploy(ReleaseBundle bundle, void Function(String line) log) async => throw StateError(problem!);
}

/// Expands a leading `~` and environment variables written `%NAME%` or `${NAME}`.
String expandPath(String path, {Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  String lookup(String name) {
    if (Platform.isWindows) {
      final key = env.keys.where((k) => k.toUpperCase() == name.toUpperCase()).firstOrNull;
      return key == null ? '' : env[key]!;
    }
    return env[name] ?? '';
  }

  var s = path.replaceAllMapped(RegExp(r'%([A-Za-z_][A-Za-z0-9_]*)%|\$\{([A-Za-z_][A-Za-z0-9_]*)\}'), (m) => lookup(m[1] ?? m[2]!));
  if (s == '~' || s.startsWith('~/') || s.startsWith(r'~\')) {
    final home = lookup(Platform.isWindows ? 'USERPROFILE' : 'HOME');
    s = home + s.substring(1);
  }
  return s;
}
