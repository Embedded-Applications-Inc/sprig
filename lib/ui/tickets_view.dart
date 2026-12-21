import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import '../tickets/local_store.dart';
import '../tickets/models.dart';
import 'actions.dart';
import 'commit_list.dart';
import 'dialogs.dart';
import 'markdown_lite.dart';
import 'menus.dart';
import 'split.dart';
import 'theme.dart';
import 'ticket_chip.dart';

enum _Scope {
  open('Open'),
  mine('Mine'),
  all('All');

  final String label;
  const _Scope(this.label);
}

/// The repository's tickets: a list on the left, the selected ticket on the right.
class TicketsView extends StatefulWidget {
  final RepoController c;
  const TicketsView({super.key, required this.c});

  @override
  State<TicketsView> createState() => _TicketsViewState();
}

class _TicketsViewState extends State<TicketsView> {
  final _filter = TextEditingController();
  _Scope _scope = _Scope.open;

  /// Which sprint's tickets to show: null for all, [_runningSprint], [_noSprint], or a sprint's id.
  String? _sprint;
  static const _runningSprint = '\u0000running';
  static const _noSprint = '\u0000none';

  /// The sprints the loaded tickets are or were in: the running one first, then planned ones, then finished ones, newest first.
  List<TicketSprint> get _sprints {
    final byId = <String, TicketSprint>{};
    for (final t in c.tickets) {
      for (final s in t.sprints) {
        byId[s.id] = s;
      }
    }
    int rank(TicketSprint s) => s.isActive ? 0 : (s.state == 'future' ? 1 : 2);
    return byId.values.toList()
      ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : (int.tryParse(b.id) ?? 0).compareTo(int.tryParse(a.id) ?? 0));
  }

  /// [_sprint], or null when it names a sprint the tickets no longer have (after a reload, or another tracker).
  String? _sprintChoice(List<TicketSprint> sprints) => switch (_sprint) {
    null => null,
    _runningSprint => sprints.any((s) => s.isActive) ? _runningSprint : null,
    _noSprint => sprints.isEmpty ? null : _noSprint,
    final id => sprints.any((s) => s.id == id) ? id : null,
  };

  bool _inSprint(Ticket t, String? choice) => switch (choice) {
    null => true,
    _runningSprint => t.sprints.any((s) => s.isActive),
    _noSprint => t.sprints.isEmpty,
    final id => t.sprints.any((s) => s.id == id),
  };

  void _pickSprint(BuildContext context, List<TicketSprint> sprints, String? choice) {
    final box = context.findRenderObject() as RenderBox;
    MenuAction item(String label, String? value, {String? detail}) => MenuAction(
      label,
      icon: choice == value ? Icons.check : null,
      iconColor: choice == value ? null : Colors.transparent,
      detail: detail,
      onTap: () => setState(() => _sprint = value),
    );
    final running = sprints.where((s) => s.isActive).toList();
    showActionMenu(context, box.localToGlobal(Offset(0, box.size.height)), [
      item('All sprints', null),
      if (running.isNotEmpty) item('Running sprint', _runningSprint, detail: running.map((s) => s.name).join(', ')),
      const MenuAction.divider(),
      for (final s in sprints)
        item(s.name, s.id, detail: s.state.isEmpty ? null : (s.isActive ? 'running' : (s.state == 'future' ? 'planned' : 'finished'))),
      const MenuAction.divider(),
      item('Not in a sprint', _noSprint),
    ]);
  }

  RepoController get c => widget.c;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  /// The tickets the list shows: in progress first, then open, then done, newest first in each.
  List<Ticket> _shownFor(String? sprint) {
    final q = _filter.text.trim().toLowerCase();
    final me = c.ticketUser.toLowerCase();
    bool has(String s) => s.toLowerCase().contains(q);
    final list = c.tickets.where((t) {
      if (_scope != _Scope.all && !t.isOpen) return false;
      if (_scope == _Scope.mine && t.assignee.toLowerCase() != me) return false;
      if (!_inSprint(t, sprint)) return false;
      return q.isEmpty || has(t.id) || has(t.title) || has(t.assignee) || has(t.type) || t.labels.any(has) || has(t.body);
    }).toList();
    int rank(Ticket t) => switch (t.status) {
      TicketStatus.inProgress => 0,
      TicketStatus.open => 1,
      TicketStatus.done => 2,
    };
    list.sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b.number.compareTo(a.number));
    return list;
  }

  List<MenuAction> _menu(RepoActions a, Ticket t) => [
    if (t.isOpen) MenuAction(c.branchesFor(t).isEmpty ? 'Start work…' : 'Switch to its branch', icon: Icons.play_arrow, onTap: () => a.startWork(t)),
    MenuAction('Edit…', icon: Icons.edit_outlined, onTap: () => a.editTicket(t)),
    // A tracker's statuses have to be asked for; the status button on the ticket lists them.
    if (c.ticketStore.isLocal) ...[
      const MenuAction.divider(),
      for (final s in TicketStatus.values)
        if (s != t.status) MenuAction('Mark as ${s.label.toLowerCase()}', icon: ticketStatusStyle(s).icon, onTap: () => a.setTicketStatus(t, s)),
    ],
    const MenuAction.divider(),
    if (t.url != null)
      MenuAction('Open in ${c.ticketStore.label}', icon: Icons.open_in_new, onTap: () => a.openTicketPage(t))
    else
      MenuAction('Open file', icon: Icons.open_in_new, onTap: t.path == null ? null : () => a.openWorkingFile(t.path!)),
    MenuAction(
      'Copy id',
      icon: Icons.content_copy,
      onTap: () {
        Clipboard.setData(ClipboardData(text: t.id));
        c.onMessage?.call('Copied ${t.id}');
      },
    ),
    if (c.ticketStore.canDelete) ...[
      const MenuAction.divider(),
      MenuAction('Delete…', icon: Icons.delete_outline, danger: true, onTap: () => a.deleteTicket(t)),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actions = RepoActions(context, c);
    final changes = c.ticketChanges;
    if (c.ticketStore.isLocal && c.ticketsError == null && c.tickets.isEmpty && changes.isEmpty) {
      return _Empty(onNew: actions.newTicket, onTracker: actions.trackerSettings);
    }

    final sprints = _sprints;
    final sprint = _sprintChoice(sprints);
    final shown = _shownFor(sprint);
    final selected = c.selectedTicket ?? shown.firstOrNull;
    final changed = {for (final f in changes) f.path: f};
    // Wide enough for the longest id shown: "T-12" or "SPRIG-1234".
    final idWidth = (shown.fold<int>(4, (n, t) => t.id.length > n ? t.id.length : n) * 7.6 + 10).clamp(50.0, 130.0);

    final list = Column(
      children: [
        LayoutBuilder(
          builder: (context, box) => Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _filter,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'Filter tickets',
                      prefixIcon: Icon(Icons.search, size: 18),
                      prefixIconConstraints: BoxConstraints(minWidth: 34),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SegmentedButton<_Scope>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity(horizontal: -3, vertical: -3)),
                  segments: [
                    for (final s in _Scope.values)
                      ButtonSegment(
                        value: s,
                        label: Text(s.label, style: const TextStyle(fontSize: 12.5)),
                        tooltip: switch (s) {
                          _Scope.open => 'Tickets that are open or in progress',
                          _Scope.mine => 'Open tickets assigned to ${c.ticketUser.isEmpty ? 'you' : c.ticketUser}',
                          _Scope.all => 'Every ticket, done ones included',
                        },
                      ),
                  ],
                  selected: {_scope},
                  onSelectionChanged: (s) => setState(() => _scope = s.first),
                ),
                const SizedBox(width: 8),
                if (box.maxWidth < 470)
                  IconButton.filledTonal(tooltip: 'New ticket', onPressed: actions.newTicket, icon: const Icon(Icons.add, size: 20))
                else
                  FilledButton.tonalIcon(onPressed: actions.newTicket, icon: const Icon(Icons.add, size: 18), label: const Text('New ticket')),
              ],
            ),
          ),
        ),
        _TrackerLine(
          c: c,
          onSettings: actions.trackerSettings,
          // Only for a tracker whose tickets are in sprints.
          sprintLabel: sprints.isEmpty
              ? null
              : switch (sprint) {
                  null => 'All sprints',
                  _runningSprint => 'Running sprint',
                  _noSprint => 'Not in a sprint',
                  final id => sprints.firstWhere((s) => s.id == id).name,
                },
          sprintFiltered: sprint != null,
          onSprint: (context) => _pickSprint(context, sprints, sprint),
        ),
        if (c.ticketsLoading) const LinearProgressIndicator(minHeight: 2),
        if (c.ticketsError != null)
          _Banner(
            color: scheme.errorContainer,
            onColor: scheme.onErrorContainer,
            icon: Icons.error_outline,
            text: c.ticketsError!,
            action: c.ticketsNeedSettings ? 'Tracker settings…' : 'Retry',
            tooltip: c.ticketsNeedSettings ? 'Sign in, pick another project, or go back to local files' : 'Fetch the tickets again',
            onAction: c.ticketsNeedSettings ? actions.trackerSettings : c.reloadTickets,
          ),
        for (final id in c.duplicateTicketIds) _DuplicateBanner(c: c, id: id),
        if (changes.isNotEmpty)
          _Banner(
            color: scheme.secondaryContainer,
            onColor: scheme.onSecondaryContainer,
            icon: Icons.edit_note,
            text: '${changes.length} uncommitted ticket change${changes.length == 1 ? '' : 's'}',
            action: 'Commit tickets…',
            tooltip: 'Commit the changes in ${LocalTicketStore.folder}/ and nothing else',
            onAction: actions.commitTickets,
          ),
        const Divider(),
        Expanded(
          child: shown.isEmpty
              ? Center(
                  child: Text(
                    c.ticketsLoading && c.tickets.isEmpty ? 'Loading…' : (c.tickets.isEmpty ? 'No tickets' : 'No tickets match'),
                    style: TextStyle(color: scheme.outline),
                  ),
                )
              : ListView.builder(
                  itemCount: shown.length,
                  itemExtent: 34,
                  itemBuilder: (context, i) {
                    final t = shown[i];
                    return _TicketRow(
                      key: ValueKey(t.key),
                      ticket: t,
                      idWidth: idWidth,
                      selected: t.key == selected?.key,
                      change: changed[t.path],
                      onTap: () => c.selectTicket(t),
                      onSecondary: (pos) {
                        c.selectTicket(t);
                        showActionMenu(context, pos, _menu(actions, t));
                      },
                    );
                  },
                ),
        ),
      ],
    );

    return SplitPane(
      axis: Axis.horizontal,
      initial: 0.42,
      minFirst: 320,
      minSecond: 380,
      first: list,
      second: selected == null
          ? Center(
              child: Text('Select a ticket', style: TextStyle(color: scheme.outline)),
            )
          // Pinned to the top: the pane gives it loose height, and a short ticket would otherwise sit in the middle.
          : Align(
              alignment: Alignment.topCenter,
              child: _TicketDetail(key: ValueKey(selected.key), c: c, ticket: selected, actions: actions, menu: () => _menu(actions, selected)),
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onNew;
  final VoidCallback onTracker;
  const _Empty({required this.onNew, required this.onTracker});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.task_alt, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            const Text('No tickets yet', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              'Tickets are Markdown files in ${LocalTicketStore.folder}/, one per ticket. '
              'You commit and push them with the code, so they travel with the repository.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(onPressed: onNew, icon: const Icon(Icons.add, size: 18), label: const Text('New ticket')),
            const SizedBox(height: 8),
            TextButton(onPressed: onTracker, child: const Text('Use Jira instead…')),
          ],
        ),
      ),
    );
  }
}

/// Says which tracker the tickets are in, with its settings and, for a tracker on the network, a reload.
class _TrackerLine extends StatelessWidget {
  final RepoController c;
  final VoidCallback onSettings;

  /// What the sprint filter shows; null hides it.
  final String? sprintLabel;
  final bool sprintFiltered;
  final void Function(BuildContext context)? onSprint;
  const _TrackerLine({required this.c, required this.onSettings, this.sprintLabel, this.sprintFiltered = false, this.onSprint});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = c.ticketStore;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 4, 2),
      child: Row(
        children: [
          Icon(store.isLocal ? Icons.folder_outlined : Icons.cloud_outlined, size: 15, color: scheme.outline),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${store.label} · ${store.place}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
          ),
          if (sprintLabel != null)
            Builder(
              builder: (context) => Tooltip(
                message: 'Show the tickets of one sprint',
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => onSprint?.call(context),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(7, 3, 2, 3),
                    decoration: BoxDecoration(
                      color: sprintFiltered ? scheme.primaryContainer.withValues(alpha: 0.7) : null,
                      border: Border.all(color: sprintFiltered ? scheme.primary.withValues(alpha: 0.6) : scheme.outlineVariant),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.directions_run, size: 13, color: sprintFiltered ? scheme.primary : scheme.outline),
                        const SizedBox(width: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 150),
                          child: Text(sprintLabel!, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                        ),
                        Icon(Icons.arrow_drop_down, size: 16, color: scheme.outline),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!store.isLocal)
            IconButton(
              tooltip: 'Fetch the tickets again',
              visualDensity: VisualDensity.compact,
              onPressed: c.ticketsLoading ? null : c.reloadTickets,
              icon: const Icon(Icons.refresh, size: 17),
            ),
          IconButton(
            tooltip: 'Ticket tracker…',
            visualDensity: VisualDensity.compact,
            onPressed: onSettings,
            icon: const Icon(Icons.settings_outlined, size: 17),
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final Color color;
  final Color onColor;
  final IconData icon;
  final String text;
  final String action;
  final String tooltip;
  final VoidCallback onAction;
  const _Banner({
    required this.color,
    required this.onColor,
    required this.icon,
    required this.text,
    required this.action,
    required this.tooltip,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) => Container(
    color: color.withValues(alpha: 0.7),
    padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
    child: Row(
      children: [
        Icon(icon, size: 18, color: onColor),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: onColor),
          ),
        ),
        Tooltip(
          message: tooltip,
          child: TextButton(onPressed: onAction, child: Text(action)),
        ),
      ],
    ),
  );
}

/// Two tickets with one id, which happens when two branches each added a ticket and were merged.
class _DuplicateBanner extends StatelessWidget {
  final RepoController c;
  final String id;
  const _DuplicateBanner({required this.c, required this.id});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final same = c.tickets.where((t) => t.id == id).toList()..sort((a, b) => a.created.compareTo(b.created));
    final newer = same.last;
    return _Banner(
      color: scheme.tertiaryContainer,
      onColor: scheme.onTertiaryContainer,
      icon: Icons.warning_amber_rounded,
      text: '${same.length} tickets are numbered $id',
      action: 'Renumber the newer',
      tooltip: 'Give "${newer.title}" the next free id. Commits that mention $id will point at the other ticket.',
      onAction: () async {
        final moved = await c.renumberTicket(newer);
        if (moved != null) c.onMessage?.call('"${moved.title}" is now ${moved.id}');
      },
    );
  }
}

class _TicketRow extends StatefulWidget {
  final Ticket ticket;
  final double idWidth;
  final bool selected;

  /// The ticket file's uncommitted change, if it has one.
  final FileChange? change;
  final VoidCallback onTap;
  final void Function(Offset) onSecondary;
  const _TicketRow({
    super.key,
    required this.ticket,
    required this.idWidth,
    required this.selected,
    required this.change,
    required this.onTap,
    required this.onSecondary,
  });

  @override
  State<_TicketRow> createState() => _TicketRowState();
}

class _TicketRowState extends State<_TicketRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = widget.ticket;
    final st = ticketStatusStyle(t.status);
    final done = t.status == TicketStatus.done;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapUp: (d) => widget.onSecondary(d.globalPosition),
        child: Container(
          color: widget.selected
              ? scheme.primaryContainer.withValues(alpha: 0.65)
              : (_hover ? scheme.surfaceContainerHighest.withValues(alpha: 0.6) : null),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Tooltip(
                message: t.statusLabel,
                child: Icon(st.icon, size: 16, color: st.color),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: widget.idWidth,
                child: Text(
                  t.id,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle.copyWith(fontSize: 12, color: scheme.outline),
                ),
              ),
              Expanded(
                child: Text(
                  t.title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, color: done ? scheme.outline : null, decoration: done ? TextDecoration.lineThrough : null),
                ),
              ),
              if (t.type.toLowerCase() != 'task') ...[const SizedBox(width: 6), _TypeBadge(t.type)],
              if (widget.change != null) ...[const SizedBox(width: 6), StatusBadge(changeStyle(widget.change!.kind))],
              if (t.assignee.isNotEmpty) ...[const SizedBox(width: 6), Avatar(name: t.assignee, email: '', size: 18)],
            ],
          ),
        ),
      ),
    );
  }
}

class _TypeBadge extends StatelessWidget {
  final String type;
  const _TypeBadge(this.type);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (type.toLowerCase()) {
      'bug' => const Color(0xFFFF6B6B),
      'feature' => const Color(0xFFB57CFF),
      _ => scheme.outline,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(4)),
      child: Text(
        type,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}

class _TicketDetail extends StatefulWidget {
  final RepoController c;
  final Ticket ticket;
  final RepoActions actions;
  final List<MenuAction> Function() menu;
  const _TicketDetail({super.key, required this.c, required this.ticket, required this.actions, required this.menu});

  @override
  State<_TicketDetail> createState() => _TicketDetailState();
}

class _TicketDetailState extends State<_TicketDetail> {
  final _comment = TextEditingController();

  @override
  void initState() {
    super.initState();
    // The first ticket of a tracker's list is shown without having been clicked: get its description too.
    if (!widget.ticket.detailed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.c.selectTicket(widget.ticket);
      });
    }
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _addComment() async {
    final text = _comment.text.trim();
    if (text.isEmpty) return;
    _comment.clear();
    setState(() {});
    await widget.actions.addTicketComment(widget.ticket, text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = widget.c, t = widget.ticket, actions = widget.actions;
    final st = ticketStatusStyle(t.status);
    final dim = TextStyle(fontSize: 12.5, color: scheme.outline);
    final branches = c.branchesFor(t);
    final onBranch = branches.any((r) => r.isCurrent);
    InlineSpan spans(String s) => ticketSpans(c, s);

    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Text(
        title,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, letterSpacing: 0.4, color: scheme.outline),
      ),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 12, 14, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // The statuses a ticket can move to depend on the tracker, so they are asked for on the click.
              Builder(
                builder: (context) => Tooltip(
                  message: 'Change status',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(7),
                    onTap: () {
                      final box = context.findRenderObject() as RenderBox;
                      actions.pickTicketStatus(t, box.localToGlobal(Offset(0, box.size.height)));
                    },
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                      decoration: BoxDecoration(
                        color: st.color.withValues(alpha: 0.15),
                        border: Border.all(color: st.color.withValues(alpha: 0.55)),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(st.icon, size: 15, color: st.color),
                          const SizedBox(width: 6),
                          Text(t.statusLabel, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                          Icon(Icons.arrow_drop_down, size: 18, color: scheme.outline),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(t.id, style: monoStyle.copyWith(fontSize: 13, color: scheme.outline)),
              if (t.type.toLowerCase() != 'task') ...[const SizedBox(width: 8), _TypeBadge(t.type)],
              const Spacer(),
              if (t.isOpen)
                Tooltip(
                  message: onBranch
                      ? 'You are on this ticket\'s branch'
                      : branches.isNotEmpty
                      ? 'Check out ${branches.first.name}'
                      : 'Create ${t.branchName} and switch to it',
                  child: FilledButton.tonalIcon(
                    onPressed: onBranch || c.busy != null ? null : () => actions.startWork(t),
                    icon: Icon(branches.isEmpty ? Icons.play_arrow : Icons.login, size: 18),
                    label: Text(onBranch ? 'On its branch' : (branches.isEmpty ? 'Start work' : 'Switch to branch')),
                  ),
                ),
              const SizedBox(width: 4),
              IconButton(tooltip: 'Edit', onPressed: () => actions.editTicket(t), icon: const Icon(Icons.edit_outlined, size: 20)),
              Builder(
                builder: (context) => IconButton(
                  tooltip: 'More',
                  icon: const Icon(Icons.more_vert, size: 20),
                  onPressed: () {
                    final box = context.findRenderObject() as RenderBox;
                    showActionMenu(context, box.localToGlobal(Offset(0, box.size.height)), widget.menu());
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (t.assignee.isNotEmpty)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Avatar(name: t.assignee, email: '', size: 18),
                          const SizedBox(width: 6),
                          Text(t.assignee, style: const TextStyle(fontSize: 12.5)),
                        ],
                      )
                    else
                      Text('Unassigned', style: dim),
                    Tooltip(
                      message: absoluteTime(t.created),
                      child: Text('created ${relativeTime(t.created)}', style: dim),
                    ),
                    if (t.sprint != null)
                      Tooltip(
                        message: t.sprints.length == 1 ? 'Sprint' : 'Sprints: ${t.sprints.map((s) => s.name).join(', ')}',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.directions_run, size: 14, color: scheme.outline),
                            const SizedBox(width: 3),
                            Text(
                              '${t.sprint!.name}${t.sprint!.isActive ? '' : (t.sprint!.state == 'future' ? ' (planned)' : ' (finished)')}',
                              style: dim,
                            ),
                          ],
                        ),
                      ),
                    for (final l in t.labels)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                        decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(9)),
                        child: Text(l, style: const TextStyle(fontSize: 11.5)),
                      ),
                    if (t.path != null) Text(t.path!, style: monoStyle.copyWith(fontSize: 11.5, color: scheme.outline)),
                  ],
                ),
                const SizedBox(height: 14),
                if (!t.detailed)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else if (t.body.isEmpty)
                  Text('No description', style: dim)
                else
                  MarkdownLite(t.body, spans: spans),
              ],
            ),
          ),
          section('BRANCHES AND COMMITS'),
          if (branches.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                runSpacing: 4,
                children: [
                  for (final r in branches)
                    Tooltip(
                      message: 'Show ${r.name} in the log',
                      child: InkWell(
                        onTap: () => c.jumpTo(r.target),
                        child: RefBadge(ref: r),
                      ),
                    ),
                ],
              ),
            ),
          _RelatedCommits(c: c, ticket: t, hasBranches: branches.isNotEmpty),
          section(t.comments.isEmpty ? 'COMMENTS' : 'COMMENTS (${t.comments.length})'),
          SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final cm in t.comments)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Avatar(name: cm.author, email: '', size: 24),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: cm.author,
                                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                    ),
                                    TextSpan(text: '   ${absoluteTime(cm.date)}', style: dim),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 4),
                              MarkdownLite(cm.body, spans: spans),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.enter, control: true): _addComment},
            child: TextField(
              controller: _comment,
              enabled: t.detailed,
              minLines: 2,
              maxLines: 8,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(hintText: 'Add a comment  (Ctrl+Enter)'),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonal(onPressed: _comment.text.trim().isEmpty ? null : _addComment, child: const Text('Comment')),
          ),
        ],
      ),
    );
  }
}

/// The commits whose messages mention a ticket; clicking one shows it in the log.
class _RelatedCommits extends StatefulWidget {
  final RepoController c;
  final Ticket ticket;
  final bool hasBranches;
  const _RelatedCommits({required this.c, required this.ticket, required this.hasBranches});

  @override
  State<_RelatedCommits> createState() => _RelatedCommitsState();
}

class _RelatedCommitsState extends State<_RelatedCommits> {
  Future<List<Commit>>? _commits;
  String _loadedFor = '';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = widget.c;
    // Look again when the history may have changed.
    final key = '${widget.ticket.id}|${c.state.headHash}|${c.refs.length}|${c.commits.firstOrNull?.hash}';
    if (key != _loadedFor) {
      _loadedFor = key;
      _commits = c.commitsFor(widget.ticket).catchError((Object _) => <Commit>[]);
    }
    return FutureBuilder<List<Commit>>(
      future: _commits,
      builder: (context, snap) {
        final commits = snap.data ?? const <Commit>[];
        if (commits.isEmpty) {
          if (widget.hasBranches || snap.connectionState != ConnectionState.done) return const SizedBox.shrink();
          return Text(
            'Nothing yet. A commit whose message mentions ${widget.ticket.id} is listed here, and so is a branch named after it.',
            style: TextStyle(fontSize: 12.5, color: scheme.outline),
          );
        }
        return Column(
          children: [
            for (final commit in commits)
              InkWell(
                onTap: () => c.jumpTo(commit.hash),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Text(commit.hash.substring(0, 7), style: monoStyle.copyWith(fontSize: 12, color: scheme.outline)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(commit.subject, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                      ),
                      const SizedBox(width: 10),
                      Text(commit.authorName, style: TextStyle(fontSize: 12, color: scheme.outline)),
                      const SizedBox(width: 10),
                      Text(relativeTime(commit.authorDate), style: TextStyle(fontSize: 12, color: scheme.outline)),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
