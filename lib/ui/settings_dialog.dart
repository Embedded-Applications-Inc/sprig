import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Default for the sidebar row limit edited by [showSettingsDialog].
const defaultSidebarMaxRows = 15;

/// Shows the app settings.
///
/// Returns the new sidebar row limit (rows per section before it scrolls;
/// 0 = no limit), or null if the dialog was cancelled.
Future<int?> showSettingsDialog(BuildContext context, {required int sidebarMaxRows}) => showDialog<int>(
  context: context,
  builder: (_) => _SettingsDialog(sidebarMaxRows: sidebarMaxRows),
);

class _SettingsDialog extends StatefulWidget {
  final int sidebarMaxRows;
  const _SettingsDialog({required this.sidebarMaxRows});

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final _rows = TextEditingController(text: '${widget.sidebarMaxRows}');

  @override
  void dispose() {
    _rows.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, int.tryParse(_rows.text) ?? defaultSidebarMaxRows);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Settings'),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: _rows,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
          decoration: const InputDecoration(labelText: 'Sidebar rows per section before scrolling', helperText: '0 shows every row'),
          onSubmitted: (_) => _save(),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
