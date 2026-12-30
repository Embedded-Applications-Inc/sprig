import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'markdown_view.dart';
import 'theme.dart';

/// Shows the message of an annotated tag, which holds the release notes of a release made in Sprig.
/// The arrows step through the repository's other annotated tags in version order.
class TagNotesDialog extends StatefulWidget {
  final RepoController c;
  final GitRef tag;
  const TagNotesDialog({super.key, required this.c, required this.tag});

  static Future<void> show(BuildContext context, RepoController c, GitRef tag) => showDialog(
    context: context,
    builder: (_) => TagNotesDialog(c: c, tag: tag),
  );

  @override
  State<TagNotesDialog> createState() => _TagNotesDialogState();
}

class _TagNotesDialogState extends State<TagNotesDialog> {
  /// Oldest version first, as the controller keeps them.
  late final List<GitRef> _tags = widget.c.refs.where((r) => r.annotated).toList();
  late GitRef _tag = widget.tag;
  late Future<TagNotes> _notes = widget.c.repo.tagNotes(_tag.name);

  void _open(GitRef tag) => setState(() {
    _tag = tag;
    _notes = widget.c.repo.tagNotes(tag.name);
  });

  void _copy(TagNotes notes) {
    Clipboard.setData(ClipboardData(text: notes.text));
    widget.c.onMessage?.call('Copied the notes of ${_tag.name}');
  }

  Widget _step(IconData icon, String label, GitRef? to) => IconButton(
    icon: Icon(icon),
    tooltip: to == null ? 'No ${label.toLowerCase()} release notes' : '$label: ${to.name}',
    onPressed: to == null ? null : () => _open(to),
  );

  Widget _body(ColorScheme scheme, AsyncSnapshot<TagNotes> snap) {
    if (snap.connectionState != ConnectionState.done) return const SizedBox.shrink();
    if (snap.hasError) return SelectableText('${snap.error}', style: TextStyle(color: scheme.error));
    final notes = snap.data!;
    final by = [
      if (notes.date != null) '${absoluteTime(notes.date!)} (${relativeTime(notes.date!)})',
      if (notes.tagger.isNotEmpty) notes.tagger,
    ].join(' · ');
    return SelectionArea(
      child: SingleChildScrollView(
        // A new tag starts at the top.
        key: ValueKey(_tag.fullName),
        padding: const EdgeInsets.only(right: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (by.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(by, style: TextStyle(fontSize: 12.5, color: scheme.outline)),
              ),
            if (notes.text.isEmpty) Text('This tag has an empty message.', style: TextStyle(color: scheme.outline)) else MarkdownText(notes.text),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final at = _tags.indexWhere((r) => r.fullName == _tag.fullName);
    return FutureBuilder<TagNotes>(
      future: _notes,
      builder: (context, snap) {
        final notes = snap.connectionState == ConnectionState.done ? snap.data : null;
        return AlertDialog(
          titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
          title: Row(
            children: [
              const Icon(Icons.sell_outlined),
              const SizedBox(width: 10),
              Expanded(child: Text(_tag.name, overflow: TextOverflow.ellipsis)),
              _step(Icons.chevron_left, 'Older', at > 0 ? _tags[at - 1] : null),
              _step(Icons.chevron_right, 'Newer', at >= 0 && at < _tags.length - 1 ? _tags[at + 1] : null),
            ],
          ),
          content: SizedBox(width: 720, height: 520, child: _body(scheme, snap)),
          actions: [
            TextButton.icon(
              onPressed: notes == null || notes.text.isEmpty ? null : () => _copy(notes),
              icon: const Icon(Icons.content_copy, size: 18),
              label: const Text('Copy'),
            ),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          ],
        );
      },
    );
  }
}
