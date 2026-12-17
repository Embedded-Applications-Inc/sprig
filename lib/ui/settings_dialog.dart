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
Future<int?> showSettingsDialog(BuildContext context, {required int sidebarMaxRows, required SharedPreferences prefs, RepoController? repo}) => showDialog<int>(
  context: context,
  builder: (_) => _SettingsDialog(sidebarMaxRows: sidebarMaxRows, prefs: prefs, repo: repo),
);

class _SettingsDialog extends StatefulWidget {
  final int sidebarMaxRows;
  final SharedPreferences prefs;
  final RepoController? repo;
  const _SettingsDialog({required this.sidebarMaxRows, required this.prefs, this.repo});

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final _rows = TextEditingController(text: '${widget.sidebarMaxRows}');
  late final AiSettings _ai = AiSettings.load(widget.prefs);
  late String _provider = _ai.provider;
  late final _model = TextEditingController(text: _ai.model);
  late final _key = TextEditingController(text: _ai.apiKey);
  bool _showKey = false;

  @override
  void dispose() {
    _rows.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await AiSettings(provider: _provider, model: _model.text, apiKey: _key.text).save(widget.prefs);
    if (mounted) Navigator.pop(context, int.tryParse(_rows.text) ?? defaultSidebarMaxRows);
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
                onChanged: (v) => setState(() => _provider = v ?? AiSettings.none),
              ),
              if (ai) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _model,
                  decoration: InputDecoration(labelText: 'Model', hintText: AiSettings.defaultModels[_provider], helperText: 'Leave empty for the default'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _key,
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
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
