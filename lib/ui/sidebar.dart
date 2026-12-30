import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'menus.dart';

class Sidebar extends StatefulWidget {
  final RepoController c;

  /// Rows a section shows before it scrolls on its own; 0 shows every row.
  final int maxRows;
  const Sidebar({super.key, required this.c, required this.maxRows});

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  static const _rowHeight = 28.0;

  String _q = '';

  /// Collapsed sections by title, and collapsed remotes as `remote:<name>`.
  final _collapsed = <String>{'Tags'};

  /// Sections the user expanded past the row limit with "Show all".
  final _showAll = <String>{};
  final _scrollers = <String, ScrollController>{};

  RepoController get c => widget.c;

  bool _match(String s) => _q.isEmpty || s.toLowerCase().contains(_q);

  bool _isCollapsed(String key) => _collapsed.contains(key) && _q.isEmpty;

  void _toggle(Set<String> set, String key) => setState(() => set.contains(key) ? set.remove(key) : set.add(key));

  @override
  void dispose() {
    for (final s in _scrollers.values) {
      s.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actions = RepoActions(context, c);
    // The current branch first, then by name.
    final branches = c.refs.where((r) => r.kind == RefKind.localBranch && _match(r.name));
    final locals = [...branches.where((r) => r.isCurrent), ...branches.where((r) => !r.isCurrent)];
    final remotes = c.refs.where((r) => r.kind == RefKind.remoteBranch && _match(r.name)).toList();
    final tags = c.refs.where((r) => r.kind == RefKind.tag && _match(r.name)).toList().reversed.toList();
    final stashes = c.stashes.where((s) => _match(s.message)).toList();

    // Configured remotes show even before they have branches (e.g. just added).
    final byRemote = <String, List<GitRef>>{
      for (final n in c.remotes)
        if (_match(n)) n: [],
    };
    for (final r in remotes) {
      final i = r.name.indexOf('/');
      (byRemote[i < 0 ? r.name : r.name.substring(0, i)] ??= []).add(r);
    }

    final children = <Widget>[
      _section('Branches', Icons.call_split, locals.length, [for (final r in locals) _refTile(context, actions, r, r.name, indent: 0)]),
      _section(
        'Remotes',
        Icons.cloud_outlined,
        remotes.length,
        action: ('Manage remotes', Icons.settings_outlined, actions.manageRemotes),
        [
          for (final e in byRemote.entries) ...[
            _remoteHeader(actions, e.key, e.value.length),
            if (!_isCollapsed('remote:${e.key}'))
              for (final r in e.value) _refTile(context, actions, r, r.name.substring(e.key.length + 1), indent: 1),
          ],
        ],
      ),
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

  Widget _section(String title, IconData icon, int count, List<Widget> items, {(String, IconData, VoidCallback)? action}) {
    final scheme = Theme.of(context).colorScheme;
    final collapsed = _isCollapsed(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => _toggle(_collapsed, title),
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
                if (action != null)
                  Tooltip(
                    message: action.$1,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: action.$3,
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(action.$2, size: 15, color: scheme.outline),
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                Text('$count', style: TextStyle(fontSize: 11.5, color: scheme.outline)),
              ],
            ),
          ),
        ),
        if (!collapsed) _capped(title, items),
      ],
    );
  }

  /// Lays out a section's rows, scrolling them in a box of [Sidebar.maxRows]
  /// rows when there are more, so one long section can't fill the panel.
  Widget _capped(String title, List<Widget> items) {
    final cap = widget.maxRows;
    if (cap <= 0 || items.length <= cap) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: items);
    }
    final scheme = Theme.of(context).colorScheme;
    final showAll = _showAll.contains(title);
    final scroller = _scrollers.putIfAbsent(title, ScrollController.new);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showAll)
          ...items
        else
          SizedBox(
            height: cap * _rowHeight,
            child: Scrollbar(
              controller: scroller,
              thumbVisibility: true,
              child: ListView(controller: scroller, children: items),
            ),
          ),
        InkWell(
          onTap: () => _toggle(_showAll, title),
          child: SizedBox(
            height: 24,
            child: Row(
              children: [
                const SizedBox(width: 28),
                Icon(showAll ? Icons.expand_less : Icons.more_horiz, size: 15, color: scheme.outline),
                const SizedBox(width: 8),
                Text(showAll ? 'Show fewer' : 'Show all ${items.length}', style: TextStyle(fontSize: 12, color: scheme.outline)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Header for one remote inside the Remotes section; click to collapse its
  /// branches, right-click to fetch, edit or remove it.
  Widget _remoteHeader(RepoActions actions, String remote, int count) {
    final scheme = Theme.of(context).colorScheme;
    final key = 'remote:$remote';
    final style = TextStyle(fontSize: 12.5, color: scheme.outline, fontWeight: FontWeight.w600);
    return InkWell(
      onTap: () => _toggle(_collapsed, key),
      onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, [
        MenuAction('Fetch $remote', icon: Icons.sync, onTap: () => actions.fetchRemote(remote)),
        MenuAction('Edit remote…', icon: Icons.edit_outlined, onTap: () => actions.editRemoteNamed(remote)),
        MenuAction('Manage remotes…', icon: Icons.settings_outlined, onTap: actions.manageRemotes),
        const MenuAction.divider(),
        MenuAction(
          'Remove remote…',
          icon: Icons.delete_outline,
          danger: true,
          onTap: () async {
            final r = (await c.repo.remoteList()).where((r) => r.name == remote).firstOrNull;
            if (r != null) await actions.removeRemote(r);
          },
        ),
      ]),
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            const SizedBox(width: 22),
            Icon(_isCollapsed(key) ? Icons.chevron_right : Icons.expand_more, size: 16, color: scheme.outline),
            const SizedBox(width: 2),
            Icon(Icons.dns_outlined, size: 14, color: scheme.outline),
            const SizedBox(width: 6),
            Expanded(
              child: Text(remote, overflow: TextOverflow.ellipsis, style: style),
            ),
            Text('$count', style: TextStyle(fontSize: 11.5, color: scheme.outline)),
            const SizedBox(width: 12),
          ],
        ),
      ),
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
      tooltip: [
        r.upstream == null ? r.fullName : '${r.fullName}  →  ${r.upstream}',
        ?cloudNote(r, syncedWith: syncedRemote(r, c.refs)?.name),
      ].join('\n'),
      indent: indent,
      selected: c.selectedId == r.target,
      onTap: () => c.jumpTo(r.target),
      onDoubleTap: switch (r.kind) {
        RefKind.tag => r.annotated ? () => actions.showTagNotes(r) : null,
        _ => r.isCurrent ? null : () => actions.checkoutRef(r),
      },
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
            height: _SidebarState._rowHeight,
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
