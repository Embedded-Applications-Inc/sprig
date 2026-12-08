import 'package:flutter/material.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';

class MenuAction {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool danger;
  final bool divider;
  const MenuAction(this.label, {this.icon, this.onTap, this.danger = false}) : divider = false;
  const MenuAction.divider() : label = '', icon = null, onTap = null, danger = false, divider = true;
}

Future<void> showActionMenu(BuildContext context, Offset position, List<MenuAction> items) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final scheme = Theme.of(context).colorScheme;
  final selected = await showMenu<int>(
    context: context,
    position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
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
                Icon(items[i].icon ?? Icons.circle_outlined, size: 17, color: items[i].danger ? scheme.error : scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                Text(items[i].label, style: TextStyle(color: items[i].danger ? scheme.error : null, fontSize: 13.5)),
              ],
            ),
          ),
    ],
  );
  if (selected != null) items[selected].onTap?.call();
}

List<MenuAction> commitMenu(RepoActions a, RepoController c, Commit commit) {
  final isHead = commit.hash == c.state.headHash;
  final cur = c.state.currentBranch;
  final label = (c.refsByHash[commit.hash]?.firstOrNull?.name) ?? commit.shortHash;
  return [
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

List<MenuAction> refMenu(RepoActions a, RepoController c, GitRef r) {
  final cur = c.state.currentBranch;
  final isCur = r.isCurrent;
  switch (r.kind) {
    case RefKind.localBranch:
      return [
        MenuAction('Checkout', icon: Icons.login, onTap: isCur ? null : () => a.checkoutRef(r)),
        MenuAction('Merge into ${cur ?? 'HEAD'}', icon: Icons.merge, onTap: isCur ? null : () => a.merge(r.name)),
        MenuAction('Rebase ${cur ?? 'HEAD'} onto ${r.name}', icon: Icons.low_priority, onTap: isCur || cur == null ? null : () => a.rebase(r.name)),
        const MenuAction.divider(),
        MenuAction('Push', icon: Icons.upload, onTap: isCur ? () => a.push() : null),
        MenuAction('Force push…', icon: Icons.upload, danger: true, onTap: isCur ? () => a.push(force: true) : null),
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
        MenuAction('Checkout as local branch', icon: Icons.login, onTap: () => a.checkoutRef(r)),
        MenuAction('Merge into ${cur ?? 'HEAD'}', icon: Icons.merge, onTap: () => a.merge(r.name)),
        MenuAction('Rebase ${cur ?? 'HEAD'} onto ${r.name}', icon: Icons.low_priority, onTap: cur == null ? null : () => a.rebase(r.name)),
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
