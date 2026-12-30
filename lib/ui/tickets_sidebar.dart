import 'package:material_ui/material_ui.dart';

import '../repo_controller.dart';
import '../tickets/filter.dart';
import '../tickets/models.dart';
import 'actions.dart';

/// The left panel while the tickets are shown: which tickets to list, and the tracker they are in.
class TicketsSidebar extends StatefulWidget {
  final RepoController c;
  const TicketsSidebar({super.key, required this.c});

  @override
  State<TicketsSidebar> createState() => _TicketsSidebarState();
}

class _TicketsSidebarState extends State<TicketsSidebar> {
  /// Collapsed sections by title. Finished sprints pile up, so they start out hidden.
  final _collapsed = <String>{'Finished sprints'};

  RepoController get c => widget.c;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sprints = TicketFilter.sprintsOf(c.tickets);
    final filter = c.ticketFilter.validFor(sprints);
    final me = c.ticketUser;

    // What each row would list with the other choices as they are. The search text is left out, so the counts hold still while typing.
    int count(TicketFilter f) => c.tickets.where((t) => f.withText('').matches(t, me: me)).length;

    Widget scopeRow(TicketScope s, IconData icon, String tooltip) {
      final f = filter.withScope(s);
      return _FilterRow(
        icon: icon,
        label: s.label,
        count: count(f),
        tooltip: tooltip,
        selected: filter.scope == s,
        onTap: () => c.setTicketFilter(f),
      );
    }

    Widget sprintRow(IconData icon, String label, String? sprint, {String? detail, String? tooltip}) {
      final f = filter.withSprint(sprint);
      return _FilterRow(
        icon: icon,
        label: label,
        detail: detail,
        count: count(f),
        tooltip: tooltip ?? label,
        selected: filter.sprint == sprint,
        onTap: () => c.setTicketFilter(f),
      );
    }

    final running = sprints.where((s) => s.isActive).toList();
    final planned = sprints.where((s) => s.state == 'future').toList();
    final finished = sprints.where((TicketSprint s) => !s.isActive && s.state != 'future').toList();
    final names = running.map((s) => s.name).join(', ');

    return Container(
      color: scheme.surfaceContainerLow,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          _section('Show', [
            scopeRow(TicketScope.open, Icons.radio_button_unchecked, 'Tickets that are open or in progress'),
            scopeRow(TicketScope.mine, Icons.person_outline, 'Open tickets assigned to ${me.isEmpty ? 'you' : me}'),
            scopeRow(TicketScope.all, Icons.list, 'Every ticket, done ones included'),
          ]),
          // Only for a tracker whose tickets are in sprints.
          if (sprints.isNotEmpty) ...[
            _section('Sprints', [
              sprintRow(Icons.all_inclusive, 'All sprints', null),
              if (running.isNotEmpty)
                sprintRow(Icons.directions_run, 'Running sprint', TicketFilter.runningSprint, detail: names, tooltip: 'Running sprint: $names'),
              // With one running sprint the row above is that sprint.
              if (running.length > 1)
                for (final s in running) sprintRow(Icons.directions_run, s.name, s.id),
              for (final s in planned) sprintRow(Icons.event_outlined, s.name, s.id, tooltip: '${s.name} (planned)'),
              sprintRow(Icons.remove_circle_outline, 'Not in a sprint', TicketFilter.noSprint),
            ]),
            if (finished.isNotEmpty)
              _section('Finished sprints', count: finished.length, [
                for (final s in finished) sprintRow(Icons.check_circle_outline, s.name, s.id, tooltip: '${s.name} (finished)'),
              ]),
          ],
          _section(
            'Tracker',
            action: ('Ticket tracker…', Icons.settings_outlined, RepoActions(context, c).trackerSettings),
            [
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 4, 12, 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(c.ticketStore.isLocal ? Icons.folder_outlined : Icons.cloud_outlined, size: 15, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${c.ticketStore.label} · ${c.ticketStore.place}',
                        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> rows, {int? count, (String, IconData, VoidCallback)? action}) {
    final scheme = Theme.of(context).colorScheme;
    final collapsed = _collapsed.contains(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => collapsed ? _collapsed.remove(title) : _collapsed.add(title)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 12, 4),
            child: Row(
              children: [
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18, color: scheme.outline),
                const SizedBox(width: 2),
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
                  ),
                ),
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
                if (count != null) Text('$count', style: TextStyle(fontSize: 11.5, color: scheme.outline)),
              ],
            ),
          ),
        ),
        if (!collapsed) ...rows,
      ],
    );
  }
}

class _FilterRow extends StatelessWidget {
  final IconData icon;
  final String label;

  /// Shown dimmed after the label.
  final String? detail;
  final int count;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;
  const _FilterRow({
    required this.icon,
    required this.label,
    this.detail,
    required this.count,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 900),
      child: Material(
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.5) : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 28,
            child: Row(
              children: [
                const SizedBox(width: 28),
                Icon(icon, size: 15, color: selected ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: label,
                          style: TextStyle(fontWeight: selected ? FontWeight.w700 : null),
                        ),
                        if (detail != null)
                          TextSpan(
                            text: '  $detail',
                            style: TextStyle(fontSize: 12, color: scheme.outline),
                          ),
                      ],
                    ),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 6),
                Text('$count', style: TextStyle(fontSize: 11.5, color: scheme.outline)),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
