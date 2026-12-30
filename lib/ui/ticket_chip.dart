import 'package:material_ui/material_ui.dart';

import '../repo_controller.dart';
import '../tickets/models.dart';

/// The color and icon a ticket status is drawn with.
({Color color, IconData icon}) ticketStatusStyle(TicketStatus s) => switch (s) {
  TicketStatus.open => (color: const Color(0xFF4C8DFF), icon: Icons.radio_button_unchecked),
  TicketStatus.inProgress => (color: const Color(0xFFF2994A), icon: Icons.timelapse),
  TicketStatus.done => (color: const Color(0xFF34C17B), icon: Icons.check_circle),
};

/// A ticket's id in its status color. Hovering shows the title; clicking opens the ticket.
class TicketChip extends StatelessWidget {
  final Ticket ticket;
  final VoidCallback? onTap;

  /// The text to show when it isn't the id as the ticket writes it, e.g. "t-12" from a branch name.
  final String? label;
  const TicketChip({super.key, required this.ticket, this.onTap, this.label});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final st = ticketStatusStyle(ticket.status);
    return Tooltip(
      message: '${ticket.title}\n${ticket.status.label}${ticket.assignee.isEmpty ? '' : ' · ${ticket.assignee}'}',
      child: MouseRegion(
        cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: st.color.withValues(alpha: dark ? 0.2 : 0.13),
              border: Border.all(color: st.color.withValues(alpha: 0.55)),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(st.icon, size: 11, color: st.color),
                const SizedBox(width: 3),
                Text(
                  label ?? ticket.id,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: dark ? st.color : Color.lerp(st.color, Colors.black, 0.35)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [text] with the id of each known ticket drawn as a [TicketChip] that opens it.
InlineSpan ticketSpans(RepoController c, String text) {
  if (c.tickets.isEmpty) return TextSpan(text: text);
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in c.ticketStore.idPattern.allMatches(text)) {
    final t = c.ticketsById[c.ticketStore.normalizeId(m[0]!)];
    if (t == null) continue;
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    spans.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: TicketChip(ticket: t, label: m[0], onTap: () => c.openTicket(t.id)),
      ),
    );
    at = m.end;
  }
  if (spans.isEmpty) return TextSpan(text: text);
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return TextSpan(children: spans);
}
