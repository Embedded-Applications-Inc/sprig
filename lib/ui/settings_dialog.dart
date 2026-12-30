import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../release/ai.dart';
import '../release/config.dart';
import '../repo_controller.dart';
import 'release_settings_dialog.dart';

/// Default for the sidebar row limit edited by [showSettingsDialog].
const defaultSidebarMaxRows = 15;

/// Shows the app settings. The release-notes AI settings are saved to [prefs] here.
/// [repo] is the repository in the active tab, whose release settings can be opened from here.
///
/// Returns the new sidebar row limit (rows per section before it scrolls;
/// 0 = no limit), or null if the dialog was cancelled.
///
/// [writerFor] makes the writer that tests a key and lists its models; tests replace it.
Future<int?> showSettingsDialog(
  BuildContext context, {
  required int sidebarMaxRows,
  required SharedPreferences prefs,
  RepoController? repo,
  NotesWriter? Function(AiSettings) writerFor = _defaultWriter,
}) => showDialog<int>(
  context: context,
  builder: (_) => _SettingsDialog(sidebarMaxRows: sidebarMaxRows, prefs: prefs, repo: repo, writerFor: writerFor),
);

NotesWriter? _defaultWriter(AiSettings s) => s.writer();

class _SettingsDialog extends StatefulWidget {
  final int sidebarMaxRows;
  final SharedPreferences prefs;
  final RepoController? repo;
  final NotesWriter? Function(AiSettings) writerFor;
  const _SettingsDialog({required this.sidebarMaxRows, required this.prefs, required this.writerFor, this.repo});

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final _rows = TextEditingController(text: '${widget.sidebarMaxRows}');
  late final AiSettings _ai = AiSettings.load(widget.prefs);
  late String _provider = _ai.provider;
  late String _model = _ai.model;

  /// The API key, or the server address for a provider that has no key.
  late final _access = TextEditingController(text: _ai.access);
  bool _showKey = false;

  /// What was entered for the providers looked at before the current one.
  final _others = <String, AiSettings>{};

  /// The outcome of testing [_access] as it is now: its models, or what went wrong.
  /// Both are null until the test has finished.
  List<AiModel>? _models;
  String? _testError;

  /// Whether [_testError] only means that no key has been entered yet.
  bool _needsKey = false;
  bool _testing = false;

  /// Counts the tests, so that a reply about an earlier key or provider is ignored.
  int _testRun = 0;
  Timer? _testSoon;

  @override
  void initState() {
    super.initState();
    if (_ai.enabled) _test();
  }

  @override
  void dispose() {
    _testSoon?.cancel();
    _rows.dispose();
    _access.dispose();
    super.dispose();
  }

  AiSettings get _edited => AiSettings(provider: _provider, model: _model, access: _access.text.trim());

  /// Whether the provider or its key or address was changed here and hasn't passed a test.
  bool get _unproven => _edited.enabled && _models == null && (_provider != _ai.provider || _edited.access != _ai.access);

  void _forgetTest() {
    _testSoon?.cancel();
    _testRun++;
    _testing = false;
    _models = null;
    _testError = null;
    _needsKey = false;
  }

  void _accessChanged(String _) {
    setState(_forgetTest);
    // Wait for a pause, so that typing a key doesn't send every prefix of it.
    _testSoon = Timer(const Duration(milliseconds: 800), _test);
  }

  void _providerChanged(String? provider) {
    setState(() {
      _forgetTest();
      _others[_provider] = _edited;
      _provider = provider ?? AiSettings.none;
      final now = _others.remove(_provider) ?? AiSettings.load(widget.prefs, provider: _provider);
      _access.text = now.access;
      _model = now.model;
    });
    if (_edited.enabled) _test();
  }

  /// Tests the key or address by listing the models it gives.
  Future<void> _test() async {
    final writer = widget.writerFor(_edited);
    if (writer == null) return;
    setState(() {
      _forgetTest();
      _testing = true;
    });
    final run = _testRun;
    List<AiModel>? models;
    String? error;
    var needsKey = false;
    try {
      models = await writer.models();
    } on NoCredentialException {
      needsKey = true;
      error = 'Enter an API key to test it and list its models.';
    } on NotesWriterException catch (e) {
      error = e.message;
    }
    if (!mounted || run != _testRun) return;
    setState(() {
      _testing = false;
      _models = models;
      // Without a default there is nothing to fall back on, so start with the first one.
      if (models != null && models.isNotEmpty && _edited.effectiveModel.isEmpty) _model = models.first.id;
      _testError = error;
      _needsKey = needsKey;
    });
  }

  /// Saves and closes. A new key is tested first; if it fails, the dialog stays
  /// open to show why, and saving again keeps the key anyway (say, when offline).
  Future<void> _save() async {
    if (_unproven && _testError == null) {
      await _test();
      if (!mounted || _unproven) return;
    }
    for (final s in _others.values) {
      await s.save(widget.prefs);
    }
    await _edited.save(widget.prefs); // Last, as it sets the provider in use.
    if (mounted) Navigator.pop(context, int.tryParse(_rows.text) ?? defaultSidebarMaxRows);
  }

  String _modelName(String id) {
    final models = _models;
    if (models == null) return id;
    for (final m in models) {
      if (m.id == id) return m.name;
    }
    return '$id (not in the list)';
  }

  Widget _modelPicker() {
    final models = _models ?? const <AiModel>[];
    final fallback = AiSettings.providers[_provider]?.defaultModel ?? '';
    return DropdownButtonFormField<String>(
      key: ValueKey(_provider),
      initialValue: _model,
      isExpanded: true,
      menuMaxHeight: 400,
      decoration: InputDecoration(labelText: 'Model', helperText: _models == null ? 'Models are listed once the test passes' : null),
      items: [
        if (fallback.isNotEmpty)
          DropdownMenuItem(value: '', child: Text('Default: ${_modelName(fallback)}'))
        else if (_model.isEmpty)
          const DropdownMenuItem(value: '', child: Text('None chosen yet')),
        // Keep a saved model selectable when the list is missing or no longer has it.
        if (_model.isNotEmpty && !models.any((m) => m.id == _model)) DropdownMenuItem(value: _model, child: Text(_modelName(_model))),
        for (final m in models) DropdownMenuItem(value: m.id, child: Text(m.name)),
      ],
      onChanged: (v) => setState(() => _model = v ?? ''),
    );
  }

  /// The test's outcome, with the button that runs it again.
  Widget _testStatus(AiProvider provider) {
    final scheme = Theme.of(context).colorScheme;
    final models = _models;
    final (icon, color, text) = switch ((_testing, _testError, models)) {
      (true, _, _) => (null, scheme.outline, 'Testing…'),
      (_, final String prompt, _) when _needsKey => (Icons.info_outline, scheme.primary, prompt),
      (_, final String error, _) => (Icons.error_outline, scheme.error, error),
      (_, _, final List<AiModel> found) => (
        Icons.check_circle_outline,
        scheme.primary,
        '${provider.usesKey && _edited.access.isNotEmpty ? 'The key works' : 'Connected'}: ${found.length} model${found.length == 1 ? '' : 's'} available.',
      ),
      _ => (null, scheme.outline, 'Not tested yet'),
    };
    return Row(
      children: [
        if (_testing)
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        else if (icon != null)
          Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: SelectableText(text, style: TextStyle(fontSize: 12.5, color: color)),
        ),
        TextButton(onPressed: _testing ? null : _test, child: const Text('Test')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    final ai = AiSettings.providers[_provider];
    return AlertDialog(
      title: const Text('Settings'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _rows,
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                decoration: const InputDecoration(labelText: 'Sidebar rows per section before scrolling', helperText: '0 shows every row'),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 24),
              Text('Releases', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              if (widget.repo == null)
                Text('Open a repository to set up its releases.', style: TextStyle(color: outline, fontSize: 12.5))
              else ...[
                Text(
                  ReleaseConfig.existsIn(widget.repo!.repo.path)
                      ? '${widget.repo!.repo.name} has release settings.'
                      : '${widget.repo!.repo.name} has no release settings yet.',
                  style: TextStyle(color: outline, fontSize: 12.5),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await showReleaseSettings(context, widget.repo!);
                      if (mounted) setState(() {});
                    },
                    icon: const Icon(Icons.tune, size: 18),
                    label: Text(ReleaseConfig.existsIn(widget.repo!.repo.path) ? 'Edit release settings…' : 'Set up releases…'),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              Text('Release notes AI', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text('Drafts release notes from the commits in a release.', style: TextStyle(color: outline, fontSize: 12.5)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _provider,
                decoration: const InputDecoration(labelText: 'Provider'),
                items: [
                  const DropdownMenuItem(value: AiSettings.none, child: Text('None')),
                  for (final e in AiSettings.providers.entries) DropdownMenuItem(value: e.key, child: Text(e.value.name)),
                ],
                onChanged: _providerChanged,
              ),
              if (ai != null) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _access,
                  onChanged: _accessChanged,
                  onSubmitted: (_) => _test(),
                  obscureText: ai.usesKey && !_showKey,
                  decoration: InputDecoration(
                    labelText: ai.usesKey ? 'API key (optional)' : 'Server address (optional)',
                    helperText: [ai.accessHelp, if (ai.usesKey) 'A key typed here is saved unencrypted in Sprig\'s settings file.'].join('\n'),
                    helperMaxLines: 5,
                    suffixIcon: ai.usesKey
                        ? IconButton(
                            tooltip: _showKey ? 'Hide key' : 'Show key',
                            icon: Icon(_showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                            onPressed: () => setState(() => _showKey = !_showKey),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 4),
                _testStatus(ai),
                const SizedBox(height: 8),
                _modelPicker(),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: Text(_unproven && _testError != null ? 'Save anyway' : 'Save')),
      ],
    );
  }
}
