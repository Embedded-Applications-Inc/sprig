import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'commit_list.dart';
import 'dialogs.dart';
import 'diff_view.dart';
import 'menus.dart';
import 'theme.dart';

/// Left side of the bottom area: commit metadata and the changed-files list.
class DetailsPanel extends StatelessWidget {
  final RepoController c;
  const DetailsPanel({super.key, required this.c});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actions = RepoActions(context, c);
    final commit = c.selectedCommit;
    final isWT = c.selectedId == workTreeId;
    if (commit == null && !isWT) {
      return Center(
        child: Text('Select a commit', style: TextStyle(color: scheme.outline)),
      );
    }

    final totalA = c.files.fold<int>(0, (s, f) => s + (f.added ?? 0));
    final totalD = c.files.fold<int>(0, (s, f) => s + (f.deleted ?? 0));

    return LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Cap the header so the file list always keeps some room.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: (box.maxHeight * 0.55).clamp(0, 260)),
            child: commit != null
                ? _CommitHeader(c: c, commit: commit, actions: actions)
                : SingleChildScrollView(
                    child: _WorkTreeHeader(c: c, actions: actions),
                  ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
            child: Row(
              children: [
                Text(
                  '${c.files.length} file${c.files.length == 1 ? '' : 's'} changed',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                ),
                const SizedBox(width: 8),
                Text(
                  '+$totalA',
                  style: const TextStyle(color: Color(0xFF34C17B), fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 6),
                Text(
                  '−$totalD',
                  style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                if (c.filesLoading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: c.files.length,
              itemExtent: 28,
              itemBuilder: (context, i) {
                final f = c.files[i];
                final sel = c.selectedFile?.path == f.path;
                return Material(
                  color: sel ? scheme.primaryContainer.withValues(alpha: 0.6) : Colors.transparent,
                  child: InkWell(
                    onTap: () => c.selectFile(f),
                    onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, [
                      MenuAction(
                        'Copy path',
                        icon: Icons.content_copy,
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: f.path));
                          c.onMessage?.call('Copied path');
                        },
                      ),
                      if (isWT) ...[
                        const MenuAction.divider(),
                        MenuAction('Discard changes…', icon: Icons.undo, danger: true, onTap: () => actions.discard([f])),
                      ],
                    ]),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          StatusBadge(changeStyle(f.kind)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Tooltip(
                              message: f.oldPath != null ? '${f.oldPath} → ${f.path}' : f.path,
                              waitDuration: const Duration(milliseconds: 800),
                              child: FileNameText(f),
                            ),
                          ),
                          DiffStat(added: f.added, deleted: f.deleted),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _CommitHeader extends StatelessWidget {
  final RepoController c;
  final Commit commit;
  final RepoActions actions;
  const _CommitHeader({required this.c, required this.commit, required this.actions});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final refs = c.refsByHash[commit.hash] ?? const [];
    final showCommitter = commit.committerName != commit.authorName || commit.commitDate.difference(commit.authorDate).inMinutes.abs() > 1;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 260),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: SelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Avatar(name: commit.authorName, email: commit.authorEmail, size: 34),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(commit.authorName, style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(
                          '${commit.authorEmail} · ${absoluteTime(commit.authorDate)} (${relativeTime(commit.authorDate)})',
                          style: TextStyle(fontSize: 12, color: scheme.outline),
                        ),
                        if (showCommitter)
                          Text(
                            'committed by ${commit.committerName} · ${absoluteTime(commit.commitDate)}',
                            style: TextStyle(fontSize: 12, color: scheme.outline),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (refs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(
                    runSpacing: 4,
                    children: [for (final r in refs) RefBadge(ref: r, onMenu: (p) => showActionMenu(context, p, refMenu(actions, c, r)))],
                  ),
                ),
              Text(commit.subject, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              if (commit.body.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(commit.body, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _HashChip(
                    label: commit.hash.substring(0, 10),
                    tooltip: 'Copy ${commit.hash}',
                    onTap: () => actions.copyHash(commit),
                    icon: Icons.content_copy,
                  ),
                  if (commit.parents.isNotEmpty) Text(commit.isMerge ? 'parents' : 'parent', style: TextStyle(fontSize: 12, color: scheme.outline)),
                  for (final p in commit.parents)
                    _HashChip(label: p.substring(0, 7), tooltip: 'Go to parent $p', onTap: () => c.jumpTo(p), icon: Icons.arrow_downward),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HashChip extends StatelessWidget {
  final String label;
  final String tooltip;
  final VoidCallback onTap;
  final IconData icon;
  const _HashChip({required this.label, required this.tooltip, required this.onTap, required this.icon});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(5)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: monoStyle.copyWith(fontSize: 12)),
              const SizedBox(width: 4),
              Icon(icon, size: 12, color: scheme.outline),
            ],
          ),
        ),
      ),
    );
  }
}

class _WorkTreeHeader extends StatelessWidget {
  final RepoController c;
  final RepoActions actions;
  const _WorkTreeHeader({required this.c, required this.actions});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.edit_note, color: scheme.primary),
              const SizedBox(width: 8),
              const Text('Uncommitted changes', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 4),
          Text('on ${c.state.currentBranch ?? 'detached HEAD'}', style: TextStyle(color: scheme.outline, fontSize: 12.5)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(onPressed: actions.commit, icon: const Icon(Icons.check, size: 18), label: const Text('Commit…')),
              OutlinedButton.icon(onPressed: actions.stash, icon: const Icon(Icons.inventory_2_outlined, size: 18), label: const Text('Stash')),
              TextButton.icon(
                onPressed: () => actions.discard(c.workingChanges),
                icon: Icon(Icons.delete_sweep_outlined, size: 18, color: scheme.error),
                label: Text('Discard all', style: TextStyle(color: scheme.error)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Right side of the bottom area: the diff for the selected file.
class DiffPane extends StatefulWidget {
  final RepoController c;
  const DiffPane({super.key, required this.c});

  @override
  State<DiffPane> createState() => _DiffPaneState();
}

class _DiffPaneState extends State<DiffPane> {
  bool _sideBySide = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final scheme = Theme.of(context).colorScheme;
    final f = c.selectedFile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 38,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                if (f != null) ...[
                  StatusBadge(changeStyle(f.kind)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      f.oldPath != null ? '${f.oldPath}  →  ${f.path}' : f.path,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (c.diffLoading)
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                SegmentedButton<bool>(
                  style: const ButtonStyle(visualDensity: VisualDensity(horizontal: -3, vertical: -3)),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, icon: Icon(Icons.view_agenda_outlined, size: 16), tooltip: 'Unified'),
                    ButtonSegment(value: true, icon: Icon(Icons.vertical_split_outlined, size: 16), tooltip: 'Side by side'),
                  ],
                  selected: {_sideBySide},
                  onSelectionChanged: (s) => setState(() => _sideBySide = s.first),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: c.wholeFile ? 'Show changes only' : 'Show whole file',
                  isSelected: c.wholeFile,
                  icon: const Icon(Icons.unfold_more, size: 18),
                  selectedIcon: const Icon(Icons.unfold_less, size: 18),
                  onPressed: f == null ? null : c.toggleWholeFile,
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        Expanded(
          child: f == null
              ? Center(
                  child: Text(c.filesLoading ? '' : 'No file selected', style: TextStyle(color: scheme.outline)),
                )
              : c.diff.isBinary
              ? Center(
                  child: Text('Binary file — no text diff', style: TextStyle(color: scheme.outline)),
                )
              : DiffView(diff: c.diff, sideBySide: _sideBySide),
        ),
      ],
    );
  }
}
