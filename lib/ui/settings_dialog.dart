import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  late final _key = TextEditingController(text: _ai.apiKey);
  bool _showKey = false;

  /// The outcome of testing the key as it is now: its models, or what went wrong.
  /// Both are null until the test has finished.
  List<AiModel>? _models;
  String? _keyError;

  /// Whether [_keyError] only means that no key has been entered yet.
  bool _needsKey = false;
  bool _testing = false;

  /// Whether the test is waiting for a sign-in in the browser.
  bool _signingIn = false;

  /// Counts the tests, so that a reply about an earlier key is ignored.
  int _testRun = 0;
  Timer? _testSoon;

  @override
  void initState() {
    super.initState();
    if (_ai.enabled) _testKey();
  }

  @override
  void dispose() {
    _testSoon?.cancel();
    _rows.dispose();
    _key.dispose();
    super.dispose();
  }

  AiSettings get _edited => AiSettings(provider: _provider, model: _model, apiKey: _key.text.trim());

  /// Whether the provider or key was changed here and hasn't passed a test.
  bool get _unproven => _edited.enabled && _models == null && (_provider != _ai.provider || _edited.apiKey != _ai.apiKey);

  void _forgetTest() {
    _testSoon?.cancel();
    _testRun++;
    _testing = false;
    _signingIn = false;
    _models = null;
    _keyError = null;
    _needsKey = false;
  }

  void _keyChanged(String _) {
    setState(_forgetTest);
    // Wait for a pause, so that typing a key doesn't send every prefix of it.
    _testSoon = Timer(const Duration(milliseconds: 800), _testKey);
  }

  void _providerChanged(String? provider) {
    setState(() {
      _forgetTest();
      _provider = provider ?? AiSettings.none;
    });
    if (_edited.enabled) _testKey();
  }

  /// Tests the key by listing the models it can use. With [signIn], having no key
  /// or other credential starts a sign-in in the browser instead of asking for one.
  Future<void> _testKey({bool signIn = false}) async {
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
      try {
        models = await writer.models();
      } on NoCredentialException {
        if (!signIn || !mounted || run != _testRun) rethrow;
        setState(() => _signingIn = true);
        await writer.signIn();
        models = await writer.models();
      }
    } on NoCredentialException {
      needsKey = true;
      error = 'Enter an API key, or press Test to sign in with your browser.';
    } on NotesWriterException catch (e) {
      error = e.message;
    }
    if (!mounted || run != _testRun) return;
    setState(() {
      _testing = false;
      _signingIn = false;
      _models = models;
      _keyError = error;
      _needsKey = needsKey;
    });
  }

  /// Saves and closes. A new key is tested first; if it fails, the dialog stays
  /// open to show why, and saving again keeps the key anyway (say, when offline).
  Future<void> _save() async {
    if (_unproven && _keyError == null) {
      await _testKey();
      if (!mounted || _unproven) return;
    }
    await _edited.save(widget.prefs);
    if (mounted) Navigator.pop(context, int.tryParse(_rows.text) ?? defaultSidebarMaxRows);
  }

  String _modelName(String id) {
    final models = _models;
    if (models == null) return id;
    for (final m in models) {
      if (m.id == id) return m.name;
    }
    return '$id (not in the list for this key)';
  }

  Widget _modelPicker() {
    final models = _models ?? const <AiModel>[];
    return DropdownButtonFormField<String>(
      initialValue: _model,
      isExpanded: true,
      menuMaxHeight: 400,
      decoration: InputDecoration(
        labelText: 'Model',
        helperText: _models == null ? 'The other models are listed once the key passes its test' : null,
      ),
      items: [
        DropdownMenuItem(value: '', child: Text('Default: ${_modelName(AiSettings.defaultModels[_provider] ?? '')}')),
        // Keep a saved model selectable when the list is missing or no longer has it.
        if (_model.isNotEmpty && !models.any((m) => m.id == _model)) DropdownMenuItem(value: _model, child: Text(_modelName(_model))),
        for (final m in models) DropdownMenuItem(value: m.id, child: Text(m.name)),
      ],
      onChanged: (v) => setState(() => _model = v ?? ''),
    );
  }

  /// The test's outcome, with the button that runs it again.
  Widget _keyStatus() {
    final scheme = Theme.of(context).colorScheme;
    final models = _models;
    final (icon, color, text) = switch ((_testing, _keyError, models)) {
      (true, _, _) => (null, scheme.outline, _signingIn ? 'Finish signing in in your browser…' : 'Testing…'),
      (_, final String prompt, _) when _needsKey => (Icons.info_outline, scheme.primary, prompt),
      (_, final String error, _) => (Icons.error_outline, scheme.error, error),
      (_, _, final List<AiModel> found) => (
        Icons.check_circle_outline,
        scheme.primary,
        '${_edited.apiKey.isEmpty ? 'The sign-in' : 'The key'} works: ${found.length} model${found.length == 1 ? '' : 's'} available.',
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
        TextButton(onPressed: _testing ? null : () => _testKey(signIn: true), child: const Text('Test')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    final ai = _provider != AiSettings.none;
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
                  for (final e in AiSettings.providers.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: _providerChanged,
              ),
              if (ai) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _key,
                  onChanged: _keyChanged,
                  onSubmitted: (_) => _testKey(),
                  obscureText: !_showKey,
                  decoration: InputDecoration(
                    labelText: 'API key (optional)',
                    helperText:
                        'Empty uses an "ant auth login" sign-in or ANTHROPIC_API_KEY.\nA key typed here is saved unencrypted in Sprig\'s settings file.',
                    helperMaxLines: 3,
                    suffixIcon: IconButton(
                      tooltip: _showKey ? 'Hide key' : 'Show key',
                      icon: Icon(_showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                      onPressed: () => setState(() => _showKey = !_showKey),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                _keyStatus(),
                const SizedBox(height: 8),
                _modelPicker(),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: Text(_unproven && _keyError != null ? 'Save anyway' : 'Save')),
      ],
    );
  }
}
