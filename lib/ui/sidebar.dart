import 'package:flutter/material.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'menus.dart';

class Sidebar extends StatefulWidget {
  final RepoController c;
  const Sidebar({super.key, required this.c});

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  String _q = '';
  final _collapsed = <String>{'Tags'};

  RepoController get c => widget.c;

  bool _match(String s) => _q.isEmpty || s.toLowerCase().contains(_q);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actions = RepoActions(context, c);
    final locals = c.refs.where((r) => r.kind == RefKind.localBranch && _match(r.name)).toList();
    final remotes = c.refs.where((r) => r.kind == RefKind.remoteBranch && _match(r.name)).toList();
    final tags = c.refs.where((r) => r.kind == RefKind.tag && _match(r.name)).toList().reversed.toList();
    final stashes = c.stashes.where((s) => _match(s.message)).toList();

    final byRemote = <String, List<GitRef>>{};
    for (final r in remotes) {
      final i = r.name.indexOf('/');
      (byRemote[i < 0 ? r.name : r.name.substring(0, i)] ??= []).add(r);
    }

    final children = <Widget>[
      _section('Branches', Icons.call_split, locals.length, [for (final r in locals) _refTile(context, actions, r, r.name, indent: 0)]),
      _section('Remotes', Icons.cloud_outlined, remotes.length, [
        for (final e in byRemote.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 6, 8, 2),
            child: Row(
              children: [
                Icon(Icons.dns_outlined, size: 14, color: scheme.outline),
                const SizedBox(width: 6),
                Text(
                  e.key,
                  style: TextStyle(fontSize: 12.5, color: scheme.outline, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          for (final r in e.value) _refTile(context, actions, r, r.name.substring(e.key.length + 1), indent: 1),
        ],
      ]),
      _section('Tags', Icons.sell_outlined, tags.length, [for (final r in tags) _refTile(context, actions, r, r.name, indent: 0)]),
      _section('Stashes', Icons.inventory_2_outlined, stashes.length, [
        for (final s in stashes)
          _Tile(
            icon: Icons.inventory_2_outlined,
            label: s.message.replaceFirst(RegExp(r'^On [^:]+: '), ''),
            tooltip: '${s.ref}: ${s.message}',
            indent: 0,
            onDoubleTap: () => actions.stashApply(s, pop: true),
            onMenu: (p) => showActionMenu(context, p, [
              MenuAction('Pop (apply & drop)', icon: Icons.unarchive_outlined, onTap: () => actions.stashApply(s, pop: true)),
              MenuAction('Apply', icon: Icons.unarchive_outlined, onTap: () => actions.stashApply(s)),
              const MenuAction.divider(),
              MenuAction('Drop', icon: Icons.delete_outline, danger: true, onTap: () => actions.stashDrop(s)),
            ]),
          ),
      ]),
    ];

    return Container(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.filter_list, size: 18),
                hintText: 'Filter refs',
                prefixIconConstraints: BoxConstraints(minWidth: 34),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: (v) => setState(() => _q = v.toLowerCase()),
            ),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.only(bottom: 12), children: children),
          ),
        ],
      ),
    );
  }

  Widget _section(String title, IconData icon, int count, List<Widget> items) {
    final scheme = Theme.of(context).colorScheme;
    final collapsed = _collapsed.contains(title) && _q.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _collapsed.contains(title) ? _collapsed.remove(title) : _collapsed.add(title)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 12, 4),
            child: Row(
              children: [
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18, color: scheme.outline),
                const SizedBox(width: 2),
                Text(
                  title.toUpperCase(),
                  style: TextStyle(fontSize: 11.5, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
                ),
                const Spacer(),
                Text('$count', style: TextStyle(fontSize: 11.5, color: scheme.outline)),
              ],
            ),
          ),
        ),
        if (!collapsed) ...items,
      ],
    );
  }

  Widget _refTile(BuildContext context, RepoActions actions, GitRef r, String label, {required int indent}) {
    final track = [if (r.ahead > 0) '↑${r.ahead}', if (r.behind > 0) '↓${r.behind}'].join(' ');
    return _Tile(
      icon: switch (r.kind) {
        RefKind.localBranch => r.isCurrent ? Icons.check_circle : Icons.call_split,
        RefKind.remoteBranch => Icons.cloud_outlined,
        RefKind.tag => Icons.sell_outlined,
        _ => Icons.label_outline,
      },
      iconColor: r.isCurrent ? const Color(0xFF34C17B) : null,
      label: label,
      bold: r.isCurrent,
      trailing: track.isEmpty ? null : track,
      tooltip: r.upstream == null ? r.fullName : '${r.fullName}  →  ${r.upstream}',
      indent: indent,
      selected: c.selectedId == r.target,
      onTap: () => c.jumpTo(r.target),
      onDoubleTap: r.isCurrent || r.kind == RefKind.tag ? null : () => actions.checkoutRef(r),
      onMenu: (p) => showActionMenu(context, p, refMenu(actions, c, r)),
    );
  }
}

class _Tile extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String label;
  final String? trailing;
  final String? tooltip;
  final bool bold;
  final bool selected;
  final int indent;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final void Function(Offset) onMenu;
  const _Tile({
    required this.icon,
    required this.label,
    required this.indent,
    required this.onMenu,
    this.iconColor,
    this.trailing,
    this.tooltip,
    this.bold = false,
    this.selected = false,
    this.onTap,
    this.onDoubleTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip ?? label,
      waitDuration: const Duration(milliseconds: 900),
      child: Material(
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.5) : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          onSecondaryTapUp: (d) => onMenu(d.globalPosition),
          child: SizedBox(
            height: 28,
            child: Row(
              children: [
                SizedBox(width: 28.0 + indent * 14),
                Icon(icon, size: 15, color: iconColor ?? scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w700 : FontWeight.normal),
                  ),
                ),
                if (trailing != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      trailing!,
                      style: TextStyle(fontSize: 11.5, color: scheme.primary, fontWeight: FontWeight.w600),
                    ),
                  ),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
