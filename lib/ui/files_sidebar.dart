import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../files/file_browser.dart';
import '../files/file_tree.dart';
import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'dialogs.dart';
import 'menus.dart';
import 'theme.dart';

/// The left panel while the files are shown: the folders and files of the checked-out branch.
class FilesSidebar extends StatefulWidget {
  final RepoController c;
  final FocusNode filterFocus;
  const FilesSidebar({super.key, required this.c, required this.filterFocus});

  @override
  State<FilesSidebar> createState() => _FilesSidebarState();
}

class _FilesSidebarState extends State<FilesSidebar> {
  static const _indent = 14.0;

  late final _filter = TextEditingController(text: _browser.filter);

  RepoController get c => widget.c;
  FileBrowser get _browser => c.browser;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: _browser, builder: _build);

  Widget _build(BuildContext context, Widget? _) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _browser.rows;
    // Git reports a repository inside this one with a slash at the end.
    final changes = {for (final f in c.workingChanges) f.path.endsWith('/') ? f.path.substring(0, f.path.length - 1) : f.path: f.kind};
    final note = _browser.error ?? (_browser.filter.isEmpty ? 'No files' : 'No files match');
    return Container(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: TextField(
              key: const ValueKey('file filter'),
              controller: _filter,
              focusNode: widget.filterFocus,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.filter_list, size: 18),
                hintText: 'Filter files  (Ctrl+F)',
                prefixIconConstraints: const BoxConstraints(minWidth: 34),
                // Keeps the box as high as it is without the button, so that the tree below it stays put.
                suffixIconConstraints: const BoxConstraints(maxHeight: 32),
                suffixIcon: _browser.filter.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () {
                          _filter.clear();
                          _browser.setFilter('');
                        },
                      ),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: _browser.setFilter,
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_browser.loading ? '' : note, style: TextStyle(color: scheme.outline)),
                  )
                : LayoutBuilder(
                    builder: (context, box) => ListView.builder(
                      padding: const EdgeInsets.only(bottom: 12),
                      itemCount: rows.length,
                      itemExtent: 26,
                      // In a narrow panel deep folders stop moving right, to leave room for the names.
                      itemBuilder: (context, i) => _row(rows[i], changes[rows[i].path], math.min(rows[i].depth * _indent, box.maxWidth * 0.4)),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(FileRow row, ChangeKind? change, double indent) {
    final scheme = Theme.of(context).colorScheme;
    final filtering = _browser.filter.trim().isNotEmpty;
    final style = !row.isFolder && change != null ? changeStyle(change) : null;
    return Tooltip(
      message: style == null ? row.path : '${row.path}\n${style.label}',
      waitDuration: const Duration(milliseconds: 900),
      child: Material(
        color: !row.isFolder && row.path == _browser.selected ? scheme.primaryContainer.withValues(alpha: 0.5) : Colors.transparent,
        child: InkWell(
          // Every folder is open while filtering.
          onTap: !row.isFolder ? () => _browser.select(row.path) : (filtering ? null : () => _browser.toggleFolder(row.path)),
          onSecondaryTapUp: row.isFolder
              ? null
              : (d) {
                  _browser.select(row.path);
                  showActionMenu(context, d.globalPosition, workingFileMenu(RepoActions(context, c), c, row.path));
                },
          child: Row(
            children: [
              SizedBox(width: 8 + indent),
              SizedBox(
                width: 18,
                child: row.isFolder ? Icon(row.isOpen ? Icons.expand_more : Icons.chevron_right, size: 16, color: scheme.outline) : null,
              ),
              Icon(
                !row.isFolder ? Icons.insert_drive_file_outlined : (row.isOpen ? Icons.folder_open_outlined : Icons.folder_outlined),
                size: 15,
                color: row.isFolder ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(row.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              ),
              if (style != null) StatusBadge(style),
              const SizedBox(width: 10),
            ],
          ),
        ),
      ),
    );
  }
}
