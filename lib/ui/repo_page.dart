import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'commit_list.dart';
import 'details_panel.dart';
import 'menus.dart';
import 'notes_dialog.dart';
import 'release_dialog.dart';
import 'sidebar.dart';
import 'split.dart';
import 'search_options.dart';
import 'tickets_sidebar.dart';
import 'tickets_view.dart';
import 'view_menu.dart';

class FetchIntent extends Intent {
  const FetchIntent();
}

class PullIntent extends Intent {
  const PullIntent();
}

class PushIntent extends Intent {
  const PushIntent();
}

class CommitIntent extends Intent {
  const CommitIntent();
}

class RefreshIntent extends Intent {
  const RefreshIntent();
}

class SearchIntent extends Intent {
  const SearchIntent();
}

/// Switches between the log and the tickets.
class ShowTicketsIntent extends Intent {
  final bool show;
  const ShowTicketsIntent(this.show);
}

class NotesIntent extends Intent {
  const NotesIntent();
}

/// One repository: its log (Git mode) or its tickets (Tickets mode). The
/// toolbar and the left panel show what belongs to the mode.
class RepoPage extends StatefulWidget {
  final RepoController c;

  /// Rows each sidebar section shows before scrolling; 0 shows every row.
  final int sidebarMaxRows;
  const RepoPage({super.key, required this.c, required this.sidebarMaxRows});

  @override
  State<RepoPage> createState() => _RepoPageState();
}

class _RepoPageState extends State<RepoPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  late final _ticketSearch = TextEditingController(text: c.ticketFilter.text);
  final _ticketSearchFocus = FocusNode();

  /// Lets the diff keep its scroll position when it moves in and out of full view.
  final _diffKey = GlobalKey();

  RepoController get c => widget.c;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _ticketSearch.dispose();
    _ticketSearchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final actions = RepoActions(context, c);
        final full = c.diffFull && !c.showTickets;
        return Shortcuts(
          shortcuts: {
            const SingleActivator(LogicalKeyboardKey.f5): const RefreshIntent(),
            const SingleActivator(LogicalKeyboardKey.keyR, control: true): const RefreshIntent(),
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): const SearchIntent(),
            const SingleActivator(LogicalKeyboardKey.digit1, control: true): const ShowTicketsIntent(false),
            const SingleActivator(LogicalKeyboardKey.digit2, control: true): const ShowTicketsIntent(true),
            const SingleActivator(LogicalKeyboardKey.digit3, control: true): const NotesIntent(),
            // Without their buttons on screen these would act unseen.
            if (!c.showTickets) ...{
              const SingleActivator(LogicalKeyboardKey.keyK, control: true): const CommitIntent(),
              const SingleActivator(LogicalKeyboardKey.keyK, control: true, shift: true): const PushIntent(),
              const SingleActivator(LogicalKeyboardKey.keyT, control: true): const PullIntent(),
              const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): const FetchIntent(),
            },
          },
          child: Actions(
            actions: {
              RefreshIntent: CallbackAction<RefreshIntent>(onInvoke: (_) => _refresh()),
              ShowTicketsIntent: CallbackAction<ShowTicketsIntent>(onInvoke: (i) => _show(tickets: i.show)),
              NotesIntent: CallbackAction<NotesIntent>(onInvoke: (_) => NotesDialog.show(context, c)),
              SearchIntent: CallbackAction<SearchIntent>(onInvoke: (_) => _focusSearch()),
              CommitIntent: CallbackAction<CommitIntent>(onInvoke: (_) => actions.commit()),
              PushIntent: CallbackAction<PushIntent>(onInvoke: (_) => actions.push()),
              PullIntent: CallbackAction<PullIntent>(onInvoke: (_) => actions.pull()),
              FetchIntent: CallbackAction<FetchIntent>(onInvoke: (_) => actions.fetch()),
            },
            child: FocusScope(
              autofocus: true,
              child: Stack(
                children: [
                  Offstage(
                    offstage: full,
                    child: Column(
                      children: [
                        _toolbar(context, actions),
                        const Divider(),
                        if (c.state.operation != null) _operationBanner(context, actions),
                        Expanded(
                          child: SplitPane(
                            axis: Axis.horizontal,
                            initial: 0.17,
                            minFirst: 160,
                            minSecond: 500,
                            // Both modes stay built, so the log keeps its scroll position and pane sizes while the tickets are shown.
                            first: IndexedStack(
                              index: c.showTickets ? 1 : 0,
                              sizing: StackFit.expand,
                              children: [
                                Sidebar(c: c, maxRows: widget.sidebarMaxRows),
                                TicketsSidebar(c: c),
                              ],
                            ),
                            second: IndexedStack(
                              index: c.showTickets ? 1 : 0,
                              children: [
                                SplitPane(
                                  axis: Axis.vertical,
                                  initial: 0.52,
                                  minFirst: 120,
                                  minSecond: 160,
                                  first: CommitList(c: c),
                                  second: SplitPane(
                                    axis: Axis.horizontal,
                                    initial: 0.36,
                                    minFirst: 260,
                                    minSecond: 300,
                                    first: DetailsPanel(c: c),
                                    second: full ? const SizedBox() : DiffPane(key: _diffKey, c: c),
                                  ),
                                ),
                                TicketsView(c: c),
                              ],
                            ),
                          ),
                        ),
                        const Divider(),
                        _statusBar(context),
                      ],
                    ),
                  ),
                  if (full) _fullDiff(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The diff over the whole page. It has its own focus scope, so that closing it gives the focus back.
  Widget _fullDiff() => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () => c.setDiffFull(false),
      const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () => c.stepFile(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () => c.stepFile(1),
    },
    child: FocusScope(
      autofocus: true,
      child: DiffPane(key: _diffKey, c: c),
    ),
  );

  void _focusSearch() {
    c.setDiffFull(false);
    (c.showTickets ? _ticketSearchFocus : _searchFocus).requestFocus();
  }

  void _show({required bool tickets}) {
    if (tickets != c.showTickets) c.setShowTickets(tickets);
  }

  Future<void> _refresh() => c.showTickets ? c.refreshTickets() : c.refresh();

  /// Git | Tickets. The mode that isn't shown has a badge when something waits there.
  Widget _modeSwitch({required bool compact}) {
    ButtonSegment<bool> segment(bool tickets, IconData icon, String label, String tip, int count) => ButtonSegment(
      value: tickets,
      tooltip: tip,
      icon: Badge(isLabelVisible: count > 0, label: Text('$count'), child: Icon(icon, size: 18)),
      label: compact ? null : Text(label),
    );
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity(horizontal: -2, vertical: -2)),
      segments: [
        segment(false, Icons.account_tree_outlined, 'Git', 'Log, branches and changes (Ctrl+1)', c.showTickets ? c.workingChanges.length : 0),
        segment(true, Icons.task_alt, 'Tickets', 'This repository\'s tickets (Ctrl+2)', c.openTicketCount),
      ],
      selected: {c.showTickets},
      onSelectionChanged: (s) => _show(tickets: s.first),
    );
  }

  Widget _toolbar(BuildContext context, RepoActions actions) {
    final scheme = Theme.of(context).colorScheme;
    final b = c.currentBranchRef;
    final busy = c.busy != null;
    // Narrow windows drop the button labels so the toolbar never overflows. Git mode has far more buttons, but
    // the switch looks the same in both modes so that it stays put when clicked.
    final winW = MediaQuery.sizeOf(context).width;
    final compactSwitch = winW < 1000;
    final compact = c.showTickets ? compactSwitch : winW < 1440;
    final branchWidth = c.showTickets ? (winW - 740).clamp(100.0, 320.0) : (winW - (compact ? 940 : 1410)).clamp(compact ? 60.0 : 100.0, compact ? 200.0 : 320.0);
    final branch = c.state.currentBranch ?? 'detached @ ${c.state.headHash.isEmpty ? '—' : c.state.headHash.substring(0, 7)}';
    final refreshing = c.loading || (c.showTickets && c.ticketsLoading);
    // [menu] holds the button's less common variants, shown on right-click.
    Widget tool(IconData icon, String label, String tip, VoidCallback? onTap, {int? badge, List<MenuAction>? menu}) => Tooltip(
      message: tip,
      child: GestureDetector(
        onSecondaryTapUp: busy || menu == null ? null : (d) => showActionMenu(context, d.globalPosition, menu),
        child: TextButton(
          onPressed: busy ? null : onTap,
          style: TextButton.styleFrom(minimumSize: const Size(40, 40), padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Badge(isLabelVisible: badge != null && badge > 0, label: Text('${badge ?? 0}'), child: Icon(icon, size: 19)),
              if (!compact) ...[const SizedBox(width: 6), Text(label)],
            ],
          ),
        ),
      ),
    );

    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          _modeSwitch(compact: compactSwitch),
          const SizedBox(width: 10),
          // Current branch chip
          Tooltip(
            message: '$branch\n${b?.upstream == null ? 'No upstream' : 'Tracking ${b!.upstream}'}',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(8)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(c.state.currentBranch == null ? Icons.my_location : Icons.call_split, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: branchWidth),
                    child: Text(
                      branch,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onPrimaryContainer),
                    ),
                  ),
                  if (b != null && (b.ahead > 0 || b.behind > 0)) ...[
                    const SizedBox(width: 8),
                    Text(
                      [if (b.ahead > 0) '↑${b.ahead}', if (b.behind > 0) '↓${b.behind}'].join(' '),
                      style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700, fontSize: 12.5),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          const VerticalDivider(indent: 12, endIndent: 12),
          if (c.showTickets)
            tool(Icons.add, 'New ticket', 'Write a new ticket', actions.newTicket)
          else ...[
            tool(Icons.sync, 'Fetch', 'Fetch all remotes (Ctrl+Shift+T)', actions.fetch),
            tool(Icons.download, 'Pull', 'Pull from upstream (Ctrl+T)', actions.pull, badge: b?.behind),
            tool(
              Icons.upload,
              'Push',
              'Push current branch (Ctrl+Shift+K)\nRight-click to force push',
              actions.push,
              badge: b?.ahead,
              menu: forcePushMenu(actions),
            ),
            const VerticalDivider(indent: 12, endIndent: 12),
            tool(
              Icons.check_circle_outline,
              'Commit',
              'Commit changes (Ctrl+K)\nRight-click to amend the last commit',
              actions.commit,
              badge: c.workingChanges.length,
              menu: [MenuAction('Amend last commit…', icon: Icons.edit_outlined, onTap: () => actions.commit(amend: true))],
            ),
            tool(Icons.inventory_2_outlined, 'Stash', 'Stash local changes', actions.stash),
            tool(Icons.call_split, 'Branch', 'Create a branch at HEAD', () => actions.createBranch('HEAD', c.state.currentBranch ?? 'HEAD')),
          ],
          if (c.hasRelease) ...[
            const VerticalDivider(indent: 12, endIndent: 12),
            tool(
              Icons.rocket_launch_outlined,
              'Build',
              c.unreleased == null
                  ? 'Build and deploy a release or an incremental build'
                  : 'Build and deploy a release or an incremental build (${c.unreleased} commits since the last release)',
              () => showReleaseDialog(context, c),
              badge: c.unreleased,
            ),
          ],
          if (c.showTickets)
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: winW < 1450 ? 250 : 320),
                  child: TextField(
                    key: const ValueKey('ticket search'),
                    controller: _ticketSearch,
                    focusNode: _ticketSearchFocus,
                    onChanged: (v) => c.setTicketFilter(c.ticketFilter.withText(v)),
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Search tickets  (Ctrl+F)',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      prefixIconConstraints: const BoxConstraints(minWidth: 34),
                      suffixIcon: c.ticketFilter.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () {
                                _ticketSearch.clear();
                                c.setTicketFilter(c.ticketFilter.withText(''));
                              },
                            ),
                    ),
                  ),
                ),
              ),
            )
          else ...[
            // The search box is the first to give way when the window is too narrow for everything.
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: winW < 1450 ? 250 : 320),
                  child: TextField(
                    key: const ValueKey('log search'),
                    controller: _search,
                    focusNode: _searchFocus,
                    onChanged: c.setFilter,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Search message, author, hash, ref  (Ctrl+F)',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      prefixIconConstraints: const BoxConstraints(minWidth: 34),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (c.pathSearching)
                            const Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
                            ),
                          if (c.filterError != null)
                            Tooltip(
                              message: 'Invalid regex: ${c.filterError}',
                              child: Icon(Icons.error_outline, size: 16, color: Theme.of(context).colorScheme.error),
                            ),
                          if (c.filter.isNotEmpty)
                            IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () {
                                _search.clear();
                                c.setFilter('');
                              },
                            ),
                          SearchOptionsButton(c: c),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            BranchViewButton(c: c, labelWidth: winW < 1250 ? 0 : (winW < 1600 ? 100 : 160)),
            const SizedBox(width: 4),
            IconButton(tooltip: 'Reflog — recover lost commits', onPressed: actions.reflog, icon: const Icon(Icons.restore_page_outlined)),
          ],
          IconButton(
            tooltip: 'Notes — this repository\'s TODO.md (Ctrl+3)',
            onPressed: () => NotesDialog.show(context, c),
            icon: const Icon(Icons.sticky_note_2_outlined),
          ),
          IconButton(
            tooltip: 'Refresh (F5)',
            onPressed: refreshing ? null : _refresh,
            icon: refreshing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }

  Widget _operationBanner(BuildContext context, RepoActions actions) {
    final scheme = Theme.of(context).colorScheme;
    final conflicts = c.workingChanges.where((f) => f.kind == ChangeKind.conflicted).length;
    return Container(
      color: scheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: scheme.onTertiaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${c.state.operation} in progress${conflicts > 0 ? ' — $conflicts conflicted file${conflicts == 1 ? '' : 's'}. Resolve them from the file list, then ${c.state.operation == 'MERGING' ? 'commit' : 'continue'}.' : (c.state.operation == 'MERGING' ? ' — commit to finish.' : ' — continue when ready.')}',
              style: TextStyle(color: scheme.onTertiaryContainer),
            ),
          ),
          if (c.state.operation == 'MERGING')
            TextButton(onPressed: actions.commit, child: const Text('Commit…'))
          else
            TextButton(onPressed: conflicts > 0 ? null : actions.continueOperation, child: const Text('Continue')),
          TextButton(
            onPressed: actions.abortOperation,
            child: Text('Abort', style: TextStyle(color: scheme.error)),
          ),
        ],
      ),
    );
  }

  Widget _statusBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(fontSize: 12, color: scheme.outline);
    final shown = c.filter.isEmpty ? c.commits.length : c.visible.length;
    return SizedBox(
      height: 26,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            if (c.busy != null) ...[
              const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
              const SizedBox(width: 8),
              Text('${c.busy}…', style: style),
            ] else
              Text(c.repo.path, style: style),
            const Spacer(),
            if (c.showTickets)
              Text('${c.shownTickets.length} of ${c.tickets.length} tickets shown', style: style)
            else ...[
              Text('$shown commits${c.hasMore ? '+' : ''}', style: style),
              const SizedBox(width: 16),
              Text('${c.refs.where((r) => r.kind.name == 'localBranch').length} branches', style: style),
            ],
          ],
        ),
      ),
    );
  }
}
