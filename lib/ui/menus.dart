import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';

class MenuAction {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool danger;
  final bool divider;

  /// Dimmed text after the label, e.g. a repository's path.
  final String? detail;

  /// Overrides the icon's color, e.g. a collection's own color.
  final Color? iconColor;
  const MenuAction(this.label, {this.icon, this.onTap, this.danger = false, this.detail, this.iconColor}) : divider = false;
  const MenuAction.divider() : label = '', icon = null, onTap = null, danger = false, detail = null, iconColor = null, divider = true;
}

Future<void> showActionMenu(BuildContext context, Offset position, List<MenuAction> items) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final scheme = Theme.of(context).colorScheme;
  final selected = await showMenu<int>(
    context: context,
    position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
    // Menus are 280 px wide at most by default; leave room for details such as paths (cut short with …).
    constraints: items.any((it) => it.detail != null) ? const BoxConstraints(minWidth: 112, maxWidth: 620) : null,
    items: [
      for (var i = 0; i < items.length; i++)
        if (items[i].divider)
          const PopupMenuDivider(height: 8)
        else
          PopupMenuItem<int>(
            value: i,
            height: 34,
            enabled: items[i].onTap != null,
            child: Row(
              children: [
                Icon(
                  items[i].icon ?? Icons.circle_outlined,
                  size: 17,
                  color: items[i].iconColor ?? (items[i].danger ? scheme.error : scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 10),
                // Without a detail, a long label (e.g. a collection's name) is cut short with ….
                if (items[i].detail == null)
                  Flexible(
                    child: Text(
                      items[i].label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: items[i].danger ? scheme.error : null, fontSize: 13.5),
                    ),
                  )
                else
                  Text(items[i].label, style: TextStyle(color: items[i].danger ? scheme.error : null, fontSize: 13.5)),
                if (items[i].detail != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      items[i].detail!,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.outline, fontSize: 12),
                    ),
                  ),
                ],
              ],
            ),
          ),
    ],
  );
  if (selected != null) items[selected].onTap?.call();
}

/// [previous] is what was selected before this right-click, offered as a compare target.
List<MenuAction> commitMenu(RepoActions a, RepoController c, Commit commit, {String? previous}) {
  final isHead = commit.hash == c.state.headHash;
  final cur = c.state.currentBranch;
  final label = (c.refsByHash[commit.hash]?.firstOrNull?.name) ?? commit.shortHash;
  return [
    if (previous != null && previous != commit.hash)
      MenuAction(
        'Compare with ${previous == workTreeId ? 'working tree' : previous.substring(0, 7)}',
        icon: Icons.compare_arrows,
        onTap: () => c.setCompare(previous),
      ),
    MenuAction('Compare with working tree', icon: Icons.difference_outlined, onTap: () => c.compareWithWorkTree(commit.hash)),
    if (!isHead && c.state.headHash.isNotEmpty)
      MenuAction('Compare with HEAD', icon: Icons.compare_arrows, onTap: () => c.setCompare(c.state.headHash)),
    const MenuAction.divider(),
    if (isHead) MenuAction('Amend commit…', icon: Icons.edit_outlined, onTap: () => a.commit(amend: true)),
    MenuAction('Checkout', icon: Icons.login, onTap: isHead && cur != null ? null : () => a.checkoutCommit(commit)),
    MenuAction('Create branch here…', icon: Icons.call_split, onTap: () => a.createBranch(commit.hash, label)),
    MenuAction('Create tag here…', icon: Icons.sell_outlined, onTap: () => a.createTag(commit.hash, label)),
    const MenuAction.divider(),
    MenuAction('Merge into ${cur ?? 'HEAD'}', icon: Icons.merge, onTap: isHead ? null : () => a.merge(label)),
    MenuAction('Rebase ${cur ?? 'HEAD'} onto this', icon: Icons.low_priority, onTap: isHead || cur == null ? null : () => a.rebase(commit.hash)),
    MenuAction('Cherry-pick', icon: Icons.content_paste_go, onTap: isHead ? null : () => a.cherryPick(commit)),
    MenuAction('Revert commit', icon: Icons.undo, onTap: () => a.revert(commit)),
    MenuAction('Reset ${cur ?? 'HEAD'} to here…', icon: Icons.restore, danger: true, onTap: isHead ? null : () => a.reset(commit)),
    const MenuAction.divider(),
    MenuAction('Copy hash', icon: Icons.tag, onTap: () => a.copyHash(commit)),
    MenuAction('Copy message', icon: Icons.notes, onTap: () => a.copyMessage(commit)),
  ];
}

/// The two ways to force-push the current branch, the safer one first.
List<MenuAction> forcePushMenu(RepoActions a, {bool enabled = true}) => [
  MenuAction(
    'Force push with lease…',
    icon: Icons.upload,
    danger: true,
    onTap: enabled ? () => a.push(force: PushForce.withLease) : null,
  ),
  MenuAction(
    'Force push…',
    icon: Icons.upload,
    danger: true,
    onTap: enabled ? () => a.push(force: PushForce.always) : null,
  ),
];

List<MenuAction> refMenu(RepoActions a, RepoController c, GitRef r) {
  final cur = c.state.currentBranch;
  final isCur = r.isCurrent;
  // A branch named after a ticket, e.g. feature/T-12-fix, leads to it.
  final tickets = [
    for (final t in c.ticketsIn(r.name)) MenuAction('Open ticket ${t.id}', icon: Icons.task_alt, detail: t.title, onTap: () => c.openTicket(t.id)),
    if (c.ticketsIn(r.name).isNotEmpty) const MenuAction.divider(),
  ];
  switch (r.kind) {
    case RefKind.localBranch:
      return [
        ...tickets,
        MenuAction('Checkout', icon: Icons.login, onTap: isCur ? null : () => a.checkoutRef(r)),
        MenuAction('Merge into ${cur ?? 'HEAD'}', icon: Icons.merge, onTap: isCur ? null : () => a.merge(r.name)),
        MenuAction('Rebase ${cur ?? 'HEAD'} onto ${r.name}', icon: Icons.low_priority, onTap: isCur || cur == null ? null : () => a.rebase(r.name)),
        if (c.hasRelease) MenuAction(isCur ? 'Build…' : 'Checkout and build…', icon: Icons.rocket_launch_outlined, onTap: () => a.buildBranch(r)),
        const MenuAction.divider(),
        MenuAction('Push', icon: Icons.upload, onTap: isCur ? () => a.push() : null),
        ...forcePushMenu(a, enabled: isCur),
        MenuAction('Show only this branch in log', icon: Icons.filter_center_focus, onTap: () => c.showOnly({r.fullName})),
        MenuAction(
          'Add to log view',
          icon: Icons.playlist_add,
          onTap: c.scope == LogScope.all
              ? null
              : () => c.showOnly({
                  ...(c.scope == LogScope.chosen ? c.chosenRefs : {if (c.currentBranchRef != null) c.currentBranchRef!.fullName}),
                  r.fullName,
                }),
        ),
        MenuAction('Create branch from here…', icon: Icons.call_split, onTap: () => a.createBranch(r.name, r.name)),
        MenuAction('Rename…', icon: Icons.edit, onTap: () => a.renameBranch(r)),
        MenuAction('Delete', icon: Icons.delete_outline, danger: true, onTap: isCur ? null : () => a.deleteRef(r)),
      ];
    case RefKind.remoteBranch:
      return [
        ...tickets,
        MenuAction('Checkout as local branch', icon: Icons.login, onTap: () => a.checkoutRef(r)),
        MenuAction('Merge into ${cur ?? 'HEAD'}', icon: Icons.merge, onTap: () => a.merge(r.name)),
        MenuAction('Rebase ${cur ?? 'HEAD'} onto ${r.name}', icon: Icons.low_priority, onTap: cur == null ? null : () => a.rebase(r.name)),
        if (c.hasRelease) MenuAction('Checkout and build…', icon: Icons.rocket_launch_outlined, onTap: () => a.buildBranch(r)),
        MenuAction('Show only this branch in log', icon: Icons.filter_center_focus, onTap: () => c.showOnly({r.fullName})),
        MenuAction(
          'Add to log view',
          icon: Icons.playlist_add,
          onTap: c.scope == LogScope.all
              ? null
              : () => c.showOnly({
                  ...(c.scope == LogScope.chosen ? c.chosenRefs : {if (c.currentBranchRef != null) c.currentBranchRef!.fullName}),
                  r.fullName,
                }),
        ),
        MenuAction('Create branch from here…', icon: Icons.call_split, onTap: () => a.createBranch(r.name, r.name)),
        const MenuAction.divider(),
        MenuAction('Delete on remote', icon: Icons.delete_outline, danger: true, onTap: () => a.deleteRef(r)),
      ];
    case RefKind.tag:
      return [
        MenuAction('Release notes…', icon: Icons.notes, onTap: r.annotated ? () => a.showTagNotes(r) : null),
        const MenuAction.divider(),
        MenuAction('Checkout', icon: Icons.login, onTap: () => a.checkoutRef(r)),
        MenuAction('Create branch from tag…', icon: Icons.call_split, onTap: () => a.createBranch(r.name, r.name)),
        MenuAction('Push tag', icon: Icons.upload, onTap: () => a.pushTag(r)),
        const MenuAction.divider(),
        MenuAction('Delete', icon: Icons.delete_outline, danger: true, onTap: () => a.deleteRef(r)),
      ];
    default:
      return [];
  }
}

/// Revisions a file row refers to in the current view: (this version, previous version).
/// `this` is null for the working tree; `previous` is null when there is none.
(String?, String?) fileRevisions(RepoController c) {
  if (c.comparing) {
    final (from, to) = c.compareRange;
    return (to, from);
  }
  if (c.selectedId == workTreeId) return (null, c.state.headHash.isEmpty ? null : 'HEAD');
  final commit = c.selectedCommit;
  return (commit?.hash, commit?.parents.firstOrNull);
}

List<MenuAction> fileMenu(RepoActions a, RepoController c, FileChange f) {
  final (thisRev, prevRev) = fileRevisions(c);
  final isWT = thisRev == null;
  final deleted = f.kind == ChangeKind.deleted;
  final added = f.kind == ChangeKind.added || f.kind == ChangeKind.untracked;
  final conflicted = f.kind == ChangeKind.conflicted;
  final prevPath = f.oldPath ?? f.path;
  return [
    if (conflicted) ...[
      MenuAction('Open merge tool', icon: Icons.merge_type, onTap: () => a.mergeTool(f)),
      MenuAction('Resolve using mine', icon: Icons.person_outline, onTap: () => a.resolveWith(f, ours: true)),
      MenuAction('Resolve using theirs', icon: Icons.people_outline, onTap: () => a.resolveWith(f, ours: false)),
      MenuAction('Mark as resolved', icon: Icons.check_circle_outline, onTap: () => a.markResolved([f])),
      const MenuAction.divider(),
    ],
    MenuAction('Show history of this file', icon: Icons.history, onTap: () => c.showHistory(f.path)),
    MenuAction('Show history (follow renames)', icon: Icons.drive_file_rename_outline, onTap: () => c.showHistory(f.path, follow: true)),
    MenuAction('Blame', icon: Icons.person_search_outlined, onTap: deleted || f.kind == ChangeKind.untracked ? null : () => a.blame(thisRev, f.path)),
    const MenuAction.divider(),
    if (isWT)
      MenuAction('Open file', icon: Icons.open_in_new, onTap: deleted ? null : () => a.openWorkingFile(f.path))
    else
      MenuAction('Open this version', icon: Icons.open_in_new, onTap: deleted ? null : () => a.openRevision(thisRev, f.path)),
    MenuAction(
      'Open previous version',
      icon: Icons.restore_page_outlined,
      onTap: added || prevRev == null ? null : () => a.openRevision(prevRev, prevPath),
    ),
    if (!isWT) MenuAction('Save this version as…', icon: Icons.save_alt, onTap: deleted ? null : () => a.saveRevision(thisRev, f.path)),
    MenuAction('Open containing folder', icon: Icons.folder_open, onTap: () => a.openContainingFolder(f.path)),
    _copyPath(c, f.path),
    if (isWT && c.selectedId == workTreeId && !c.comparing) ...[
      const MenuAction.divider(),
      MenuAction('Discard changes…', icon: Icons.undo, danger: true, onTap: () => a.discard([f])),
    ],
  ];
}

MenuAction _copyPath(RepoController c, String path) => MenuAction(
  'Copy path',
  icon: Icons.content_copy,
  onTap: () {
    Clipboard.setData(ClipboardData(text: path));
    c.onMessage?.call('Copied path');
  },
);

/// The menu of a file in the Files view, which is always the one on disk.
List<MenuAction> workingFileMenu(RepoActions a, RepoController c, String path) {
  final change = c.workingChanges.where((f) => f.path == path).firstOrNull?.kind;
  final untracked = change == ChangeKind.untracked;
  final onDisk = change != ChangeKind.deleted;
  return [
    MenuAction('Show history of this file', icon: Icons.history, onTap: untracked ? null : () => c.showHistory(path)),
    MenuAction('Show history (follow renames)', icon: Icons.drive_file_rename_outline, onTap: untracked ? null : () => c.showHistory(path, follow: true)),
    MenuAction('Blame', icon: Icons.person_search_outlined, onTap: untracked || !onDisk ? null : () => a.blame(null, path)),
    const MenuAction.divider(),
    MenuAction('Open file', icon: Icons.open_in_new, onTap: onDisk ? () => a.openWorkingFile(path) : null),
    MenuAction('Open containing folder', icon: Icons.folder_open, onTap: () => a.openContainingFolder(path)),
    _copyPath(c, path),
  ];
}
