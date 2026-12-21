import 'models.dart';

/// A status a ticket can move to from where it is.
class TicketTransition {
  /// What the tracker calls the move; for a local ticket, the status it leads to.
  final String id;
  final String name;

  /// Where it leads, for the color and icon.
  final TicketStatus to;
  const TicketTransition({required this.id, required this.name, required this.to});
}

/// Something a tracker could not do, with a message fit to show.
class TicketStoreException implements Exception {
  final String message;

  /// True when the sign-in is missing or was refused, so the settings are where to go.
  final bool needsSignIn;

  /// True when the sign-in was accepted but its token isn't allowed to do this.
  final bool missingScope;

  /// True when the tracker has no such project, or none the user can see.
  final bool noProject;

  /// The HTTP status of the tracker's reply, when the problem was one.
  final int? status;
  TicketStoreException(this.message, {this.needsSignIn = false, this.missingScope = false, this.noProject = false, this.status});

  /// True when the tracker settings are where to put it right: a missing or
  /// refused sign-in, or a project that isn't there.
  bool get needsSettings => needsSignIn || noProject;

  @override
  String toString() => message;
}

/// Where a repository's tickets live: files in the repository, or a tracker such as Jira.
abstract class TicketStore {
  /// Shown in the UI, e.g. "Local" or "Jira".
  String get label;

  /// One line saying where the tickets are, e.g. ".tickets/" or "SPRIG at example.atlassian.net".
  String get place;

  /// True for tickets kept as files in the repository, which are committed like code.
  bool get isLocal;

  /// Matches a ticket id inside a commit message or branch name.
  RegExp get idPattern;

  /// The id as the store writes it, for one that [idPattern] matched.
  String normalizeId(String match);

  /// The name tickets assigned to the user carry, once known; empty before.
  String get userName;

  /// The tracker's id for the user; empty for a local store or before it is known.
  String get userId;

  Future<List<Ticket>> load();

  /// [ticket] with its description and comments, for one that [load] returned without them.
  Future<Ticket> fetch(Ticket ticket);

  /// The types a new ticket can have.
  Future<List<String>> types();

  /// Saves a new ticket and returns it with its id. For a local store the
  /// id's number is above every existing ticket's and above [above].
  Future<Ticket> create(Ticket draft, {int above = 0});

  /// Saves an edited ticket. [previous] is the ticket before the edit; a
  /// tracker sends only what differs from it.
  Future<Ticket> save(Ticket ticket, {Ticket? previous});

  Future<Ticket> addComment(Ticket ticket, String body, {required String author});

  /// The statuses [ticket] can move to.
  Future<List<TicketTransition>> transitions(Ticket ticket);

  Future<Ticket> transition(Ticket ticket, TicketTransition to);

  bool get canDelete;

  Future<void> delete(Ticket ticket);
}
