import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'commit_list.dart';
import 'dialogs.dart';
import 'diff_view.dart';
import 'menus.dart';
import 'theme.dart';
import 'ticket_chip.dart';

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
            child: c.comparing
                ? SingleChildScrollView(child: _CompareHeader(c: c))
                : commit != null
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
                    onDoubleTap: () {
                      final (thisRev, _) = fileRevisions(c);
                      if (f.kind == ChangeKind.deleted) return;
                      thisRev == null ? actions.openWorkingFile(f.path) : actions.openRevision(thisRev, f.path);
                    },
                    onSecondaryTapUp: (d) {
                      c.selectFile(f);
                      showActionMenu(context, d.globalPosition, fileMenu(actions, c, f));
                    },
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
                    children: [
                      for (final r in refs)
                        RefBadge(ref: r, syncedWith: syncedRemote(r, refs)?.name, onMenu: (p) => showActionMenu(context, p, refMenu(actions, c, r))),
                    ],
                  ),
                ),
              Text.rich(ticketSpans(c, commit.subject), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              if (commit.body.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text.rich(ticketSpans(c, commit.body), style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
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
    final conflicts = c.workingChanges.where((f) => f.kind == ChangeKind.conflicted).toList();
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
          if (conflicts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(6)),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 18, color: scheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${conflicts.length} conflicted file${conflicts.length == 1 ? '' : 's'} — right-click a file (or use the buttons above the diff) to resolve.',
                      style: TextStyle(fontSize: 12.5, color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (c.state.operation != null && c.state.operation != 'MERGING')
                FilledButton.icon(
                  onPressed: conflicts.isEmpty ? actions.continueOperation : null,
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: Text('Continue ${c.state.operation!.toLowerCase()}'),
                ),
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

/// Right side of the bottom area: the diff for the selected file. In full view ([RepoController.diffFull]) it fills
/// the page and has buttons to step through the changed files.
class DiffPane extends StatelessWidget {
  final RepoController c;
  const DiffPane({super.key, required this.c});

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: c.diffSettings, builder: _build);

  Widget _build(BuildContext context, Widget? _) {
    final settings = c.diffSettings;
    final full = c.diffFull;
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
                if (full) ...[
                  IconButton(
                    tooltip: 'Previous file (Alt+↑)',
                    icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                    onPressed: c.canStepFile(-1) ? () => c.stepFile(-1) : null,
                  ),
                  IconButton(
                    tooltip: 'Next file (Alt+↓)',
                    icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                    onPressed: c.canStepFile(1) ? () => c.stepFile(1) : null,
                  ),
                  if (f != null) Text('${c.selectedFileIndex + 1} of ${c.files.length}', style: TextStyle(fontSize: 12.5, color: scheme.outline)),
                  const SizedBox(width: 12),
                ],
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
                  selected: {settings.sideBySide},
                  onSelectionChanged: (s) => settings.sideBySide = s.first,
                ),
                const SizedBox(width: 6),
                if (f != null)
                  Builder(
                    builder: (bctx) => IconButton(
                      tooltip: 'File actions: history, blame, open…',
                      icon: const Icon(Icons.more_vert, size: 18),
                      onPressed: () {
                        final box = bctx.findRenderObject() as RenderBox;
                        showActionMenu(context, box.localToGlobal(box.size.bottomLeft(Offset.zero)), fileMenu(RepoActions(context, c), c, f));
                      },
                    ),
                  ),
                IconButton(
                  tooltip: settings.syntax ? 'Turn syntax colors off' : 'Turn syntax colors on',
                  isSelected: settings.syntax,
                  icon: const Icon(Icons.palette_outlined, size: 18),
                  selectedIcon: const Icon(Icons.palette, size: 18),
                  onPressed: () => settings.syntax = !settings.syntax,
                ),
                IconButton(
                  tooltip: c.wholeFile ? 'Show changes only' : 'Show whole file',
                  isSelected: c.wholeFile,
                  icon: const Icon(Icons.unfold_more, size: 18),
                  selectedIcon: const Icon(Icons.unfold_less, size: 18),
                  onPressed: f == null ? null : c.toggleWholeFile,
                ),
                IconButton(
                  tooltip: full ? 'Back to the log (Esc)' : 'Full view: use the whole page, and step through the changed files',
                  icon: Icon(full ? Icons.close_fullscreen : Icons.open_in_full, size: 17),
                  onPressed: full || f != null ? () => c.setDiffFull(!full) : null,
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        if (f != null && f.kind == ChangeKind.conflicted && c.selectedId == workTreeId && !c.comparing) _ConflictBar(c: c, file: f),
        Expanded(
          child: f == null
              ? Center(
                  child: Text(c.filesLoading ? '' : 'No file selected', style: TextStyle(color: scheme.outline)),
                )
              : c.diff.isBinary
              ? Center(
                  child: Text('Binary file — no text diff', style: TextStyle(color: scheme.outline)),
                )
              : DiffView(
                  diff: c.diff,
                  syntax: settings.syntax ? c.syntax : null,
                  sideBySide: settings.sideBySide,
                  showMarks: c.wholeFile,
                  split: settings.split,
                  onSplit: (v, {required done}) => settings.setSplit(v, save: done),
                ),
        ),
      ],
    );
  }
}

/// Resolve buttons shown above the diff of a conflicted file.
class _ConflictBar extends StatelessWidget {
  final RepoController c;
  final FileChange file;
  const _ConflictBar({required this.c, required this.file});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final a = RepoActions(context, c);
    return Container(
      color: scheme.errorContainer.withValues(alpha: 0.8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Conflict',
            style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onErrorContainer),
          ),
          FilledButton.icon(onPressed: () => a.mergeTool(file), icon: const Icon(Icons.merge_type, size: 16), label: const Text('Merge tool')),
          OutlinedButton(onPressed: () => a.resolveWith(file, ours: true), child: const Text('Use mine')),
          OutlinedButton(onPressed: () => a.resolveWith(file, ours: false), child: const Text('Use theirs')),
          OutlinedButton(onPressed: () => a.openWorkingFile(file.path), child: const Text('Edit file')),
          TextButton.icon(onPressed: () => a.markResolved([file]), icon: const Icon(Icons.check, size: 16), label: const Text('Mark resolved')),
        ],
      ),
    );
  }
}

/// Header while two revisions are being compared.
class _CompareHeader extends StatelessWidget {
  final RepoController c;
  const _CompareHeader({required this.c});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (from, to) = c.compareRange;
    Widget side(String label, String? id) {
      final commit = id == null ? null : c.commits.where((x) => x.hash == id).firstOrNull;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 42,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: scheme.outline, fontWeight: FontWeight.w600),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(4)),
            child: Text(id == null ? 'working tree' : id.substring(0, 7), style: monoStyle.copyWith(fontSize: 12)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              commit == null
                  ? (id == null ? 'Uncommitted changes on disk' : '')
                  : '${commit.subject}\n${commit.authorName} · ${relativeTime(commit.authorDate)}',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.compare_arrows, color: scheme.tertiary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Comparing revisions',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: () => c.setCompare(null), child: const Text('Done')),
            ],
          ),
          const SizedBox(height: 8),
          side('from', from),
          const SizedBox(height: 6),
          side('to', to),
        ],
      ),
    );
  }
}
