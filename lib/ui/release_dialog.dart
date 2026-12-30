import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../git/repository.dart';
import '../release/ai.dart';
import '../release/config.dart';
import '../release/notes.dart';
import '../release/runner.dart';
import '../release/targets.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'ansi_text.dart';
import 'release_settings_dialog.dart';
import 'theme.dart';

/// Opens the Release dialog for [c], reading its `.release.json`.
Future<void> showReleaseDialog(BuildContext context, RepoController c) async {
  final ReleaseConfig? config;
  try {
    config = await ReleaseConfig.load(c.repo.path);
  } on FormatException catch (e) {
    c.onMessage?.call(e.message, isError: true);
    return;
  }
  if (config == null || !context.mounted) return;
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ReleaseDialog(c: c, config: config!, prefs: prefs),
  );
  await c.refresh();
}

enum ReleaseStep {
  checks('Checks', Icons.fact_check_outlined),
  version('Version', Icons.pin_outlined),
  notes('Release notes', Icons.notes),
  tag('Tag', Icons.sell_outlined),
  build('Build', Icons.construction),
  deploy('Deploy', Icons.drive_folder_upload_outlined),
  push('Push', Icons.upload);

  final String label;
  final IconData icon;
  const ReleaseStep(this.label, this.icon);
}

class ReleaseDialog extends StatefulWidget {
  final RepoController c;
  final ReleaseConfig config;
  final SharedPreferences prefs;
  const ReleaseDialog({super.key, required this.c, required this.config, required this.prefs});

  @override
  State<ReleaseDialog> createState() => _ReleaseDialogState();
}

class _ReleaseDialogState extends State<ReleaseDialog> {
  late ReleaseConfig _config = widget.config;
  late ReleaseRunner runner = ReleaseRunner(widget.c.repo, _config);
  GitRepository get repo => widget.c.repo;
  ReleaseConfig get config => _config;

  ReleaseFacts? _facts;
  String? _loadError;
  var _step = ReleaseStep.checks;
  var _reached = ReleaseStep.checks;
  final _done = <ReleaseStep>{};
  bool _busy = false;
  String? _error;

  final _tag = TextEditingController();
  final _notes = TextEditingController();

  /// The title the notes were last given, which tells a drafted heading from one written by hand.
  String _notesTitle = '';
  final _selected = <String>{};
  final _ticked = <int>{}; // instructions ticked off in the checks step
  bool _tagMadeHere = false;
  bool _pushed = false;

  /// Build and deploy without a version, tag or push, numbered after the last release.
  late bool _incremental = widget.prefs.getBool(_modeKey) ?? false;

  final _buildLog = <String>[];
  int? _buildCode;

  /// The number of the incremental build made in this dialog, once one succeeds.
  int? _builtNumber;

  List<(ReleaseArtifact, File)>? _artifacts;
  String? _deployBase;
  String? _artifactError;
  List<DeployTarget> _targets = [];
  Map<String, bool> _targetOn = {};
  Map<String, TextEditingController> _paths = {};

  /// Builds the deploy targets from the settings, after they load or change.
  void _setTargets() {
    for (final c in _paths.values) {
      c.dispose();
    }
    _targets = [for (final t in config.targets) _target(t)];
    _targetOn = {for (final t in _targets) t.name: t.config.enabled && t.problem == null};
    _paths = {for (final t in _targets.whereType<FolderTarget>()) t.name: TextEditingController(text: t.rawPath)};
  }

  /// Opens the release settings, then carries on with whatever was saved.
  Future<void> _editSettings() async {
    if (!await showReleaseSettings(context, widget.c)) return;
    final ReleaseConfig? fresh;
    try {
      fresh = await ReleaseConfig.load(repo.path);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    if (fresh == null || !mounted) return;
    setState(() {
      _config = fresh!;
      runner = ReleaseRunner(repo, fresh);
      _setTargets();
      _artifacts = null;
    });
    await _load();
    if (_step == ReleaseStep.deploy) await _findArtifacts();
  }

  final _deployLog = <String>[];

  String? _remote;
  final _pushLog = <String>[];

  String _pathKey(String target) => 'releaseTargetPath:${repo.path}:$target';
  // Keeps its old "Intermediate" name so the choice saved before the rename carries over.
  String get _modeKey => 'releaseIntermediate:${repo.path}';

  // ---------------------------------------------------------------- incremental builds

  /// The release incremental builds count from, v0.3.0.
  String get _base => runner.incrementalBase(_facts!);

  /// The number the next incremental build takes: commits since [_base], as `git describe` counts
  /// them, so it matches what a build script that stamps its version from git produces.
  int get _nextNumber => _facts!.buildNumber;

  /// v0.3.0.4: the release followed by the build number.
  String _incrementalVersion(int n) => '$_base.$n';

  List<ReleaseStep> get _steps => _incremental ? const [ReleaseStep.checks, ReleaseStep.build, ReleaseStep.deploy] : ReleaseStep.values;
  bool _reachable(ReleaseStep s) => _steps.indexOf(s) <= _steps.indexOf(_reached);

  /// Switches between a release and an incremental build, back at the checks.
  void _setIncremental(bool on) {
    widget.prefs.setBool(_modeKey, on);
    setState(() {
      _incremental = on;
      _step = _reached = ReleaseStep.checks;
      _done.removeWhere((s) => s != ReleaseStep.tag);
      _buildLog.clear();
      _buildCode = null;
      _builtNumber = null;
      _artifacts = null;
      _deployBase = null;
      _deployLog.clear();
      _error = null;
    });
  }

  DeployTarget _target(TargetConfig t, {String? override}) =>
      DeployTarget.create(t, repo.path, pathOverride: override ?? widget.prefs.getString(_pathKey(t.name)));

  @override
  void initState() {
    super.initState();
    _setTargets();
    _load(first: true);
  }

  @override
  void dispose() {
    _tag.dispose();
    _notes.dispose();
    for (final c in _paths.values) {
      c.dispose();
    }
    runner.cancelBuild();
    super.dispose();
  }

  Future<void> _load({bool first = false}) async {
    try {
      final f = await runner.gather();
      if (!mounted) return;
      setState(() {
        _facts = f;
        _loadError = null;
        if (first) {
          _tag.text = f.headTag ?? runner.suggestVersion(f).toString();
          _selected.addAll(f.commits.where((c) => c.userFacing).map((c) => c.hash));
          _notes.text = _grouped();
          _notesTitle = _title;
          if (f.headTag != null) _done.add(ReleaseStep.tag);
        }
        _remote ??= f.upstream?.split('/').first ?? (f.remotes.contains('origin') ? 'origin' : f.remotes.firstOrNull);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
    }
  }

  // ---------------------------------------------------------------- helpers

  String get _title => '${_projectName()} ${Version.parse(_tag.text)?.number ?? _tag.text.trim()}';
  String _projectName() {
    final n = repo.name;
    return n.isEmpty ? n : n[0].toUpperCase() + n.substring(1);
  }

  String _today() {
    final d = DateTime.now();
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  List<ReleaseCommit> get _chosen => [...?_facts?.commits.where((c) => _selected.contains(c.hash))];

  String _grouped() => groupedNotes(_title, _chosen, date: _today());

  /// Puts the chosen version in the notes' heading, unless the heading was written by hand.
  void _syncNotesTitle() {
    if (_title == _notesTitle) return;
    final drafted = '# $_notesTitle\n';
    if (_notes.text.startsWith(drafted)) _notes.text = _notes.text.replaceFirst(drafted, '# $_title\n');
    _notesTitle = _title;
  }

  /// A problem with the tag name typed in the version step, or null.
  String? get _tagProblem {
    final t = _tag.text.trim();
    if (t.isEmpty) return 'Enter a version.';
    if (!t.startsWith(config.tagPrefix) || Version.parse(t) == null) return 'Use the form ${config.tagPrefix}1.2.3.';
    final exists = widget.c.refs.any((r) => r.fullName == 'refs/tags/$t');
    if (exists && _facts?.headTag != t) return '$t already exists on another commit.';
    return null;
  }

  bool get _tagged => _facts?.headTag == _tag.text.trim();

  Future<void> _run(Future<void> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } on GitException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on NotesWriterException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _go(ReleaseStep s) {
    setState(() {
      _syncNotesTitle();
      _step = s;
      _error = null;
      if (!_reachable(s)) _reached = s;
    });
    if (s == ReleaseStep.deploy && _artifacts == null) _findArtifacts();
  }

  List<ReleaseCheck> _checks(ReleaseFacts f) => _incremental ? runner.incrementalChecks(f) : runner.checks(f, tag: _tag.text.trim());

  bool get _canGoOn => switch (_step) {
    ReleaseStep.checks => _facts != null && !_checks(_facts!).any((c) => c.level == CheckLevel.error),
    ReleaseStep.version => _tagProblem == null,
    ReleaseStep.notes => true,
    ReleaseStep.tag => _tagged,
    // An incremental build is deployed under its own number, so it has to be built here.
    ReleaseStep.build => !runner.building && (!_incremental || _builtNumber != null),
    ReleaseStep.deploy => !_busy,
    ReleaseStep.push => true,
  };

  Future<void> _close() async {
    if (runner.building) await runner.cancelBuild();
    if (_tagMadeHere && !_pushed && mounted) {
      final tag = _tag.text.trim();
      final keep = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Keep tag $tag?'),
          content: Text('$tag was created on this computer but hasn\'t been pushed. Keep it for later, or delete it?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Delete tag')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Keep tag')),
          ],
        ),
      );
      if (keep == null) return;
      if (!keep) await runner.deleteTag(tag);
    }
    if (mounted) Navigator.pop(context);
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final facts = _facts;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      contentPadding: EdgeInsets.zero,
      title: Row(
        children: [
          Icon(Icons.rocket_launch_outlined, color: scheme.primary),
          const SizedBox(width: 10),
          Text('${_incremental ? 'Incremental' : 'Release'} build of ${repo.name}'),
          const SizedBox(width: 10),
          if (facts != null)
            Text(
              _incremental ? '$_base  →  ${_incrementalVersion(_builtNumber ?? _nextNumber)}' : '${facts.lastTag ?? 'first release'}  →  ${_tag.text.trim()}',
              style: monoStyle.copyWith(fontSize: 13, color: scheme.outline),
            ),
          const Spacer(),
          Text('${config.source} · ${Platform.operatingSystem}', style: TextStyle(fontSize: 12, color: scheme.outline)),
          IconButton(
            tooltip: 'Release settings',
            onPressed: _busy || runner.building ? null : _editSettings,
            icon: const Icon(Icons.tune),
          ),
          IconButton(tooltip: 'Close', onPressed: _busy ? null : _close, icon: const Icon(Icons.close)),
        ],
      ),
      content: SizedBox(
        width: 980,
        height: 600,
        child: Column(
          children: [
            const Divider(height: 1),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _rail(scheme),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: _loadError != null
                          ? Text(_loadError!, style: TextStyle(color: scheme.error))
                          : facts == null
                          ? const Center(child: CircularProgressIndicator())
                          : _body(facts, scheme),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: scheme.errorContainer,
                child: SelectableText(_error!, style: TextStyle(color: scheme.onErrorContainer)),
              ),
            const Divider(height: 1),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _rail(ColorScheme scheme) => SizedBox(
    width: 180,
    child: ListView(
      padding: const EdgeInsets.all(8),
      children: [
        for (final s in _steps)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Material(
              color: s == _step ? scheme.secondaryContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _reachable(s) && !_busy && !runner.building ? () => _go(s) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  child: Row(
                    children: [
                      Icon(
                        _done.contains(s) ? Icons.check_circle : s.icon,
                        size: 18,
                        color: _done.contains(s) ? const Color(0xFF34C17B) : (_reachable(s) ? scheme.onSurface : scheme.outline),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          s.label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: _reachable(s) ? null : scheme.outline),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _footer() {
    final i = _steps.indexOf(_step);
    final last = i == _steps.length - 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          if (_busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const Spacer(),
          if (i > 0) TextButton(onPressed: _busy || runner.building ? null : () => _go(_steps[i - 1]), child: const Text('Back')),
          const SizedBox(width: 8),
          if (last)
            FilledButton(onPressed: _busy ? null : _close, child: const Text('Done'))
          else
            FilledButton(
              onPressed: !_busy && _canGoOn
                  ? () {
                      _done.add(_step);
                      _go(_steps[i + 1]);
                    }
                  : null,
              child: Text('Next: ${_steps[i + 1].label.toLowerCase()}'),
            ),
        ],
      ),
    );
  }

  Widget _body(ReleaseFacts f, ColorScheme scheme) => switch (_step) {
    ReleaseStep.checks => _checksStep(f, scheme),
    ReleaseStep.version => _versionStep(f, scheme),
    ReleaseStep.notes => _notesStep(f, scheme),
    ReleaseStep.tag => _tagStep(f, scheme),
    ReleaseStep.build => _buildStep(scheme),
    ReleaseStep.deploy => _deployStep(scheme),
    ReleaseStep.push => _pushStep(f, scheme),
  };

  Widget _heading(String text, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Text(text, style: Theme.of(context).textTheme.titleMedium),
        const Spacer(),
        ?trailing,
      ],
    ),
  );

  Widget _console(List<String> lines, ColorScheme scheme) => _Console(lines: lines, length: lines.length);

  // ---------------------------------------------------------------- steps

  Widget _checksStep(ReleaseFacts f, ColorScheme scheme) {
    final checks = _checks(f);
    return ListView(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.rocket_launch_outlined, size: 18), label: Text('Release build')),
              ButtonSegment(value: true, icon: Icon(Icons.construction, size: 18), label: Text('Incremental build')),
            ],
            selected: {_incremental},
            onSelectionChanged: _busy ? null : (v) => _setIncremental(v.single),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _incremental
              ? 'Builds and deploys what is in the working tree as ${_incrementalVersion(_nextNumber)}, without changing the version, tagging or pushing. '
                    'The last number counts the commits since $_base, as git describe does.'
              : 'Sets the version, tags it with release notes, then builds, deploys and pushes.',
          style: TextStyle(fontSize: 12.5, color: scheme.outline),
        ),
        const SizedBox(height: 14),
        _heading(
          _incremental ? 'Before you build' : 'Before you release',
          trailing: TextButton.icon(onPressed: _busy ? null : () => _run(_load), icon: const Icon(Icons.refresh, size: 18), label: const Text('Check again')),
        ),
        for (final c in checks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  switch (c.level) {
                    CheckLevel.ok => Icons.check_circle_outline,
                    CheckLevel.warning => Icons.warning_amber_rounded,
                    CheckLevel.error => Icons.error_outline,
                  },
                  size: 18,
                  color: switch (c.level) {
                    CheckLevel.ok => const Color(0xFF34C17B),
                    CheckLevel.warning => const Color(0xFFE0A030),
                    CheckLevel.error => scheme.error,
                  },
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(c.text)),
              ],
            ),
          ),
        if (config.instructions.isNotEmpty) ...[
          const SizedBox(height: 18),
          _heading('Instructions from ${config.source}'),
          for (final (i, s) in config.instructions.indexed)
            CheckboxListTile(
              value: _ticked.contains(i),
              onChanged: (v) => setState(() => v! ? _ticked.add(i) : _ticked.remove(i)),
              title: Text(s, style: const TextStyle(fontSize: 13.5)),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
        ],
      ],
    );
  }

  Widget _versionStep(ReleaseFacts f, ColorScheme scheme) {
    final last = f.lastTag == null ? null : Version.parse(f.lastTag!);
    final problem = _tagProblem;
    final want = Version.parse(_tag.text.trim())?.number;
    final vf = config.versionFile;
    void set(Version v) => setState(() => _tag.text = v.toString());
    return ListView(
      children: [
        _heading('Version'),
        Text(
          f.lastTag == null
              ? 'This is the first release: there is no ${config.tagPrefix}x.y.z tag yet.'
              : 'The last release is ${f.lastTag}, ${f.commits.length} commit${f.commits.length == 1 ? '' : 's'} ago.',
        ),
        const SizedBox(height: 14),
        if (last != null)
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(onPressed: () => set(last.bumpPatch()), child: Text('Patch  ${last.bumpPatch()}')),
              OutlinedButton(onPressed: () => set(last.bumpMinor()), child: Text('Minor  ${last.bumpMinor()}')),
              OutlinedButton(onPressed: () => set(last.bumpMajor()), child: Text('Major  ${last.bumpMajor()}')),
            ],
          ),
        const SizedBox(height: 14),
        SizedBox(
          width: 260,
          child: TextField(
            controller: _tag,
            enabled: !_tagMadeHere,
            onChanged: (_) => setState(() {}),
            style: monoStyle.copyWith(fontSize: 15),
            decoration: InputDecoration(labelText: 'Tag', errorText: problem),
          ),
        ),
        if (vf != null) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              Icon(
                f.fileVersion == want ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                size: 18,
                color: f.fileVersion == want ? const Color(0xFF34C17B) : const Color(0xFFE0A030),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text('${vf.path} says ${f.fileVersion ?? 'nothing'}${f.fileVersion == want ? '.' : ', not $want.'}')),
            ],
          ),
          if (want != null && f.fileVersion != null && f.fileVersion != want && !_tagged) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        await runner.commitFileVersion(want);
                        await _load();
                      }),
                icon: const Icon(Icons.edit_note, size: 18),
                label: Text('Set ${vf.path} to $want and commit'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _notesStep(ReleaseFacts f, ColorScheme scheme) {
    final ai = AiSettings.load(widget.prefs);
    final writer = ai.writer();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          'Release notes',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: _busy ? null : () => setState(() => _notes.text = _grouped()),
                icon: const Icon(Icons.format_list_bulleted, size: 18),
                label: const Text('Group by type'),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: writer == null ? 'Choose an AI provider in Settings to draft notes' : 'Draft the notes with ${writer.label}',
                child: OutlinedButton.icon(
                  onPressed: _busy || writer == null || _chosen.isEmpty
                      ? null
                      : () => _run(() async {
                          final text = await writer.write(
                            system: notesSystemPrompt(config.notesInstructions),
                            prompt: notesPrompt(title: _title, date: _today(), commits: _chosen),
                          );
                          if (mounted) setState(() => _notes.text = '${text.trim()}\n');
                        }),
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: const Text('Draft with AI'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 330,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_selected.length} of ${f.commits.length} commits${f.lastTag == null ? '' : ' since ${f.lastTag}'}',
                      style: TextStyle(fontSize: 12.5, color: scheme.outline),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final c in f.commits)
                            InkWell(
                              onTap: () => setState(() => _selected.contains(c.hash) ? _selected.remove(c.hash) : _selected.add(c.hash)),
                              child: Row(
                                children: [
                                  Checkbox(
                                    value: _selected.contains(c.hash),
                                    visualDensity: VisualDensity.compact,
                                    onChanged: (v) => setState(() => v! ? _selected.add(c.hash) : _selected.remove(c.hash)),
                                  ),
                                  Text(c.shortHash, style: monoStyle.copyWith(fontSize: 12, color: scheme.outline)),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Tooltip(
                                      message: c.body.isEmpty ? c.subject : '${c.subject}\n\n${c.body}',
                                      waitDuration: const Duration(milliseconds: 600),
                                      child: Text(c.subject, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: TextField(
                  controller: _notes,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: monoStyle.copyWith(fontSize: 13),
                  decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '# Release notes in Markdown'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'The notes become the tag\'s message and are saved next to the deployed files.',
          style: TextStyle(fontSize: 12, color: scheme.outline),
        ),
      ],
    );
  }

  Widget _tagStep(ReleaseFacts f, ColorScheme scheme) {
    final tag = _tag.text.trim();
    return ListView(
      children: [
        _heading('Tag'),
        Text(
          _tagged
              ? '$tag is on ${f.shortHash}${f.branch == null ? '' : ' (${f.branch})'}.${_tagMadeHere ? ' It stays on this computer until the push step.' : ''}'
              : 'Creates the annotated tag $tag on ${f.shortHash}${f.branch == null ? '' : ' (${f.branch})'}, with the release notes as its message. '
                    'It stays on this computer until the push step, so a failed build can still be undone.',
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            if (!_tagged)
              FilledButton.icon(
                onPressed: _busy || _tagProblem != null
                    ? null
                    : () => _run(() async {
                        await runner.createTag(tag, _notes.text);
                        _tagMadeHere = true;
                        await _load();
                      }),
                icon: const Icon(Icons.sell_outlined, size: 18),
                label: Text('Create tag $tag'),
              )
            else if (_tagMadeHere && !_pushed)
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        await runner.deleteTag(tag);
                        _tagMadeHere = false;
                        _done.remove(ReleaseStep.tag);
                        await _load();
                      }),
                icon: const Icon(Icons.undo, size: 18),
                label: Text('Delete tag $tag'),
              ),
          ],
        ),
        if (_tagProblem != null && !_tagged)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_tagProblem!, style: TextStyle(color: scheme.error)),
          ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(_notes.text.trim().isEmpty ? '(no notes)' : _notes.text.trim(), style: monoStyle.copyWith(fontSize: 12.5)),
        ),
      ],
    );
  }

  Widget _buildStep(ColorScheme scheme) {
    final cmd = config.buildFor();
    final running = runner.building;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          'Build',
          trailing: cmd == null
              ? null
              : running
              ? OutlinedButton.icon(onPressed: runner.cancelBuild, icon: const Icon(Icons.stop, size: 18), label: const Text('Cancel'))
              : FilledButton.icon(
                  onPressed: _busy ? null : _runBuild,
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: Text(_buildCode == null ? 'Run build' : 'Run again'),
                ),
        ),
        if (cmd == null)
          Text('${config.source} has no build command for ${Platform.operatingSystem}, so there is nothing to build here.')
        else ...[
          if (_incremental)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                running || _builtNumber == null
                    ? 'Builds ${_incrementalVersion(_nextNumber)}.'
                    : _nextNumber == _builtNumber
                    ? 'Built ${_incrementalVersion(_builtNumber!)}. Running it again rebuilds ${_incrementalVersion(_nextNumber)}; a commit moves it to the next number.'
                    : 'Built ${_incrementalVersion(_builtNumber!)}. Running it again makes ${_incrementalVersion(_nextNumber)}.',
              ),
            ),
          Text(cmd, style: monoStyle.copyWith(fontSize: 13, color: scheme.outline)),
          const SizedBox(height: 10),
          Expanded(child: _console(_buildLog, scheme)),
          const SizedBox(height: 8),
          if (running)
            const Text('Building…')
          else if (_buildCode == 0)
            const Text('Build finished.', style: TextStyle(color: Color(0xFF34C17B)))
          else if (_buildCode != null)
            Text('The build failed (exit code $_buildCode).', style: TextStyle(color: scheme.error)),
        ],
      ],
    );
  }

  /// Runs the build command; an incremental build is numbered from the commits as they are now.
  Future<void> _runBuild() async {
    if (_incremental) {
      // A commit made while the dialog was open moves the number.
      try {
        final f = await runner.gather();
        if (!mounted) return;
        setState(() => _facts = f);
      } catch (_) {}
    }
    final number = _incremental ? _nextNumber : null;
    setState(() {
      _buildLog.clear();
      _buildCode = null;
      _error = null;
    });
    int code;
    try {
      code = await runner.build((l) {
        if (mounted) setState(() => _buildLog.add(l));
      });
    } catch (e) {
      _buildLog.add('$e');
      code = -1;
    }
    if (!mounted) return;
    setState(() {
      _buildCode = code;
      if (code == 0) {
        _builtNumber = number;
        _done.add(ReleaseStep.build);
        _artifacts = null; // look for the new files
      }
    });
  }

  Future<void> _findArtifacts() => _run(() async {
    try {
      final found = await runner.findArtifacts();
      final base = await runner.deployName(version: _builtNumber == null ? null : _incrementalVersion(_builtNumber!));
      if (mounted) {
        setState(() {
          _artifacts = found;
          _deployBase = base;
          _artifactError = null;
        });
      }
    } on StateError catch (e) {
      if (mounted) setState(() => _artifactError = e.message);
    }
  });

  /// Notes for the incremental build, from the working tree as it is now.
  Future<String> _incrementalNotes() async {
    final f = await runner.gather();
    final number = '${Version.parse(_base)?.number ?? _base}.$_builtNumber';
    return incrementalNotes('${_projectName()} $number', f, base: _base, date: _today());
  }

  Future<void> _deploy() => _run(() async {
    _deployLog.clear();
    final bundle = ReleaseBundle(
      files: {for (final (a, f) in _artifacts!) f: ReleaseRunner.artifactName(_deployBase!, a, f)},
      notesFileName: '${_deployBase}_notes.md',
      notes: _incremental ? await _incrementalNotes() : _notes.text,
    );
    var failed = false;
    for (final t in config.targets) {
      if (_targetOn[t.name] != true) continue;
      final typed = _paths[t.name]?.text.trim();
      // A folder typed here is remembered for this repo on this computer.
      if (typed != null) {
        final configured = '${t.options['path'] ?? ''}'.trim();
        if (typed.isEmpty || typed == configured) {
          await widget.prefs.remove(_pathKey(t.name));
        } else {
          await widget.prefs.setString(_pathKey(t.name), typed);
        }
      }
      final target = _target(t, override: typed);
      if (target.problem != null) {
        setState(() => _deployLog.add('${t.name}: ${target.problem}'));
        failed = true;
        continue;
      }
      try {
        await target.deploy(bundle, (l) => setState(() => _deployLog.add(l)));
      } catch (e) {
        setState(() => _deployLog.add('${t.name} failed: $e'));
        failed = true;
      }
    }
    setState(() {
      _deployLog.add(failed ? 'Deploy finished with errors.' : 'Deployed.');
      if (!failed) _done.add(ReleaseStep.deploy);
    });
  });

  /// Opens [t]'s folder, as typed in the deploy step, in the file manager.
  Future<void> _openFolder(FolderTarget t) async {
    final target = _target(t.config, override: _paths[t.name]?.text.trim()) as FolderTarget;
    final problem = target.problem ?? (await Directory(target.folder).exists() ? null : '${target.folder} doesn\'t exist yet; deploying creates it.');
    if (!mounted) return;
    setState(() => _error = problem);
    if (problem == null) await RepoActions.launch(target.folder);
  }

  Widget _deployStep(ColorScheme scheme) {
    final arts = _artifacts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          'Deploy',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(onPressed: _busy ? null : _findArtifacts, icon: const Icon(Icons.refresh, size: 18), label: const Text('Look again')),
              const SizedBox(width: 6),
              FilledButton.icon(
                onPressed: _busy || arts == null || arts.isEmpty || !_targetOn.values.any((v) => v) ? null : _deploy,
                icon: const Icon(Icons.drive_folder_upload_outlined, size: 18),
                label: const Text('Deploy'),
              ),
            ],
          ),
        ),
        Text('Files', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        if (_artifactError != null)
          Text(_artifactError!, style: TextStyle(color: scheme.error))
        else if (arts == null)
          const Text('Looking for the built files…')
        else if (arts.isEmpty)
          Text('${config.source} lists no files to deploy for ${Platform.operatingSystem}.')
        else
          for (final (a, f) in arts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  const Icon(Icons.insert_drive_file_outlined, size: 16),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '${p.relative(f.path, from: repo.path)}  →  ${ReleaseRunner.artifactName(_deployBase!, a, f)}',
                      style: monoStyle.copyWith(fontSize: 12.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        if (_deployBase != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('Notes  →  ${_deployBase}_notes.md', style: monoStyle.copyWith(fontSize: 12.5, color: scheme.outline)),
          ),
        const SizedBox(height: 14),
        Text('Targets', style: Theme.of(context).textTheme.labelLarge),
        if (config.targets.isEmpty) Text('${config.source} lists no deploy targets.', style: TextStyle(color: scheme.outline)),
        for (final t in _targets)
          Row(
            children: [
              Checkbox(value: _targetOn[t.name], onChanged: t is UnsupportedTarget ? null : (v) => setState(() => _targetOn[t.name] = v!)),
              SizedBox(width: 110, child: Text(t.name, overflow: TextOverflow.ellipsis)),
              Expanded(
                child: t is FolderTarget
                    ? TextField(
                        controller: _paths[t.name],
                        style: monoStyle.copyWith(fontSize: 12.5),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Folder on this computer',
                          helperText: t.configuredPath.isEmpty ? null : 'In ${config.source}: ${t.configuredPath}',
                        ),
                      )
                    : Text(t.problem ?? t.destination, style: TextStyle(color: scheme.outline)),
              ),
              if (t is FolderTarget)
                IconButton(
                  tooltip: 'Open folder',
                  onPressed: () => _openFolder(t),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                ),
            ],
          ),
        const SizedBox(height: 10),
        Expanded(child: _console(_deployLog, scheme)),
      ],
    );
  }

  Widget _pushStep(ReleaseFacts f, ColorScheme scheme) {
    final tag = _tag.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Push'),
        if (!_tagged)
          Text('There is no tag $tag to push. Go back to the tag step to create it.', style: TextStyle(color: scheme.error))
        else if (f.remotes.isEmpty)
          const Text('This repository has no remote. Add one from the Remotes dialog, then come back.')
        else ...[
          Text(
            f.branch == null
                ? 'Pushes the tag $tag.'
                : 'Pushes ${f.branch}${f.ahead > 0 ? ' (${f.ahead} commit${f.ahead == 1 ? '' : 's'} ahead)' : ''} and the tag $tag together.',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('Remote'),
              const SizedBox(width: 12),
              DropdownButton<String>(
                value: _remote,
                items: [for (final r in f.remotes) DropdownMenuItem(value: r, child: Text(r))],
                onChanged: _busy ? null : (v) => setState(() => _remote = v),
              ),
              const SizedBox(width: 16),
              FilledButton.icon(
                onPressed: _busy || _remote == null || _pushed
                    ? null
                    : () => _run(() async {
                        _pushLog.clear();
                        final code = await runner.push(_remote!, f.branch, tag, (l) {
                          if (mounted) setState(() => _pushLog.add(l));
                        });
                        if (code != 0) throw StateError('The push failed (exit code $code).');
                        _pushed = true;
                        _done.add(ReleaseStep.push);
                        await _load();
                      }),
                icon: const Icon(Icons.upload, size: 18),
                label: Text(_pushed ? 'Pushed' : 'Push'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(child: _console(_pushLog, scheme)),
        ],
      ],
    );
  }
}

/// Command output that follows the newest line while it is scrolled to the bottom.
class _Console extends StatefulWidget {
  final List<String> lines;

  /// The line count, so a list that grew in place still rebuilds this widget.
  final int length;
  const _Console({required this.lines, required this.length});

  @override
  State<_Console> createState() => _ConsoleState();
}

class _ConsoleState extends State<_Console> {
  final _scroll = ScrollController();

  // The lines parsed so far, and the colour in force after the last one.
  final _raw = <String>[];
  final _parsed = <List<AnsiSpan>>[];
  var _end = AnsiStyle.plain;

  /// Parses the lines added since the last build, starting over when the list was cleared.
  void _catchUp() {
    final lines = widget.lines;
    if (lines.length < _raw.length || (_raw.isNotEmpty && !identical(lines[_raw.length - 1], _raw.last))) {
      _raw.clear();
      _parsed.clear();
      _end = AnsiStyle.plain;
    }
    for (var i = _raw.length; i < lines.length; i++) {
      final (spans, end) = parseAnsi(lines[i], _end);
      _raw.add(lines[i]);
      _parsed.add(spans);
      _end = end;
    }
  }

  @override
  void didUpdateWidget(_Console old) {
    super.didUpdateWidget(old);
    if (widget.length == old.length) return;
    // Follow the output unless the user has scrolled up to read something.
    final follow = !_scroll.hasClients || _scroll.position.pixels >= _scroll.position.maxScrollExtent - 24;
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final style = monoStyle.copyWith(fontSize: 12);
    _catchUp();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(8)),
      child: SelectionArea(
        child: ListView.builder(
          controller: _scroll,
          itemCount: _parsed.length,
          itemBuilder: (_, i) => Text.rich(ansiTextSpan(_parsed[i], style, dark: dark)),
        ),
      ),
    );
  }
}
