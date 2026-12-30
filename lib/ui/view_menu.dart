import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';

/// Toolbar dropdown choosing which branches the log shows and how history is
/// walked — the equivalent of TortoiseGit's "All Branches" checkbox, branch
/// picker, and "View"/"Walk behavior" menus in one place.
class BranchViewButton extends StatelessWidget {
  final RepoController c;

  /// The most room the label gets; 0 leaves only the icon.
  final double labelWidth;
  const BranchViewButton({super.key, required this.c, this.labelWidth = 160});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final walkActive = c.firstParent || c.noMerges || c.compressed;
    final icon = switch (c.scope) {
      LogScope.all => Icons.account_tree_outlined,
      LogScope.current => Icons.commit,
      LogScope.chosen => Icons.checklist,
    };

    Widget sectionTitle(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Text(
        t.toUpperCase(),
        style: TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
      ),
    );

    Widget check(String label, bool value, void Function(bool) set, {bool enabled = true, String? hint}) => CheckboxMenuButton(
      value: value,
      onChanged: enabled ? (v) => c.updateView(() => set(v ?? false)) : null,
      closeOnActivate: false,
      child: Tooltip(message: hint ?? '', child: Text(label)),
    );

    Widget scopeItem(LogScope s, String label, String sub, IconData i, VoidCallback onTap) => MenuItemButton(
      leadingIcon: Icon(
        c.scope == s ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        size: 18,
        color: c.scope == s ? scheme.primary : null,
      ),
      onPressed: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label),
          Text(sub, style: TextStyle(fontSize: 11.5, color: scheme.outline)),
        ],
      ),
    );

    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        sectionTitle('Show'),
        scopeItem(
          LogScope.current,
          'Current branch',
          'Only history reachable from HEAD (${c.state.currentBranch ?? 'detached'})',
          Icons.commit,
          () => c.updateView(() => c.scope = LogScope.current),
        ),
        scopeItem(LogScope.all, 'All branches', 'Every local branch, plus remotes and tags if ticked', Icons.account_tree_outlined, () {
          c.updateView(() => c.scope = LogScope.all);
        }),
        scopeItem(
          LogScope.chosen,
          'Choose branches…',
          c.scope == LogScope.chosen
              ? c.chosenRefs.map((r) => r.replaceFirst(RegExp(r'^refs/(heads|remotes|tags)/'), '')).join(', ')
              : 'Pick exactly which branches to show',
          Icons.checklist,
          () async {
            final picked = await pickBranches(context, c);
            if (picked != null) c.showOnly(picked);
          },
        ),
        const Divider(),
        check('Include remote branches', c.includeRemotes, (v) => c.includeRemotes = v, enabled: c.scope == LogScope.all),
        check('Include tags', c.includeTags, (v) => c.includeTags = v, enabled: c.scope == LogScope.all),
        const Divider(),
        sectionTitle('Walk behavior'),
        check('First parent only', c.firstParent, (v) => c.firstParent = v, hint: 'Follow only the first parent of merges (mainline history)'),
        check('Hide merge commits', c.noMerges, (v) => c.noMerges = v, hint: 'The graph is hidden while merges are hidden'),
        check('Compressed graph', c.compressed, (v) => c.compressed = v, hint: 'Only show commits that branches or tags point at'),
        const Divider(),
        sectionTitle('Labels'),
        check('Show remote branch labels', c.showRemoteLabels, (v) => c.showRemoteLabels = v),
        check('Show tag labels', c.showTagLabels, (v) => c.showTagLabels = v),
      ],
      builder: (context, menu, _) => Tooltip(
        message: 'Choose which branches the log shows',
        child: OutlinedButton(
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
            side: BorderSide(color: scheme.outlineVariant),
            backgroundColor: c.scope == LogScope.all ? null : scheme.primaryContainer.withValues(alpha: 0.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17),
              if (labelWidth > 0) ...[
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: labelWidth),
                  child: Text(c.scopeLabel, overflow: TextOverflow.ellipsis),
                ),
              ],
              if (walkActive) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: [if (c.firstParent) 'first parent', if (c.noMerges) 'no merges', if (c.compressed) 'compressed'].join(', '),
                  child: Icon(Icons.filter_alt, size: 15, color: scheme.primary),
                ),
              ],
              const Icon(Icons.arrow_drop_down, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

/// Checklist of local and remote branches (and tags). Returns full ref names, or null on cancel.
Future<Set<String>?> pickBranches(BuildContext context, RepoController c) {
  final selected = <String>{
    ...(c.scope == LogScope.chosen ? c.chosenRefs : {if (c.currentBranchRef != null) c.currentBranchRef!.fullName}),
  };
  var query = '';
  var showTags = false;
  return showDialog<Set<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final scheme = Theme.of(ctx).colorScheme;
        bool match(GitRef r) => query.isEmpty || r.name.toLowerCase().contains(query);
        final groups = <(String, IconData, List<GitRef>)>[
          ('Local branches', Icons.call_split, c.refs.where((r) => r.kind == RefKind.localBranch && match(r)).toList()),
          ('Remote branches', Icons.cloud_outlined, c.refs.where((r) => r.kind == RefKind.remoteBranch && match(r)).toList()),
          if (showTags) ('Tags', Icons.sell_outlined, c.refs.where((r) => r.kind == RefKind.tag && match(r)).toList().reversed.toList()),
        ];
        final visible = [for (final g in groups) ...g.$3];
        final allVisibleOn = visible.isNotEmpty && visible.every((r) => selected.contains(r.fullName));

        return AlertDialog(
          title: const Text('Show branches'),
          content: SizedBox(
            width: 460,
            height: 460,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  autofocus: true,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search, size: 18), hintText: 'Filter'),
                  onChanged: (v) => setState(() => query = v.toLowerCase()),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setState(() {
                        if (allVisibleOn) {
                          selected.removeAll(visible.map((r) => r.fullName));
                        } else {
                          selected.addAll(visible.map((r) => r.fullName));
                        }
                      }),
                      child: Text(allVisibleOn ? 'Select none' : 'Select all'),
                    ),
                    const Spacer(),
                    FilterChip(label: const Text('Tags'), selected: showTags, onSelected: (v) => setState(() => showTags = v)),
                  ],
                ),
                const Divider(),
                Expanded(
                  child: ListView(
                    children: [
                      for (final g in groups)
                        if (g.$3.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
                            child: Text(
                              g.$1.toUpperCase(),
                              style: TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
                            ),
                          ),
                          for (final r in g.$3)
                            CheckboxListTile(
                              dense: true,
                              value: selected.contains(r.fullName),
                              controlAffinity: ListTileControlAffinity.leading,
                              contentPadding: EdgeInsets.zero,
                              onChanged: (v) => setState(() => v! ? selected.add(r.fullName) : selected.remove(r.fullName)),
                              secondary: Icon(
                                r.isCurrent ? Icons.check_circle : g.$2,
                                size: 16,
                                color: r.isCurrent ? const Color(0xFF34C17B) : scheme.outline,
                              ),
                              title: Text(r.name, style: TextStyle(fontWeight: r.isCurrent ? FontWeight.w700 : null)),
                            ),
                        ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            Text('${selected.length} selected', style: TextStyle(color: scheme.outline)),
            const SizedBox(width: 12),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, selected), child: const Text('Show')),
          ],
        );
      },
    ),
  );
}
