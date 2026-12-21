/// Tickets as Sprig sees them, whichever tracker they come from.
library;

enum TicketStatus {
  open('open', 'Open'),
  inProgress('in-progress', 'In progress'),
  done('done', 'Done');

  /// How the status is written in a ticket file.
  final String wire;
  final String label;
  const TicketStatus(this.wire, this.label);

  /// Reads a status as people write it: "In Progress", "in_progress", "closed"…
  static TicketStatus parse(String s) {
    final v = s.trim().toLowerCase().replaceAll(RegExp(r'[\s_]+'), '-');
    return switch (v) {
      'in-progress' || 'inprogress' || 'doing' || 'started' => inProgress,
      'done' || 'closed' || 'resolved' || 'fixed' => done,
      _ => open,
    };
  }
}

class TicketComment {
  final String author;
  final DateTime date;
  final String body;
  const TicketComment({required this.author, required this.date, required this.body});
}

class Ticket {
  /// The key people write in commit messages and branch names, e.g. "T-12".
  final String id;
  final String title;
  final TicketStatus status;

  /// "task", "bug", "feature" or anything else typed into the file.
  final String type;
  final String assignee;
  final List<String> labels;
  final DateTime created;

  /// Markdown.
  final String body;
  final List<TicketComment> comments;

  /// Fields of the file that Sprig doesn't know, kept as written so saving doesn't drop them.
  final Map<String, String> extra;

  /// Where the ticket is stored, relative to the repository root with forward
  /// slashes; null for a ticket that hasn't been saved yet or isn't a file.
  final String? path;

  /// The status as the tracker names it ("In Review"), when that says more than [status].
  final String? statusName;

  /// The tracker's id for the assignee (a Jira account id); empty when unassigned or for a local ticket.
  final String assigneeId;

  /// The ticket's page in the tracker, for one that has a web page.
  final String? url;

  /// False for a ticket from a tracker's list that came without its description and comments.
  final bool detailed;

  /// False when the tracker's description has formatting that [body] can't
  /// hold (a table, an image), so saving [body] back would lose it.
  final bool bodyEditable;

  const Ticket({
    required this.id,
    required this.title,
    this.status = TicketStatus.open,
    this.type = 'task',
    this.assignee = '',
    this.labels = const [],
    required this.created,
    this.body = '',
    this.comments = const [],
    this.extra = const {},
    this.path,
    this.statusName,
    this.assigneeId = '',
    this.url,
    this.detailed = true,
    this.bodyEditable = true,
  });

  static const types = ['task', 'bug', 'feature'];

  bool get isOpen => status != TicketStatus.done;

  String get statusLabel => statusName ?? status.label;

  /// What identifies the ticket in a list: its file for a local one, else its id.
  String get key => path ?? id;

  bool get isBug => type.toLowerCase() == 'bug';

  /// The number in the id ("T-12" → 12), for sorting and for picking the next id.
  int get number => int.tryParse(RegExp(r'(\d+)$').firstMatch(id)?[1] ?? '') ?? 0;

  Ticket copyWith({
    String? id,
    String? title,
    TicketStatus? status,
    String? type,
    String? assignee,
    String? assigneeId,
    List<String>? labels,
    String? body,
    List<TicketComment>? comments,
    String? path,
  }) => Ticket(
    id: id ?? this.id,
    title: title ?? this.title,
    status: status ?? this.status,
    type: type ?? this.type,
    assignee: assignee ?? this.assignee,
    labels: labels ?? this.labels,
    created: created,
    body: body ?? this.body,
    comments: comments ?? this.comments,
    extra: extra,
    path: path ?? this.path,
    // A changed status no longer has the tracker's name for the old one.
    statusName: status == null || status == this.status ? statusName : null,
    assigneeId: assigneeId ?? this.assigneeId,
    url: url,
    detailed: detailed,
    bodyEditable: bodyEditable,
  );

  /// This ticket as a tracker's list has it now, keeping the description and
  /// comments already fetched for [was], until they are fetched again.
  Ticket withDetailsFrom(Ticket was) => Ticket(
    id: id,
    title: title,
    status: status,
    type: type,
    assignee: assignee,
    labels: labels,
    created: created,
    body: was.body,
    comments: was.comments,
    extra: extra,
    path: path,
    statusName: statusName,
    assigneeId: assigneeId,
    url: url,
    detailed: was.detailed,
    bodyEditable: was.bodyEditable,
  );

  /// The branch to work on this ticket in: `feature/T-12-fix-the-thing`, or
  /// `bugfix/…` for a bug.
  String get branchName => '${isBug ? 'bugfix' : 'feature'}/$id${slug.isEmpty ? '' : '-$slug'}';

  /// The title as it appears in file and branch names: lower case, words joined with "-".
  String get slug => slugify(title);
}

String slugify(String text, {int maxLength = 40}) {
  var s = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  if (s.length > maxLength) s = s.substring(0, maxLength).replaceAll(RegExp(r'-+[^-]*$'), '');
  return s;
}
