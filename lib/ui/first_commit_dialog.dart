import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../git/ignore_templates.dart';
import '../git/repository.dart';
import 'theme.dart';

const _largeFileBytes = 25 * 1024 * 1024;

String formatBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// Reviews the first commit of a freshly created repository: suggests a
/// .gitignore for the detected project types, flags big files, and shows
/// live what will be committed and what will be left out.
///
/// Returns true if a commit was made. On cancel the original .gitignore is restored.
class FirstCommitDialog extends StatefulWidget {
  final GitRepository repo;
  const FirstCommitDialog({super.key, required this.repo});

  static Future<bool> show(BuildContext context, GitRepository repo) async =>
      await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => FirstCommitDialog(repo: repo),
      ) ??
      false;

  @override
  State<FirstCommitDialog> createState() => _FirstCommitDialogState();
}

enum _ListMode { included, ignored, large }

class _FirstCommitDialogState extends State<FirstCommitDialog> {
  late final File _ignoreFile = File(p.join(widget.repo.path, '.gitignore'));
  String? _original; // null = there was no .gitignore
  final _text = TextEditingController();
  final _message = TextEditingController(text: 'Initial commit');
  late final List<IgnoreTemplate> _detected;
  Timer? _debounce;

  List<(String, int)> _included = [];
  List<String> _ignored = [];
  List<(String, int)> _large = []; // fixed after the first scan
  bool _scanning = true;
  bool _committing = false;
  String? _error;
  _ListMode _mode = _ListMode.included;

  @override
  void initState() {
    super.initState();
    _original = _ignoreFile.existsSync() ? _ignoreFile.readAsStringSync() : null;
    _detected = detectTemplates(widget.repo.path);
    _text.text = buildGitignore(_original ?? '', _detected);
    _firstScan();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _firstScan() async {
    await _rescan();
    // Big files are left out by default; the user can opt them back in.
    _large = _included.where((f) => f.$2 >= _largeFileBytes).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    if (_large.isNotEmpty) {
      var t = _text.text;
      for (final f in _large) {
        t = setLargeFileIgnored(t, f.$1, true);
      }
      _text.text = t;
      await _rescan();
      if (mounted) setState(() => _mode = _ListMode.large);
    }
  }

  Future<void> _rescan() async {
    setState(() => _scanning = true);
    try {
      await _ignoreFile.writeAsString(_text.text);
      final r = await widget.repo.previewUntracked();
      if (!mounted) return;
      setState(() {
        _included = r.included;
        _ignored = r.ignored;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), _rescan);
    setState(() {});
  }

  void _setText(String t) {
    _text.text = t;
    _changed();
  }

  Future<void> _restore() async {
    if (_original == null) {
      if (_ignoreFile.existsSync()) await _ignoreFile.delete();
    } else {
      await _ignoreFile.writeAsString(_original!);
    }
  }

  Future<void> _commit() async {
    _debounce?.cancel();
    setState(() {
      _committing = true;
      _error = null;
    });
    try {
      await _ignoreFile.writeAsString(_text.text);
      await widget.repo.commitAll(_message.text.trim().isEmpty ? 'Initial commit' : _message.text.trim());
      if (mounted) Navigator.pop(context, true);
    } on GitException catch (e) {
      if (!mounted) return;
      setState(() {
        _committing = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalSize = _included.fold<int>(0, (s, f) => s + (f.$2 > 0 ? f.$2 : 0));
    final nested = _included.where((f) => f.$2 < 0).toList();
    final fileCount = _included.length - nested.length;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
      title: Row(
        children: [
          const Text('Review first commit'),
          const SizedBox(width: 12),
          if (_scanning) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ),
      content: SizedBox(
        width: 1000,
        height: 600,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Sprig drafted a .gitignore for the project types it found. Toggle types, edit the rules, '
              'and the lists on the right update to show exactly what will be committed.',
              style: TextStyle(color: scheme.outline, fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in ignoreTemplates)
                  FilterChip(
                    label: Text(t.name),
                    avatar: _detected.contains(t) && !t.always ? const Icon(Icons.auto_awesome, size: 14) : null,
                    tooltip: _detected.contains(t) ? (t.always ? 'Recommended for every repository' : 'Detected in this folder') : null,
                    selected: _text.text.contains(t.header),
                    visualDensity: VisualDensity.compact,
                    onSelected: (v) => _setText(toggleBlock(_text.text, t, v)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // .gitignore editor
                  Expanded(
                    flex: 5,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('.gitignore', style: monoStyle.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 6),
                        Expanded(
                          child: TextField(
                            controller: _text,
                            onChanged: (_) => _changed(),
                            maxLines: null,
                            expands: true,
                            textAlignVertical: TextAlignVertical.top,
                            style: monoStyle.copyWith(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  // Preview
                  Expanded(
                    flex: 6,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.check_circle, size: 18, color: const Color(0xFF34C17B)),
                            const SizedBox(width: 6),
                            Text(
                              '$fileCount files · ${formatBytes(totalSize)} will be committed',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<_ListMode>(
                          showSelectedIcon: false,
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                          segments: [
                            ButtonSegment(value: _ListMode.included, label: Text('Committed ($fileCount)')),
                            ButtonSegment(value: _ListMode.ignored, label: Text('Ignored (${_ignored.length})')),
                            ButtonSegment(value: _ListMode.large, label: Text('Large files (${_large.length})')),
                          ],
                          selected: {_mode},
                          onSelectionChanged: (s) => setState(() => _mode = s.first),
                        ),
                        const SizedBox(height: 8),
                        if (nested.isNotEmpty)
                          _warning(
                            context,
                            '${nested.length} nested git repositor${nested.length == 1 ? 'y' : 'ies'} (${nested.map((n) => n.$1).join(', ')}) '
                            'would be added as an embedded repo. Consider ignoring ${nested.length == 1 ? 'it' : 'them'} or using a submodule.',
                          ),
                        Expanded(
                          // Not a Container: its color would hide the ripples of the check boxes.
                          child: Ink(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: _list(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _message,
              decoration: const InputDecoration(labelText: 'Commit message'),
            ),
            if (_error != null) ...[const SizedBox(height: 8), _warning(context, _error!, error: true)],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _committing
              ? null
              : () async {
                  _debounce?.cancel();
                  await _restore();
                  if (context.mounted) Navigator.pop(context, false);
                },
          child: const Text('Skip — no commit'),
        ),
        FilledButton.icon(
          onPressed: _committing || _scanning || fileCount == 0 ? null : _commit,
          icon: _committing
              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.check, size: 18),
          label: Text('Commit $fileCount files'),
        ),
      ],
    );
  }

  Widget _warning(BuildContext context, String msg, {bool error = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: error ? scheme.errorContainer : scheme.tertiaryContainer, borderRadius: BorderRadius.circular(6)),
      child: Text(msg, style: TextStyle(fontSize: 12.5, color: error ? scheme.onErrorContainer : scheme.onTertiaryContainer)),
    );
  }

  Widget _list(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dim = TextStyle(color: scheme.outline, fontSize: 12);
    switch (_mode) {
      case _ListMode.included:
        final files = [..._included]..sort((a, b) => a.$1.compareTo(b.$1));
        if (files.isEmpty) return Center(child: Text(_scanning ? 'Scanning…' : 'Nothing to commit', style: dim));
        return ListView.builder(
          itemCount: files.length,
          itemExtent: 24,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemBuilder: (_, i) {
            final f = files[i];
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(f.$1, overflow: TextOverflow.ellipsis, style: monoStyle.copyWith(fontSize: 12)),
                  ),
                  Text(
                    f.$2 < 0 ? 'nested repo' : formatBytes(f.$2),
                    style: dim.copyWith(color: f.$2 >= 5 * 1024 * 1024 || f.$2 < 0 ? const Color(0xFFF2994A) : null),
                  ),
                ],
              ),
            );
          },
        );
      case _ListMode.ignored:
        if (_ignored.isEmpty) return Center(child: Text('Nothing is ignored', style: dim));
        return ListView.builder(
          itemCount: _ignored.length,
          itemExtent: 24,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemBuilder: (_, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Icon(_ignored[i].endsWith('/') ? Icons.folder_off_outlined : Icons.block, size: 14, color: scheme.outline),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _ignored[i],
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle.copyWith(fontSize: 12, color: scheme.outline),
                  ),
                ),
              ],
            ),
          ),
        );
      case _ListMode.large:
        if (_large.isEmpty) return Center(child: Text('No files over ${formatBytes(_largeFileBytes)}', style: dim));
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
              child: Text(
                'Files over ${formatBytes(_largeFileBytes)} are left out by default — they bloat history forever '
                'and hosts like GitHub reject files over 100 MB. Tick to commit one anyway.',
                style: dim,
              ),
            ),
            for (final f in _large)
              CheckboxListTile(
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: !_text.text.split('\n').contains('/${f.$1.replaceAll(' ', r'\ ')}'),
                onChanged: (commit) => _setText(setLargeFileIgnored(_text.text, f.$1, !(commit ?? false))),
                title: Text(f.$1, overflow: TextOverflow.ellipsis, style: monoStyle.copyWith(fontSize: 12)),
                secondary: Text(formatBytes(f.$2), style: dim.copyWith(color: const Color(0xFFF2994A))),
              ),
          ],
        );
    }
  }
}
