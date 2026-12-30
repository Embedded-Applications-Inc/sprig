import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../git/repository.dart';

/// What the remote editor returns: the new name and URLs, and for a new
/// remote whether to fetch it straight away.
typedef RemoteEdit = ({String name, String url, String? pushUrl, bool fetch});

/// Asks for a remote's name and URLs. Edits [existing] when given, otherwise
/// adds a new remote (named "origin" if the repo has none). Returns null on cancel.
Future<RemoteEdit?> showRemoteEditor(BuildContext context, {RemoteInfo? existing, required List<String> taken, String? hint}) =>
    showDialog<RemoteEdit>(
      context: context,
      builder: (_) => _RemoteEditor(existing: existing, taken: taken, hint: hint),
    );

/// Pasted clone commands and stray whitespace are reduced to the URL itself.
String cleanRemoteUrl(String s) {
  final words = s.trim().split(RegExp(r'\s+'));
  if (words.length > 2 && words[0] == 'git' && words[1] == 'clone') {
    // The first argument that looks like a URL or path, skipping options and their values.
    return words.skip(2).firstWhere((w) => !w.startsWith('-') && (w.contains(':') || w.contains('/')), orElse: () => '');
  }
  return words.first;
}

class _RemoteEditor extends StatefulWidget {
  final RemoteInfo? existing;
  final List<String> taken;
  final String? hint;
  const _RemoteEditor({this.existing, required this.taken, this.hint});

  @override
  State<_RemoteEditor> createState() => _RemoteEditorState();
}

class _RemoteEditorState extends State<_RemoteEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? (widget.taken.contains('origin') ? '' : 'origin'));
  late final _url = TextEditingController(text: widget.existing?.url ?? '');
  late final _push = TextEditingController(text: widget.existing?.pushUrl ?? '');
  late bool _separatePush = widget.existing?.pushUrl != null;
  bool _fetch = true;
  bool _tried = false;

  bool get _adding => widget.existing == null;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _push.dispose();
    super.dispose();
  }

  String? get _nameError {
    final n = _name.text.trim();
    if (n == widget.existing?.name) return null;
    return GitRepository.remoteNameProblem(n, widget.taken.where((t) => t != widget.existing?.name));
  }

  String? get _urlError => cleanRemoteUrl(_url.text).isEmpty ? 'Enter the URL' : null;

  void _save() {
    setState(() => _tried = true);
    if (_nameError != null || _urlError != null) return;
    final url = cleanRemoteUrl(_url.text);
    final push = _separatePush ? cleanRemoteUrl(_push.text) : '';
    Navigator.pop<RemoteEdit>(context, (
      name: _name.text.trim(),
      url: url,
      pushUrl: push.isEmpty || push == url ? null : push,
      fetch: _adding && _fetch,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(_adding ? 'Add remote' : 'Edit remote "${widget.existing!.name}"'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.hint != null) ...[Text(widget.hint!, style: TextStyle(color: scheme.outline)), const SizedBox(height: 12)],
            TextField(
              controller: _name,
              autofocus: !_adding || _name.text.isEmpty,
              decoration: InputDecoration(labelText: 'Name', errorText: _tried ? _nameError : null),
              inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\s'))],
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _url,
              autofocus: _adding && _name.text.isNotEmpty,
              decoration: InputDecoration(
                labelText: _separatePush ? 'Fetch URL' : 'URL',
                hintText: 'git@host:team/repo.git  or  https://host/team/repo.git',
                errorText: _tried ? _urlError : null,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
            if (_separatePush) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _push,
                decoration: const InputDecoration(labelText: 'Push URL', helperText: 'Leave empty to push to the fetch URL'),
                onSubmitted: (_) => _save(),
              ),
            ],
            const SizedBox(height: 4),
            CheckboxListTile(
              value: _separatePush,
              onChanged: (v) => setState(() => _separatePush = v ?? false),
              title: const Text('Push to a different URL'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (_adding)
              CheckboxListTile(
                value: _fetch,
                onChanged: (v) => setState(() => _fetch = v ?? false),
                title: const Text('Fetch it now'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
              ),
            if (!_adding && _name.text.trim() != widget.existing!.name)
              Text(
                'Renaming moves its remote-tracking branches, and branches that track it follow.',
                style: TextStyle(fontSize: 12.5, color: scheme.outline),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: Text(_adding ? 'Add' : 'Save')),
      ],
    );
  }
}

/// Lists the repo's remotes with add / edit / fetch / remove. The callbacks do
/// the work (and any confirmation); [load] is called again after each one.
class RemotesDialog extends StatefulWidget {
  final Future<List<RemoteInfo>> Function() load;
  final Future<void> Function() onAdd;
  final Future<void> Function(RemoteInfo) onEdit;
  final Future<void> Function(RemoteInfo) onFetch;
  final Future<void> Function(RemoteInfo) onRemove;
  const RemotesDialog({super.key, required this.load, required this.onAdd, required this.onEdit, required this.onFetch, required this.onRemove});

  @override
  State<RemotesDialog> createState() => _RemotesDialogState();
}

class _RemotesDialogState extends State<RemotesDialog> {
  List<RemoteInfo>? _remotes;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final r = await widget.load();
    if (mounted) setState(() => _remotes = r);
  }

  Future<void> _do(Future<void> Function() fn) async {
    await fn();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final remotes = _remotes;
    final mono = TextStyle(fontFamily: 'monospace', fontSize: 12.5, color: scheme.onSurfaceVariant);
    return AlertDialog(
      title: const Text('Remotes'),
      content: SizedBox(
        width: 620,
        child: remotes == null
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : remotes.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text('This repository has no remotes yet. Add one to fetch, pull and push.', style: TextStyle(color: scheme.outline)),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final r in remotes)
                      ListTile(
                        contentPadding: const EdgeInsets.only(left: 4),
                        leading: const Icon(Icons.dns_outlined),
                        title: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(r.url.isEmpty ? '(no URL)' : r.url, style: mono),
                            if (r.pushUrl != null) SelectableText('push → ${r.pushUrl}', style: mono),
                          ],
                        ),
                        onTap: () => _do(() => widget.onEdit(r)),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Fetch ${r.name}',
                              icon: const Icon(Icons.sync, size: 20),
                              onPressed: () => _do(() => widget.onFetch(r)),
                            ),
                            IconButton(
                              tooltip: 'Edit',
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: () => _do(() => widget.onEdit(r)),
                            ),
                            IconButton(
                              tooltip: 'Remove',
                              icon: Icon(Icons.delete_outline, size: 20, color: scheme.error),
                              onPressed: () => _do(() => widget.onRemove(r)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton.icon(onPressed: () => _do(widget.onAdd), icon: const Icon(Icons.add), label: const Text('Add remote')),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}
