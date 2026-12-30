import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../release/config.dart';
import '../repo_controller.dart';
import 'theme.dart';

/// Opens the release settings of [c]'s repository, starting from suggested
/// settings when it has none. Returns true when `.release.json` was saved.
Future<bool> showReleaseSettings(BuildContext context, RepoController c) async {
  ReleaseConfig? config;
  try {
    config = await ReleaseConfig.load(c.repo.path);
  } on FormatException catch (e) {
    c.onMessage?.call('${e.message}. Saving here replaces it.', isError: true);
  }
  final existing = config != null;
  config ??= await ReleaseConfig.suggest(c.repo.path, branch: c.state.currentBranch);
  if (!context.mounted) return false;
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ReleaseSettingsDialog(repoPath: c.repo.path, config: config!, existing: existing),
  );
  if (saved == true) {
    c.onMessage?.call('Saved ${ReleaseConfig.fileName}. Commit it to share these settings.');
    await c.refresh();
  }
  return saved == true;
}

class ReleaseSettingsDialog extends StatefulWidget {
  final String repoPath;
  final ReleaseConfig config;

  /// False when [config] is a suggestion for a repository without settings.
  final bool existing;
  const ReleaseSettingsDialog({super.key, required this.repoPath, required this.config, this.existing = true});

  @override
  State<ReleaseSettingsDialog> createState() => _ReleaseSettingsDialogState();
}

const _platforms = {'any': 'All platforms', 'windows': 'Windows', 'linux': 'Linux', 'macos': 'macOS'};

class _ArtifactRow {
  final source = TextEditingController();
  final suffix = TextEditingController();
  final description = TextEditingController();
  String platform = 'any';
  _ArtifactRow([ReleaseArtifact? a]) {
    if (a == null) return;
    source.text = a.source;
    suffix.text = a.suffix;
    description.text = a.description;
    platform = a.platforms.length == 1 ? a.platforms.single : 'any';
  }
  void dispose() {
    source.dispose();
    suffix.dispose();
    description.dispose();
  }
}

class _TargetRow {
  final name = TextEditingController();
  final path = TextEditingController();
  bool enabled = true;
  String type = 'folder';
  Map<String, dynamic> options = const {};
  _TargetRow([TargetConfig? t]) {
    if (t == null) return;
    name.text = t.name;
    path.text = '${t.options['path'] ?? ''}';
    enabled = t.enabled;
    type = t.type;
    options = t.options;
  }
  void dispose() {
    name.dispose();
    path.dispose();
  }
}

class _ReleaseSettingsDialogState extends State<ReleaseSettingsDialog> {
  ReleaseConfig get c => widget.config;

  late final _build = {for (final k in _platforms.keys) k: TextEditingController(text: c.build[k] ?? '')};
  late final _versionPath = TextEditingController(text: c.versionFile?.path ?? '');
  late final _versionPattern = TextEditingController(text: c.versionFile?.pattern ?? ReleaseConfig.knownVersionFiles.first.pattern);
  late final _tagPrefix = TextEditingController(text: c.tagPrefix);
  late final _branches = TextEditingController(text: c.releaseBranches.join(', '));
  late final _dirty = TextEditingController(text: c.allowedDirtyPaths.join(', '));
  late final _instructions = TextEditingController(text: c.instructions.join('\n'));
  late final _notesInstructions = TextEditingController(text: c.notesInstructions.join('\n'));
  late final _artifacts = [for (final a in c.artifacts) _ArtifactRow(a)];
  late final _targets = [for (final t in c.targets) _TargetRow(t)];
  late DeployName _name = c.deployName;
  String? _error;

  List<TextEditingController> get _fields => [
    ..._build.values,
    _versionPath,
    _versionPattern,
    _tagPrefix,
    _branches,
    _dirty,
    _instructions,
    _notesInstructions,
  ];

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    for (final r in _artifacts) {
      r.dispose();
    }
    for (final r in _targets) {
      r.dispose();
    }
    super.dispose();
  }

  List<String> _split(String s, {bool lines = false}) => s.split(lines ? '\n' : RegExp(r'[,\n]')).map((x) => x.trim()).where((x) => x.isNotEmpty).toList();

  /// What the version pattern finds in the version file, for the line under it.
  (bool, String) _versionStatus() {
    final path = _versionPath.text.trim();
    if (path.isEmpty) return (true, 'No version file: the tag alone sets the version.');
    final RegExp re;
    try {
      re = RegExp(_versionPattern.text, multiLine: true);
    } on FormatException catch (e) {
      return (false, 'The pattern isn\'t a valid regular expression: ${e.message}');
    }
    final f = File(p.join(widget.repoPath, path));
    if (!f.existsSync()) return (false, '$path isn\'t in the repository.');
    final m = re.firstMatch(f.readAsStringSync());
    if (m == null || m.groupCount < 1 || m.group(1) == null) return (false, 'The pattern finds no version in $path. Its first group must capture the version.');
    return (true, 'Finds version ${m.group(1)} in $path.');
  }

  Future<void> _save() async {
    if (_versionPath.text.trim().isNotEmpty) {
      try {
        RegExp(_versionPattern.text);
      } on FormatException catch (e) {
        return setState(() => _error = 'The version pattern isn\'t a valid regular expression: ${e.message}');
      }
      if (!_versionPattern.text.contains('(')) {
        return setState(() => _error = 'The version pattern needs a group in parentheses that captures the version.');
      }
    }
    final names = <String>{};
    for (final t in _targets) {
      final n = t.name.text.trim();
      if (n.isEmpty) return setState(() => _error = 'Every deploy target needs a name.');
      if (!names.add(n.toLowerCase())) return setState(() => _error = 'Two deploy targets are called $n. Give each its own name.');
    }
    final config = ReleaseConfig(
      build: {for (final e in _build.entries) e.key: e.value.text.trim()},
      releaseBranches: _split(_branches.text),
      allowedDirtyPaths: _split(_dirty.text),
      versionFile: _versionPath.text.trim().isEmpty ? null : VersionFile(path: _versionPath.text.trim(), pattern: _versionPattern.text),
      artifacts: [
        for (final a in _artifacts)
          if (a.source.text.trim().isNotEmpty)
            ReleaseArtifact(
              source: a.source.text.trim(),
              suffix: a.suffix.text.trim(),
              description: a.description.text.trim(),
              platforms: a.platform == 'any' ? const [] : [a.platform],
            ),
      ],
      deployName: _name,
      targets: [
        for (final t in _targets)
          TargetConfig(
            type: t.type,
            name: t.name.text.trim(),
            enabled: t.enabled,
            options: {...t.options, if (t.type == 'folder') 'path': t.path.text.trim()},
          ),
      ],
      instructions: _split(_instructions.text, lines: true),
      notesInstructions: _split(_notesInstructions.text, lines: true),
      tagPrefix: _tagPrefix.text.trim(),
    );
    try {
      await config.save(widget.repoPath);
      if (mounted) Navigator.pop(context, true);
    } on FileSystemException catch (e) {
      setState(() => _error = 'Couldn\'t save ${ReleaseConfig.fileName}: ${e.osError?.message ?? e.message}');
    }
  }

  // ---------------------------------------------------------------- layout

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = p.basename(widget.repoPath);
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.tune, color: scheme.primary),
          const SizedBox(width: 10),
          Text('Release settings for $name'),
        ],
      ),
      content: SizedBox(
        width: 900,
        height: 620,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing
                  ? (c.source == ReleaseConfig.legacyFileName
                        ? 'Read from deploytool\'s .releaser. Saving writes them to .release.json; .releaser is left as it is.'
                        : 'Saved in .release.json in the repository root. Commit it so everyone releases the same way.')
                  : 'This repository has no release settings yet. These are suggestions from what is in it; saving creates .release.json.',
              style: TextStyle(color: scheme.outline, fontSize: 12.5),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(right: 12),
                children: [
                  _section('Build', 'Commands run from the repository root. Leave a platform empty when it isn\'t built there.', [
                    _grid([
                      for (final e in _platforms.entries)
                        TextField(
                          controller: _build[e.key],
                          style: monoStyle.copyWith(fontSize: 13),
                          decoration: InputDecoration(labelText: e.key == 'any' ? 'All platforms (when one has no command)' : e.value, isDense: true),
                        ),
                    ]),
                  ]),
                  _versionSection(scheme),
                  _section('Branches and changes', null, [
                    _grid([
                      TextField(
                        controller: _branches,
                        decoration: const InputDecoration(labelText: 'Release branches', helperText: 'Comma-separated; empty allows any branch', isDense: true),
                      ),
                      TextField(
                        controller: _dirty,
                        style: monoStyle.copyWith(fontSize: 13),
                        decoration: const InputDecoration(
                          labelText: 'Changes allowed during a release',
                          helperText: 'Paths or patterns, comma-separated: dist/, *.log',
                          isDense: true,
                        ),
                      ),
                    ]),
                  ]),
                  _artifactSection(scheme),
                  _targetSection(scheme),
                  _nameSection(scheme),
                  _section('Instructions', null, [
                    _grid([
                      TextField(
                        controller: _instructions,
                        minLines: 3,
                        maxLines: 6,
                        decoration: const InputDecoration(
                          labelText: 'Before you release',
                          helperText: 'One per line, shown as reminders in the checks step',
                          alignLabelWithHint: true,
                        ),
                      ),
                      TextField(
                        controller: _notesInstructions,
                        minLines: 3,
                        maxLines: 6,
                        decoration: const InputDecoration(
                          labelText: 'Release notes',
                          helperText: 'One per line, given to whoever writes the notes (or the AI)',
                          alignLabelWithHint: true,
                        ),
                      ),
                    ]),
                  ]),
                ],
              ),
            ),
            if (_error != null)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(6)),
                child: Text(_error!, style: TextStyle(color: scheme.onErrorContainer)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: Text(widget.existing && c.source == ReleaseConfig.fileName ? 'Save' : 'Create .release.json')),
      ],
    );
  }

  Widget _section(String title, String? help, List<Widget> children, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            ?trailing,
          ],
        ),
        if (help != null) Text(help, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline)),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  );

  /// Two fields side by side per row.
  Widget _grid(List<Widget> fields) => Column(
    children: [
      for (var i = 0; i < fields.length; i += 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: fields[i]),
              const SizedBox(width: 16),
              Expanded(child: i + 1 < fields.length ? fields[i + 1] : const SizedBox()),
            ],
          ),
        ),
    ],
  );

  Widget _versionSection(ColorScheme scheme) {
    final (ok, status) = _versionStatus();
    return _section('Version', 'The file whose version must match the tag; the version step offers to update it.', [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 210,
            child: TextField(
              controller: _versionPath,
              onChanged: (_) => setState(() {}),
              style: monoStyle.copyWith(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Version file', hintText: 'pubspec.yaml', isDense: true),
            ),
          ),
          const SizedBox(width: 6),
          PopupMenuButton<VersionFile>(
            tooltip: 'Common version files',
            icon: const Icon(Icons.arrow_drop_down),
            onSelected: (v) => setState(() {
              _versionPath.text = v.path;
              _versionPattern.text = v.pattern;
            }),
            itemBuilder: (_) => [for (final v in ReleaseConfig.knownVersionFiles) PopupMenuItem(value: v, child: Text(v.path))],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _versionPattern,
              onChanged: (_) => setState(() {}),
              enabled: _versionPath.text.trim().isNotEmpty,
              style: monoStyle.copyWith(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Pattern (its first group is the version)', isDense: true),
            ),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 90,
            child: TextField(
              controller: _tagPrefix,
              style: monoStyle.copyWith(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Tag prefix', isDense: true),
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          Icon(ok ? Icons.check_circle_outline : Icons.warning_amber_rounded, size: 16, color: ok ? const Color(0xFF34C17B) : const Color(0xFFE0A030)),
          const SizedBox(width: 6),
          Expanded(child: Text(status, style: const TextStyle(fontSize: 12.5))),
        ],
      ),
    ]);
  }

  Widget _artifactSection(ColorScheme scheme) => _section(
    'Files to deploy',
    'Patterns from the repository root (* within a folder, ** across folders); the newest match is deployed.',
    [
      if (_artifacts.isEmpty) Text('No files yet.', style: TextStyle(color: scheme.outline, fontSize: 13)),
      for (final a in _artifacts)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              Expanded(
                flex: 4,
                child: TextField(
                  controller: a.source,
                  style: monoStyle.copyWith(fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Pattern', hintText: 'dist/app-*-windows-x64.zip', isDense: true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: a.suffix,
                  style: monoStyle.copyWith(fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Name suffix', hintText: 'windows-x64', isDense: true),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 140,
                child: DropdownButtonFormField<String>(
                  initialValue: a.platform,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Built on', isDense: true),
                  items: [for (final e in _platforms.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setState(() => a.platform = v ?? 'any'),
                ),
              ),
              IconButton(
                tooltip: 'Remove this file',
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: () => setState(() {
                  _artifacts.remove(a);
                  a.dispose();
                }),
              ),
            ],
          ),
        ),
    ],
    trailing: TextButton.icon(
      onPressed: () => setState(() => _artifacts.add(_ArtifactRow())),
      icon: const Icon(Icons.add, size: 18),
      label: const Text('Add file'),
    ),
  );

  Widget _targetSection(ColorScheme scheme) => _section(
    'Deploy targets',
    'Folders the release is copied to: a relative path is taken from the repository root. Google Drive for desktop and network shares work as folders. '
        'Where a folder differs between computers, leave it here and set it in the deploy step.',
    [
      if (_targets.isEmpty) Text('No targets yet.', style: TextStyle(color: scheme.outline, fontSize: 13)),
      for (final t in _targets)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              SizedBox(
                width: 170,
                child: TextField(
                  controller: t.name,
                  decoration: const InputDecoration(labelText: 'Name', isDense: true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: t.type == 'folder'
                    ? TextField(
                        controller: t.path,
                        style: monoStyle.copyWith(fontSize: 13),
                        decoration: const InputDecoration(labelText: 'Folder', hintText: r'_deploy/  or  G:\Shared drives\Releases', isDense: true),
                      )
                    : Text('A "${t.type}" target; this version of Sprig keeps its settings but can\'t edit them.', style: TextStyle(color: scheme.outline)),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Ticked in the deploy step unless you untick it',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(value: t.enabled, onChanged: (v) => setState(() => t.enabled = v ?? true)),
                    const Text('On by default', style: TextStyle(fontSize: 13)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Remove this target',
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: () => setState(() {
                  _targets.remove(t);
                  t.dispose();
                }),
              ),
            ],
          ),
        ),
    ],
    trailing: TextButton.icon(
      onPressed: () => setState(() => _targets.add(_TargetRow()..name.text = _targets.isEmpty ? 'Local' : 'Folder ${_targets.length + 1}')),
      icon: const Icon(Icons.add, size: 18),
      label: const Text('Add folder'),
    ),
  );

  Widget _nameSection(ColorScheme scheme) {
    final n = _name;
    final parts = [
      p.basename(widget.repoPath),
      if (n.includeTag) '${_tagPrefix.text.trim()}1.2.0',
      if (n.includeCommitCount) '0',
      if (n.includeBranch) 'main',
      if (n.includeShortSha) 'ab12cd3',
      if (n.includeDate) '20261217',
    ];
    Widget chip(String label, bool on, DeployName Function(bool) set) =>
        FilterChip(label: Text(label), selected: on, onSelected: (v) => setState(() => _name = set(v)));
    return _section('Deployed file names', null, [
      Wrap(
        spacing: 8,
        children: [
          chip('Tag', n.includeTag, (v) => n.copyWith(includeTag: v)),
          chip('Commits since tag', n.includeCommitCount, (v) => n.copyWith(includeCommitCount: v)),
          chip('Branch', n.includeBranch, (v) => n.copyWith(includeBranch: v)),
          chip('Short hash', n.includeShortSha, (v) => n.copyWith(includeShortSha: v)),
          chip('Date', n.includeDate, (v) => n.copyWith(includeDate: v)),
        ],
      ),
      const SizedBox(height: 6),
      Text('For example ${parts.join('-')}-windows-x64.zip', style: monoStyle.copyWith(fontSize: 12.5, color: scheme.outline)),
    ]);
  }
}
