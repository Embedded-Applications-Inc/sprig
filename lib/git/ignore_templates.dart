import 'dart:io';

import 'package:path/path.dart' as p;

/// A block of .gitignore rules for one kind of project, plus how to spot it.
class IgnoreTemplate {
  final String name;
  final List<String> rules;

  /// File names (exact) or extensions (starting with '.') that indicate this project type.
  final List<String> markers;
  final bool always; // applied to every repository
  const IgnoreTemplate(this.name, this.rules, {this.markers = const [], this.always = false});

  String get header => '# --- $name ---';
  String get block => '$header\n${rules.join('\n')}\n';
}

const ignoreTemplates = <IgnoreTemplate>[
  IgnoreTemplate('OS & editor junk', [
    '.DS_Store',
    'Thumbs.db',
    'desktop.ini',
    '.directory',
    '*~',
    '*.swp',
    '*.swo',
    '.idea/',
    '*.iml',
    '.vscode/*',
    '!.vscode/extensions.json',
    '!.vscode/settings.json',
    '!.vscode/launch.json',
    '!.vscode/tasks.json',
  ], always: true),
  IgnoreTemplate('Secrets & logs', ['.env', '.env.*', '!.env.example', '*.log', 'logs/'], always: true),
  IgnoreTemplate(
    'Flutter / Dart',
    [
      '.dart_tool/',
      'build/',
      '.flutter-plugins',
      '.flutter-plugins-dependencies',
      '.packages',
      '.pub-cache/',
      '.pub/',
      '**/flutter/ephemeral/',
      '**/Flutter/ephemeral/',
      '**/Pods/',
      '**/generated_plugin_registrant.*',
      '*.g.dart.bak',
    ],
    markers: ['pubspec.yaml'],
  ),
  IgnoreTemplate(
    'Node / JavaScript',
    [
      'node_modules/',
      'dist/',
      '.next/',
      '.nuxt/',
      '.svelte-kit/',
      '.parcel-cache/',
      '.turbo/',
      '.cache/',
      'coverage/',
      'npm-debug.log*',
      'yarn-error.log*',
      '.pnpm-store/',
    ],
    markers: ['package.json'],
  ),
  IgnoreTemplate(
    'Python',
    [
      '__pycache__/',
      '*.py[cod]',
      '.venv/',
      'venv/',
      'env/',
      '*.egg-info/',
      '.eggs/',
      'dist/',
      'build/',
      '.pytest_cache/',
      '.mypy_cache/',
      '.ruff_cache/',
      '.tox/',
      '.ipynb_checkpoints/',
    ],
    markers: ['pyproject.toml', 'requirements.txt', 'setup.py', 'Pipfile', '.py', '.ipynb'],
  ),
  IgnoreTemplate('Rust', ['target/', '**/*.rs.bk'], markers: ['Cargo.toml']),
  IgnoreTemplate('Go', ['bin/', '*.test', '*.out'], markers: ['go.mod']),
  IgnoreTemplate(
    'C / C++ / CMake',
    [
      'build/',
      'cmake-build-*/',
      'CMakeFiles/',
      'CMakeCache.txt',
      'compile_commands.json',
      '.cache/clangd/',
      '*.o',
      '*.obj',
      '*.d',
      '*.a',
      '*.lib',
      '*.so',
      '*.so.*',
      '*.dylib',
      '*.dll',
      '*.exe',
      '*.out',
    ],
    markers: ['CMakeLists.txt', 'Makefile', 'meson.build', '.c', '.cpp', '.cc', '.h', '.hpp'],
  ),
  IgnoreTemplate(
    'Embedded firmware',
    [
      '*.elf',
      '*.map',
      '*.lst',
      '*.su',
      '.pio/',
      'Debug/',
      'Release/',
      'Objects/',
      'Listings/',
      '*.uvguix.*',
      '*.uvoptx',
      'JLinkLog.txt',
      '# Uncomment if you don\'t want release images in git:',
      '# *.hex',
      '# *.bin',
    ],
    markers: ['platformio.ini', '.ioc', '.uvprojx', '.cproject', '.ld', 'west.yml', 'prj.conf', 'sdkconfig'],
  ),
  IgnoreTemplate(
    'KiCad',
    ['*-backups/', '*.kicad_prl', 'fp-info-cache', '*.lck', '~*.lck', '_autosave-*', '*-bak', '*.bak', '\\#auto_saved_files\\#'],
    markers: ['.kicad_pro', '.kicad_pcb', '.kicad_sch'],
  ),
  IgnoreTemplate(
    'Java / Kotlin / Gradle',
    ['.gradle/', 'build/', 'out/', 'target/', '*.class', 'local.properties', '.kotlin/'],
    markers: ['build.gradle', 'build.gradle.kts', 'settings.gradle', 'pom.xml', 'gradlew'],
  ),
  IgnoreTemplate('.NET', ['bin/', 'obj/', '.vs/', '*.user', '*.suo', 'TestResults/'], markers: ['.csproj', '.sln', '.fsproj', '.vbproj']),
  IgnoreTemplate(
    'Unity',
    ['/[Ll]ibrary/', '/[Tt]emp/', '/[Oo]bj/', '/[Bb]uild/', '/[Bb]uilds/', '/[Ll]ogs/', '/[Uu]ser[Ss]ettings/', '*.pidb', '*.unityproj'],
    markers: ['ProjectVersion.txt'],
  ),
  IgnoreTemplate('LaTeX', ['*.aux', '*.bbl', '*.blg', '*.fdb_latexmk', '*.fls', '*.synctex.gz', '*.toc', '*.out'], markers: ['.tex']),
];

/// Directories never worth descending into while detecting project types.
const _skipDirs = {
  '.git', 'node_modules', 'build', '.dart_tool', 'target', '.venv', 'venv', '__pycache__', 'dist', '.gradle', 'obj', 'bin', '.pio', //
  'Library', 'Pods', '.idea', '.vs',
};

/// Looks at the first few levels of [dir] and returns the templates that apply
/// (always-on templates first).
List<IgnoreTemplate> detectTemplates(String dir, {int maxDepth = 3, int maxEntries = 5000}) {
  final names = <String>{};
  final exts = <String>{};
  var seen = 0;
  void walk(Directory d, int depth) {
    if (depth > maxDepth || seen > maxEntries) return;
    List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in entries) {
      if (++seen > maxEntries) return;
      final base = p.basename(e.path);
      if (e is Directory) {
        if (!_skipDirs.contains(base)) walk(e, depth + 1);
      } else {
        names.add(base);
        final ext = p.extension(base);
        if (ext.isNotEmpty) exts.add(ext.toLowerCase());
      }
    }
  }

  walk(Directory(dir), 0);
  return [
    for (final t in ignoreTemplates)
      if (t.always || t.markers.any((m) => m.startsWith('.') ? exts.contains(m) : names.contains(m))) t,
  ];
}

/// Builds .gitignore text from [existing] content plus the given templates'
/// blocks (skipping blocks that are already present).
String buildGitignore(String existing, Iterable<IgnoreTemplate> templates) {
  final b = StringBuffer();
  final trimmed = existing.trimRight();
  if (trimmed.isNotEmpty) b.writeln(trimmed);
  for (final t in templates) {
    if (existing.contains(t.header)) continue;
    if (b.isNotEmpty) b.writeln();
    b.write(t.block);
  }
  return b.toString();
}

/// Adds or removes a template's block in editable .gitignore [text].
String toggleBlock(String text, IgnoreTemplate t, bool on) {
  if (on) {
    if (text.contains(t.header)) return text;
    return '${text.trimRight()}${text.trim().isEmpty ? '' : '\n\n'}${t.block}';
  }
  return removeBlock(text, t.header);
}

/// Removes the block that starts at [header] and runs to the next "# --- " header or the end.
String removeBlock(String text, String header) {
  final start = text.indexOf(header);
  if (start < 0) return text;
  var end = text.indexOf('\n# --- ', start + header.length);
  end = end < 0 ? text.length : end + 1;
  final out = text.substring(0, start) + text.substring(end);
  return '${out.replaceAll(RegExp(r'\n{3,}'), '\n\n').trimRight()}\n';
}

const largeFilesHeader = '# --- Large files ---';

/// Adds or removes a single path in the "Large files" block.
String setLargeFileIgnored(String text, String path, bool ignored) {
  final line = '/${path.replaceAll(' ', r'\ ')}';
  final lines = text.split('\n');
  if (!ignored) {
    lines.remove(line);
    var t = lines.join('\n');
    // Drop the header if its block became empty.
    final h = t.indexOf(largeFilesHeader);
    if (h >= 0) {
      final after = t.substring(h + largeFilesHeader.length).trimLeft();
      if (after.isEmpty || after.startsWith('# --- ')) t = removeBlock(t, largeFilesHeader);
    }
    return t;
  }
  if (lines.contains(line)) return text;
  if (!text.contains(largeFilesHeader)) {
    return '${text.trimRight()}\n\n$largeFilesHeader\n$line\n';
  }
  final i = lines.indexOf(largeFilesHeader);
  lines.insert(i + 1, line);
  return lines.join('\n');
}
