import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../git/models.dart';
import '../graph/lanes.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'graph_painter.dart';
import 'menus.dart';
import 'theme.dart';
import 'ticket_chip.dart';

const _rowH = 30.0;
const _authorW = 170.0;
const _dateW = 110.0;
const _hashW = 80.0;

class CommitList extends StatefulWidget {
  final RepoController c;
  const CommitList({super.key, required this.c});

  @override
  State<CommitList> createState() => _CommitListState();
}

class _CommitListState extends State<CommitList> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'commits');

  RepoController get c => widget.c;

  @override
  void initState() {
    super.initState();
    c.reveal.addListener(_onReveal);
  }

  void _onReveal() {
    final h = c.reveal.value;
    if (h == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final i = c.visible.indexWhere((v) => v.commit?.hash == h);
      if (i < 0 || !_scroll.hasClients) return;
      final pos = _scroll.position;
      final target = (i * _rowH - pos.viewportDimension / 2 + _rowH / 2).clamp(0.0, pos.maxScrollExtent);
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
      _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    c.reveal.removeListener(_onReveal);
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  String _idOf(({Commit? commit, GraphRow? row}) v) => v.commit?.hash ?? workTreeId;

  void _move(int delta, List<({Commit? commit, GraphRow? row})> items) {
    if (items.isEmpty) return;
    var i = items.indexWhere((v) => _idOf(v) == c.selectedId);
    i = (i + delta).clamp(0, items.length - 1);
    c.select(_idOf(items[i]));
    _ensureVisible(i);
  }

  void _ensureVisible(int i) {
    if (!_scroll.hasClients) return;
    final top = i * _rowH;
    final pos = _scroll.position;
    if (top < pos.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowH > pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo(top + _rowH - pos.viewportDimension);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = c.visible;
    final showGraph = c.showGraph;
    var lanes = 1;
    if (showGraph) {
      for (final v in items) {
        if (v.row != null) lanes = math.max(lanes, v.row!.width);
      }
    }
    final graphW = showGraph ? math.min(lanes, 24) * laneWidth + 12 : 8.0;
    final actions = RepoActions(context, c);

    return Column(
      children: [
        if (c.pathFilter != null) _PathBanner(c: c),
        if (c.comparing) _CompareHint(c: c),
        _Header(graphW: graphW),
        const Divider(),
        Expanded(
          child: Focus(
            focusNode: _focus,
            onKeyEvent: (node, e) {
              if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
              final k = e.logicalKey;
              if (k == LogicalKeyboardKey.arrowDown) {
                _move(1, items);
              } else if (k == LogicalKeyboardKey.arrowUp) {
                _move(-1, items);
              } else if (k == LogicalKeyboardKey.pageDown) {
                _move(20, items);
              } else if (k == LogicalKeyboardKey.pageUp) {
                _move(-20, items);
              } else if (k == LogicalKeyboardKey.home) {
                _move(-items.length, items);
              } else if (k == LogicalKeyboardKey.end) {
                _move(items.length, items);
              } else {
                return KeyEventResult.ignored;
              }
              return KeyEventResult.handled;
            },
            child: items.isEmpty
                ? Center(
                    child: Text(
                      c.loading ? 'Loading…' : (!c.hasClientFilter ? 'No commits yet' : 'No commits match the search'),
                      style: TextStyle(color: scheme.outline),
                    ),
                  )
                : Scrollbar(
                    controller: _scroll,
                    child: ListView.builder(
                      controller: _scroll,
                      itemExtent: _rowH,
                      itemCount: items.length + (c.hasMore && !c.hasClientFilter ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i == items.length) {
                          return Center(
                            child: TextButton(onPressed: c.loadMore, child: const Text('Load more commits…')),
                          );
                        }
                        final v = items[i];
                        final id = _idOf(v);
                        final selected = id == c.selectedId;
                        return _CommitRow(
                          key: ValueKey(id),
                          c: c,
                          commit: v.commit,
                          row: showGraph ? v.row : null,
                          graphW: graphW,
                          selected: selected,
                          compared: c.comparing && id == c.compareId,
                          onTap: () {
                            _focus.requestFocus();
                            // Ctrl/Shift-click picks a second commit to compare with.
                            final kb = HardwareKeyboard.instance;
                            if ((kb.isControlPressed || kb.isMetaPressed || kb.isShiftPressed) && c.selectedId != null && id != c.selectedId) {
                              c.setCompare(id);
                            } else {
                              c.select(id);
                            }
                          },
                          onSecondary: (pos) {
                            _focus.requestFocus();
                            final previous = c.comparing ? null : c.selectedId;
                            if (id != c.selectedId) c.select(id);
                            if (v.commit != null) {
                              showActionMenu(context, pos, commitMenu(actions, c, v.commit!, previous: previous));
                            } else {
                              showActionMenu(context, pos, [
                                MenuAction('Commit…', icon: Icons.check, onTap: actions.commit),
                                MenuAction('Stash changes…', icon: Icons.inventory_2_outlined, onTap: actions.stash),
                                const MenuAction.divider(),
                                MenuAction(
                                  'Discard all changes…',
                                  icon: Icons.delete_sweep_outlined,
                                  danger: true,
                                  onTap: () => actions.discard(c.workingChanges),
                                ),
                              ]);
                            }
                          },
                          actions: actions,
                        );
                      },
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  final double graphW;
  const _Header({required this.graphW});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, letterSpacing: 0.4, color: Theme.of(context).colorScheme.outline);
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          SizedBox(
            width: graphW,
            child: Padding(
              padding: const EdgeInsets.only(left: 10),
              child: graphW > 64 ? Text('GRAPH', style: style, overflow: TextOverflow.clip, softWrap: false) : null,
            ),
          ),
          Expanded(child: Text('DESCRIPTION', style: style)),
          SizedBox(
            width: _authorW,
            child: Text('AUTHOR', style: style),
          ),
          SizedBox(
            width: _dateW,
            child: Text('DATE', style: style),
          ),
          SizedBox(
            width: _hashW,
            child: Text('COMMIT', style: style),
          ),
        ],
      ),
    );
  }
}

class _CommitRow extends StatefulWidget {
  final RepoController c;
  final Commit? commit; // null = working tree
  final GraphRow? row;
  final double graphW;
  final bool selected;
  final bool compared;
  final VoidCallback onTap;
  final void Function(Offset) onSecondary;
  final RepoActions actions;
  const _CommitRow({
    super.key,
    required this.c,
    required this.commit,
    required this.row,
    required this.graphW,
    required this.selected,
    this.compared = false,
    required this.onTap,
    required this.onSecondary,
    required this.actions,
  });

  @override
  State<_CommitRow> createState() => _CommitRowState();
}

class _CommitRowState extends State<_CommitRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = widget.c;
    final commit = widget.commit;
    final isHead = commit != null && commit.hash == c.state.headHash;
    final bg = widget.selected
        ? scheme.primaryContainer.withValues(alpha: 0.65)
        : widget.compared
        ? scheme.tertiaryContainer.withValues(alpha: 0.65)
        : (_hover ? scheme.surfaceContainerHighest.withValues(alpha: 0.6) : null);

    final dim = scheme.outline;
    Widget description;
    if (commit == null) {
      final n = c.workingChanges.length;
      description = Row(
        children: [
          Flexible(
            child: Text(
              'Uncommitted changes',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontStyle: FontStyle.italic, fontWeight: FontWeight.w600, color: scheme.primary),
            ),
          ),
          const SizedBox(width: 8),
          Text('$n file${n == 1 ? '' : 's'}', style: TextStyle(color: dim, fontSize: 12)),
          const SizedBox(width: 10),
          SizedBox(
            height: 22,
            child: FilledButton.tonal(
              onPressed: widget.actions.commit,
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), textStyle: const TextStyle(fontSize: 12)),
              child: const Text('Commit…'),
            ),
          ),
        ],
      );
    } else {
      final refs = (c.refsByHash[commit.hash] ?? const <GitRef>[])
          .where(
            (r) =>
                (c.showRemoteLabels || r.kind != RefKind.remoteBranch || r.name == c.currentBranchRef?.upstream) &&
                (c.showTagLabels || r.kind != RefKind.tag),
          )
          .toList();
      description = Row(
        children: [
          // Labels may take at most half the column; extra ones are clipped.
          if (refs.isNotEmpty || (isHead && c.state.currentBranch == null))
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                child: Row(children: [if (isHead && c.state.currentBranch == null) const RefBadge.detached(), ..._badges(context, refs)]),
              ),
            ),
          Expanded(
            // Ticket ids in the subject are chips that open the ticket.
            child: Text.rich(
              ticketSpans(c, commit.subject),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: isHead ? FontWeight.w600 : null, color: commit.isMerge ? dim : null),
            ),
          ),
        ],
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapUp: (d) => widget.onSecondary(d.globalPosition),
        child: Container(
          color: bg,
          child: Row(
            children: [
              SizedBox(
                width: widget.graphW,
                height: _rowH,
                child: widget.row == null
                    ? null
                    : ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.centerLeft,
                          maxWidth: double.infinity,
                          child: GraphCell(
                            row: widget.row!,
                            height: _rowH,
                            isHead: isHead,
                            isMerge: commit?.isMerge ?? false,
                            isWorkingTree: commit == null,
                          ),
                        ),
                      ),
              ),
              Expanded(child: description),
              const SizedBox(width: 8),
              SizedBox(
                width: _authorW,
                child: commit == null
                    ? null
                    : Row(
                        children: [
                          Avatar(name: commit.authorName, email: commit.authorEmail, size: 18),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(commit.authorName, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                          ),
                        ],
                      ),
              ),
              SizedBox(
                width: _dateW,
                child: commit == null
                    ? null
                    : Tooltip(
                        message: absoluteTime(commit.authorDate),
                        child: Text(relativeTime(commit.authorDate), style: TextStyle(color: dim, fontSize: 12.5)),
                      ),
              ),
              SizedBox(
                width: _hashW,
                child: commit == null ? null : Text(commit.hash.substring(0, 7), style: monoStyle.copyWith(color: dim, fontSize: 12)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Local branches that have a same-named remote branch at the same commit
  /// are shown as one badge with a cloud icon (in sync).
  List<Widget> _badges(BuildContext context, List<GitRef> refs) {
    final out = <Widget>[];
    final consumed = <String>{};
    for (final r in refs) {
      if (r.kind == RefKind.localBranch) {
        final twin = refs.where((x) => x.kind == RefKind.remoteBranch && x.name == (r.upstream ?? 'origin/${r.name}')).firstOrNull;
        if (twin != null) consumed.add(twin.name);
        out.add(RefBadge(ref: r, syncedWith: twin?.name, onMenu: (p) => showActionMenu(context, p, refMenu(widget.actions, widget.c, r))));
      }
    }
    for (final r in refs) {
      if (r.kind == RefKind.localBranch || consumed.contains(r.name)) continue;
      out.add(RefBadge(ref: r, onMenu: (p) => showActionMenu(context, p, refMenu(widget.actions, widget.c, r))));
    }
    return out;
  }
}

class RefBadge extends StatelessWidget {
  final GitRef? ref;

  /// The remote branch at the same commit, "origin/main", which adds the cloud icon; null for none.
  final String? syncedWith;
  final void Function(Offset)? onMenu;
  final bool _detached;
  const RefBadge({super.key, required GitRef this.ref, this.syncedWith, this.onMenu}) : _detached = false;
  const RefBadge.detached({super.key}) : ref = null, syncedWith = null, onMenu = null, _detached = true;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Color color;
    IconData icon;
    String label;
    var bold = false;
    if (_detached) {
      color = scheme.error;
      icon = Icons.my_location;
      label = 'HEAD';
      bold = true;
    } else {
      final r = ref!;
      label = r.name;
      switch (r.kind) {
        case RefKind.localBranch:
          color = r.isCurrent ? const Color(0xFF34C17B) : const Color(0xFF4C8DFF);
          icon = r.isCurrent ? Icons.check_circle : Icons.call_split;
          bold = r.isCurrent;
        case RefKind.remoteBranch:
          color = const Color(0xFF8E8EA0);
          icon = Icons.cloud_outlined;
        case RefKind.tag:
          color = const Color(0xFFE0A100);
          icon = Icons.sell;
        default:
          color = scheme.primary;
          icon = Icons.label;
      }
    }
    final badge = Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: dark ? 0.2 : 0.13),
        border: Border.all(color: color.withValues(alpha: 0.55)),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                color: dark ? color : Color.lerp(color, Colors.black, 0.35),
              ),
            ),
          ),
          if (syncedWith != null) ...[const SizedBox(width: 4), Icon(Icons.cloud_done_outlined, size: 12, color: color)],
          if (!_detached && ref!.ahead > 0) _count('↑${ref!.ahead}', color),
          if (!_detached && ref!.behind > 0) _count('↓${ref!.behind}', color),
        ],
      ),
    );
    if (onMenu == null) return badge;
    return Tooltip(
      message: [if (!_detached) ref!.fullName, if (syncedWith != null) 'In sync with $syncedWith, as of the last fetch'].join('\n'),
      child: GestureDetector(onSecondaryTapUp: (d) => onMenu!(d.globalPosition), child: badge),
    );
  }

  Widget _count(String s, Color c) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Text(
      s,
      style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w700),
    ),
  );
}

class Avatar extends StatelessWidget {
  final String name;
  final String email;
  final double size;
  const Avatar({super.key, required this.name, required this.email, this.size = 20});

  @override
  Widget build(BuildContext context) {
    final parts = name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final initials = parts.isEmpty ? '?' : (parts.length == 1 ? parts.first[0] : '${parts.first[0]}${parts.last[0]}').toUpperCase();
    final color = avatarColor(email.isEmpty ? name : email);
    return Tooltip(
      message: '$name <$email>',
      child: CircleAvatar(
        radius: size / 2,
        backgroundColor: color.withValues(alpha: 0.85),
        child: Text(
          initials,
          style: TextStyle(fontSize: size * 0.42, color: Colors.white, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

/// Shown above the log while it's limited to one file's history.
class _PathBanner extends StatelessWidget {
  final RepoController c;
  const _PathBanner({required this.c});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.secondaryContainer.withValues(alpha: 0.7),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      child: Row(
        children: [
          Icon(Icons.history, size: 18, color: scheme.onSecondaryContainer),
          const SizedBox(width: 8),
          Text('History of ', style: TextStyle(color: scheme.onSecondaryContainer)),
          Flexible(
            child: Text(
              c.pathFilter!,
              overflow: TextOverflow.ellipsis,
              style: monoStyle.copyWith(fontWeight: FontWeight.w700, color: scheme.onSecondaryContainer),
            ),
          ),
          const Spacer(),
          FilterChip(
            label: const Text('Follow renames'),
            tooltip: 'Also show history from before the file was renamed (the graph is simplified)',
            selected: c.followRenames,
            visualDensity: VisualDensity.compact,
            onSelected: (v) => c.showHistory(c.pathFilter, follow: v),
          ),
          const SizedBox(width: 4),
          TextButton.icon(onPressed: () => c.showHistory(null), icon: const Icon(Icons.close, size: 16), label: const Text('Show all')),
        ],
      ),
    );
  }
}

/// Explains compare mode and offers a way out.
class _CompareHint extends StatelessWidget {
  final RepoController c;
  const _CompareHint({required this.c});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (from, to) = c.compareRange;
    String label(String? id) => id == null ? 'working tree' : id.substring(0, 7);
    return Container(
      color: scheme.tertiaryContainer.withValues(alpha: 0.7),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      child: Row(
        children: [
          Icon(Icons.compare_arrows, size: 18, color: scheme.onTertiaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: TextStyle(color: scheme.onTertiaryContainer),
                children: [
                  const TextSpan(text: 'Comparing '),
                  TextSpan(
                    text: label(from),
                    style: monoStyle.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const TextSpan(text: '  →  '),
                  TextSpan(
                    text: label(to),
                    style: monoStyle.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const TextSpan(text: '   ·  Ctrl+click another commit to change'),
                ],
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton.icon(onPressed: () => c.setCompare(null), icon: const Icon(Icons.close, size: 16), label: const Text('Stop comparing')),
        ],
      ),
    );
  }
}
