import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../tickets/models.dart';
import 'theme.dart';

/// Asks for a new ticket's fields, or edits [existing]. Returns the ticket to
/// save (a new one has no id yet), or null on cancel.
///
/// [types] are the types the tracker offers. With [me] (the user as the
/// tracker knows them) the assignee is a "assign to me" choice; without it,
/// any name can be typed and [defaultAssignee] is filled in for a new ticket.
Future<Ticket?> showTicketEditor(
  BuildContext context, {
  Ticket? existing,
  List<String> types = Ticket.types,
  String defaultAssignee = '',
  ({String id, String name})? me,
}) => showDialog<Ticket>(
  context: context,
  builder: (_) => _TicketEditor(existing: existing, types: types, defaultAssignee: defaultAssignee, me: me),
);

class _TicketEditor extends StatefulWidget {
  final Ticket? existing;
  final List<String> types;
  final String defaultAssignee;
  final ({String id, String name})? me;
  const _TicketEditor({this.existing, required this.types, required this.defaultAssignee, this.me});

  @override
  State<_TicketEditor> createState() => _TicketEditorState();
}

class _TicketEditorState extends State<_TicketEditor> {
  late final _title = TextEditingController(text: widget.existing?.title ?? '');
  late final _assignee = TextEditingController(text: widget.existing?.assignee ?? widget.defaultAssignee);
  late final _labels = TextEditingController(text: widget.existing?.labels.join(', ') ?? '');
  late final _body = TextEditingController(text: widget.existing?.body ?? '');
  late String _type =
      widget.existing?.type ??
      widget.types.firstWhere((t) => t.toLowerCase() == 'task', orElse: () => widget.types.isEmpty ? Ticket.types.first : widget.types.first);

  /// With [_TicketEditor.me]: whether the ticket is (to be) assigned to the user.
  late bool _mine = widget.existing == null || (widget.me != null && widget.existing!.assigneeId == widget.me!.id);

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
    final me = widget.me;
    // With a tracker: me, or whoever had it, or (taken off me) nobody.
    final keepOther = me != null && e != null && e.assigneeId.isNotEmpty && e.assigneeId != me.id;
    final assignee = me == null ? _assignee.text.trim() : (_mine ? me.name : (keepOther ? e.assignee : ''));
    final assigneeId = me == null ? '' : (_mine ? me.id : (keepOther ? e.assigneeId : ''));
    Navigator.pop(
      context,
      e != null
          ? e.copyWith(title: _title.text.trim(), type: _type, assignee: assignee, assigneeId: assigneeId, labels: labels, body: _body.text.trim())
          : Ticket(
              id: '',
              title: _title.text.trim(),
              type: _type,
              assignee: assignee,
              assigneeId: assigneeId,
              labels: labels,
              created: DateTime.now(),
              body: _body.text.trim(),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final e = widget.existing;
    final me = widget.me;
    // A type the tracker no longer offers, or one typed into a local file by hand, stays selectable.
    final types = [...widget.types, if (!widget.types.contains(_type)) _type];
    final bodyLocked = e != null && !e.bodyEditable;
    final other = me != null && e != null && e.assigneeId.isNotEmpty && e.assigneeId != me.id ? e.assignee : null;

    final typePicker = types.length <= 4
        ? SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [for (final t in types) ButtonSegment(value: t, label: Text(t[0].toUpperCase() + t.substring(1)))],
            selected: {_type},
            onSelectionChanged: (s) => setState(() => _type = s.first),
          )
        : SizedBox(
            width: 220,
            child: DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: 'Type'),
              items: [for (final t in types) DropdownMenuItem(value: t, child: Text(t))],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
          );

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
                  typePicker,
                  const SizedBox(width: 12),
                  Expanded(
                    child: me == null
                        ? TextField(
                            controller: _assignee,
                            decoration: const InputDecoration(labelText: 'Assignee'),
                          )
                        : CheckboxListTile(
                            value: _mine,
                            onChanged: (v) => setState(() => _mine = v ?? false),
                            title: Text('Assign to me${me.name.isEmpty ? '' : ' (${me.name})'}'),
                            subtitle: other != null && !_mine ? Text('Stays with $other') : null,
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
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
                enabled: !bodyLocked,
                minLines: 9,
                maxLines: 16,
                decoration: const InputDecoration(labelText: 'Description (Markdown)', alignLabelWithHint: true),
                style: monoStyle.copyWith(fontSize: 13, color: bodyLocked ? scheme.outline : null),
              ),
              if (bodyLocked)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'This description has formatting Sprig can\'t keep (a table, an image, a mention…), so it can only be edited in the tracker.',
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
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
