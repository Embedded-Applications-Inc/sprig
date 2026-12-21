import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tickets/models.dart';
import 'theme.dart';

/// Asks for a new ticket's fields, or edits [existing]. Returns the ticket to
/// save (a new one has no id yet), or null on cancel.
Future<Ticket?> showTicketEditor(BuildContext context, {Ticket? existing, String defaultAssignee = ''}) => showDialog<Ticket>(
  context: context,
  builder: (_) => _TicketEditor(existing: existing, defaultAssignee: defaultAssignee),
);

class _TicketEditor extends StatefulWidget {
  final Ticket? existing;
  final String defaultAssignee;
  const _TicketEditor({this.existing, required this.defaultAssignee});

  @override
  State<_TicketEditor> createState() => _TicketEditorState();
}

class _TicketEditorState extends State<_TicketEditor> {
  late final _title = TextEditingController(text: widget.existing?.title ?? '');
  late final _assignee = TextEditingController(text: widget.existing?.assignee ?? widget.defaultAssignee);
  late final _labels = TextEditingController(text: widget.existing?.labels.join(', ') ?? '');
  late final _body = TextEditingController(text: widget.existing?.body ?? '');
  late String _type = widget.existing?.type ?? Ticket.types.first;

  @override
  void dispose() {
    _title.dispose();
    _assignee.dispose();
    _labels.dispose();
    _body.dispose();
    super.dispose();
  }

  bool get _valid => _title.text.trim().isNotEmpty;

  void _submit() {
    if (!_valid) return;
    final labels = [
      for (final l in _labels.text.split(','))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    final e = widget.existing;
    Navigator.pop(
      context,
      e != null
          ? e.copyWith(title: _title.text.trim(), type: _type, assignee: _assignee.text.trim(), labels: labels, body: _body.text.trim())
          : Ticket(
              id: '',
              title: _title.text.trim(),
              type: _type,
              assignee: _assignee.text.trim(),
              labels: labels,
              created: DateTime.now(),
              body: _body.text.trim(),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.existing;
    // A type typed into the file by hand is offered next to the usual three.
    final types = [...Ticket.types, if (!Ticket.types.contains(_type)) _type];
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.enter, control: true): _submit},
      child: AlertDialog(
        title: Text(e == null ? 'New ticket' : 'Edit ${e.id}'),
        content: SizedBox(
          width: 640,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _title,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [for (final t in types) ButtonSegment(value: t, label: Text(t[0].toUpperCase() + t.substring(1)))],
                    selected: {_type},
                    onSelectionChanged: (s) => setState(() => _type = s.first),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _assignee,
                      decoration: const InputDecoration(labelText: 'Assignee'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _labels,
                decoration: const InputDecoration(labelText: 'Labels (comma-separated)'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _body,
                minLines: 9,
                maxLines: 16,
                decoration: const InputDecoration(labelText: 'Description (Markdown)', alignLabelWithHint: true),
                style: monoStyle.copyWith(fontSize: 13),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _valid ? _submit : null, child: Text(e == null ? 'Create' : 'Save')),
        ],
      ),
    );
  }
}
