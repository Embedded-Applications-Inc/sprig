import 'models.dart';

enum TicketScope {
  open('Open'),
  mine('Mine'),
  all('All');

  final String label;
  const TicketScope(this.label);
}

/// Which tickets the Tickets view lists. The toolbar's search box sets [text],
/// the left panel the rest.
class TicketFilter {
  final TicketScope scope;

  /// Which sprint's tickets to show: null for all, [runningSprint], [noSprint], or a sprint's id.
  final String? sprint;
  final String text;
  const TicketFilter({this.scope = TicketScope.open, this.sprint, this.text = ''});

  static const runningSprint = '\u0000running';
  static const noSprint = '\u0000none';

  TicketFilter withScope(TicketScope scope) => TicketFilter(scope: scope, sprint: sprint, text: text);
  TicketFilter withSprint(String? sprint) => TicketFilter(scope: scope, sprint: sprint, text: text);
  TicketFilter withText(String text) => TicketFilter(scope: scope, sprint: sprint, text: text);

  /// The sprints [tickets] are or were in: the running one first, then planned ones, then finished ones, newest first.
  static List<TicketSprint> sprintsOf(List<Ticket> tickets) {
    final byId = <String, TicketSprint>{};
    for (final t in tickets) {
      for (final s in t.sprints) {
        byId[s.id] = s;
      }
    }
    int rank(TicketSprint s) => s.isActive ? 0 : (s.state == 'future' ? 1 : 2);
    return byId.values.toList()
      ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : (int.tryParse(b.id) ?? 0).compareTo(int.tryParse(a.id) ?? 0));
  }

  /// This filter without a [sprint] that [sprints] no longer has (after a reload, or another tracker).
  TicketFilter validFor(List<TicketSprint> sprints) {
    final known = switch (sprint) {
      null => true,
      runningSprint => sprints.any((s) => s.isActive),
      noSprint => sprints.isNotEmpty,
      final id => sprints.any((s) => s.id == id),
    };
    return known ? this : withSprint(null);
  }

  /// [me] is the name tickets assigned to the user carry.
  bool matches(Ticket t, {required String me}) {
    if (scope != TicketScope.all && !t.isOpen) return false;
    if (scope == TicketScope.mine && (me.isEmpty || t.assignee.toLowerCase() != me.toLowerCase())) return false;
    final inSprint = switch (sprint) {
      null => true,
      runningSprint => t.sprints.any((s) => s.isActive),
      noSprint => t.sprints.isEmpty,
      final id => t.sprints.any((s) => s.id == id),
    };
    if (!inSprint) return false;
    final q = text.trim().toLowerCase();
    bool has(String s) => s.toLowerCase().contains(q);
    return q.isEmpty || has(t.id) || has(t.title) || has(t.assignee) || has(t.type) || t.labels.any(has) || has(t.body);
  }

  /// The matching tickets: in progress first, then open, then done, newest first in each.
  List<Ticket> apply(List<Ticket> tickets, {required String me}) {
    int rank(Ticket t) => switch (t.status) {
      TicketStatus.inProgress => 0,
      TicketStatus.open => 1,
      TicketStatus.done => 2,
    };
    return tickets.where((t) => matches(t, me: me)).toList()..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b.number.compareTo(a.number));
  }
}
