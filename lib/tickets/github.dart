import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'store.dart';

/// A token for GitHub, and where it came from.
class GitHubSignIn {
  final String token;

  /// True for the sign-in git has, false for a token pasted into Sprig.
  final bool fromGit;
  const GitHubSignIn(this.token, {this.fromGit = false});
}

/// Calls the GitHub REST API.
///
/// Reading a public repository needs no sign-in. With one, every request
/// carries it: some helpers hand out tokens that last only hours, so it is
/// asked for again now and then, and when GitHub refuses it.
class GitHubClient {
  static const host = 'github.com';
  static const defaultApi = 'https://api.github.com';

  /// Finds the user's sign-in; null when there is none.
  final Future<GitHubSignIn?> Function() signIn;

  /// The API's address; tests point it at their own server. It is never taken
  /// from the repository, where someone else could aim it (and so the token) at their server.
  final String api;
  GitHubClient(this.signIn, {this.api = defaultApi});

  /// How long a sign-in is used before it is asked for again; shorter when there was none, as the user may be signing in.
  static const _keepFor = Duration(minutes: 5);
  static const _keepNoneFor = Duration(seconds: 20);
  Future<GitHubSignIn?>? _current;
  bool _none = false;
  DateTime _askedAt = DateTime(0);

  /// A token GitHub refused, not to be sent again.
  String? _refused;

  /// True when GitHub refused the sign-in that was found.
  bool get signInRefused => _refused != null;

  /// The sign-in requests are made with; null when there is none that works.
  Future<GitHubSignIn?> currentSignIn({bool again = false}) async {
    if (again || _current == null || DateTime.now().difference(_askedAt) > (_none ? _keepNoneFor : _keepFor)) {
      _askedAt = DateTime.now();
      _current = signIn();
    }
    final found = await _current;
    _none = found == null;
    return found == null || found.token.isEmpty || found.token == _refused ? null : found;
  }

  /// Looks for the sign-in anew on the next request, for when the user has changed it.
  void forgetSignIn() {
    _current = null;
    _refused = null;
  }

  /// Sends a request and returns the decoded JSON reply (null for an empty one).
  /// Throws [TicketStoreException] with a message fit to show.
  Future<dynamic> send(String method, String path, {Object? body, Map<String, String>? query}) async {
    final reading = method == 'GET';
    var by = await currentSignIn();
    if (by == null && !reading) throw needsSignIn();
    try {
      return await _request(method, path, by, body: body, query: query);
    } on TicketStoreException catch (e) {
      if (by == null || e.status != 401) rethrow;
      // The token has expired or was revoked. The helper may have a newer one.
      final old = by.token;
      by = await currentSignIn(again: true);
      if (by != null && by.token != old) {
        try {
          return await _request(method, path, by, body: body, query: query);
        } on TicketStoreException catch (e) {
          if (e.status != 401) rethrow;
        }
      }
      _refused = by?.token ?? old;
      // A public repository can be read all the same.
      if (reading) return _request(method, path, null, query: query);
      throw needsSignIn();
    }
  }

  TicketStoreException needsSignIn() => TicketStoreException(
    signInRefused
        ? "GitHub didn't accept the sign-in Sprig has: it may have expired. Sign in again in the tracker settings."
        : 'Sign in to GitHub to create or change issues. Open the tracker settings to do that.',
    needsSignIn: true,
  );

  Future<dynamic> _request(String method, String path, GitHubSignIn? by, {Object? body, Map<String, String>? query}) async {
    final uri = Uri.parse('$api$path').replace(queryParameters: query);
    // The token goes in every request, so never send it unencrypted (a local test server aside).
    if (uri.scheme != 'https' && !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host)) {
      throw TicketStoreException('Sprig only talks to GitHub over https.');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl(method, uri);
      req.headers.set('accept', 'application/vnd.github+json');
      req.headers.set('x-github-api-version', '2022-11-28');
      // GitHub refuses requests that don't name the program making them.
      req.headers.set('user-agent', 'Sprig');
      if (by != null) req.headers.set('authorization', 'Bearer ${by.token}');
      if (body != null) {
        req.headers.set('content-type', 'application/json; charset=utf-8');
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close().timeout(const Duration(seconds: 45));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 45));
      Object? json;
      try {
        json = text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        json = null;
      }
      if (res.statusCode >= 200 && res.statusCode < 300) return json;
      throw _problem(res, json, signedIn: by != null);
    } on TimeoutException {
      throw TicketStoreException('GitHub took too long to answer.');
    } on SocketException catch (e) {
      throw TicketStoreException("Couldn't reach GitHub: ${e.osError?.message ?? e.message}");
    } on HandshakeException catch (e) {
      throw TicketStoreException("Couldn't make a secure connection to GitHub: ${e.message}");
    } on HttpException catch (e) {
      throw TicketStoreException("Couldn't reach GitHub: ${e.message}");
    } finally {
      client.close(force: true);
    }
  }

  static TicketStoreException _problem(HttpClientResponse res, Object? json, {required bool signedIn}) {
    final status = res.statusCode;
    final said = json is Map ? '${json['message'] ?? ''}'.trim() : '';
    if ((status == 403 || status == 429) && (res.headers.value('x-ratelimit-remaining') == '0' || said.toLowerCase().contains('rate limit'))) {
      final reset = int.tryParse(res.headers.value('x-ratelimit-reset') ?? '');
      final at = reset == null ? null : DateTime.fromMillisecondsSinceEpoch(reset * 1000);
      final when = at == null ? 'in a while' : 'after ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
      return TicketStoreException(
        signedIn
            ? 'GitHub is limiting requests right now. Try again $when.'
            : 'GitHub allows only a few requests an hour without a sign-in. Sign in in the tracker settings, or try again $when.',
        needsSignIn: !signedIn,
        status: status,
      );
    }
    // The token itself is fine but wasn't given permission for this, or not for this organization.
    final scope = status == 403 && (said.contains('not accessible by') || said.contains('SAML') || said.contains('OAuth App access'));
    return TicketStoreException(
      switch (status) {
        401 => "GitHub didn't accept the sign-in.",
        403 when scope => 'The GitHub sign-in isn\'t allowed to do that here: $said',
        403 => 'GitHub says you are not allowed to do that${said.isEmpty ? '' : ': $said'}',
        404 => "GitHub couldn't find that.",
        301 || 307 || 308 => 'The repository has moved on GitHub. Enter its new name in the tracker settings.',
        410 => 'Issues are turned off for this repository. Turn them on in its settings on GitHub.',
        422 => 'GitHub didn\'t accept that${said.isEmpty ? '' : ': $said'}',
        _ => said.isEmpty ? 'GitHub returned $status.' : said,
      },
      needsSignIn: status == 401 || scope,
      missingScope: scope,
      noProject: const {301, 307, 308}.contains(status),
      status: status,
    );
  }
}

/// The issues of one GitHub repository.
///
/// GitHub's issues are only open or closed and have no type of their own in
/// every repository, so labels say the rest: [inProgressLabel] for an issue
/// being worked on, "bug" and "enhancement" for its type.
class GitHubTicketStore implements TicketStore {
  final GitHubClient client;

  /// "owner/name".
  final String repo;

  /// Issues to a page; the most GitHub gives, but tests ask for fewer.
  final int pageSize;
  GitHubTicketStore(this.client, this.repo, {this.pageSize = 100});

  static const inProgressLabel = 'in progress';

  /// Pages of open issues fetched at most, on top of the most recently updated issues.
  static const _maxOpenPages = 5;

  /// Where [Ticket.extra] keeps an issue's own type, which organizations can give their issues.
  static const _issueType = 'issueType';

  static bool _isInProgress(String label) =>
      label.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), ' ').replaceFirst(RegExp(r'^status ?[:/] ?'), '') == 'in progress';

  /// The type a label stands for, or null for any other label.
  static String? _typeOfLabel(String label) => switch (label.toLowerCase()) {
    'bug' => 'bug',
    'enhancement' || 'feature' => 'feature',
    _ => null,
  };

  static String? _labelOfType(String type) => switch (type.toLowerCase()) {
    'bug' => 'bug',
    'feature' => 'enhancement',
    _ => null,
  };

  @override
  String get label => 'GitHub';

  @override
  String get place => repo;

  @override
  bool get isLocal => false;

  /// "#12" in text, and the number after "feature/" or "bugfix/" in a branch
  /// name. Not "owner/other#12", which is another repository's, and not "pull
  /// request #12": here that is never an issue, and in a history that came from
  /// another host it is a number from there.
  static final _ids = RegExp(
    r'(?<![A-Za-z0-9_/&#.-])(?<!pull request )#\d+(?![A-Za-z0-9_])|(?<=\b(?:feature|bugfix)/)\d+(?![A-Za-z0-9_])',
    caseSensitive: false,
  );

  @override
  RegExp get idPattern => _ids;

  @override
  String normalizeId(String match) => match.startsWith('#') ? match : '#$match';

  @override
  String userName = '';

  @override
  String userId = '';

  @override
  bool get canDelete => false;

  /// Starts over with whatever sign-in there is now.
  void forgetSignIn() {
    client.forgetSignIn();
    userId = userName = '';
  }

  /// Who is signed in, or '' when nobody is.
  Future<String> whoAmI() async {
    if (await client.currentSignIn() == null) return userId = userName = '';
    final me = await client.send('GET', '/user') as Map;
    return userId = userName = '${me['login'] ?? ''}';
  }

  /// The repository as GitHub describes it, or what to do about one that can't be found.
  Future<Map> repository() => _found(() async => await client.send('GET', '/repos/$repo') as Map);

  /// Explains a 404: GitHub gives the same answer for a repository that isn't there and one the user can't see.
  Future<T> _found<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on TicketStoreException catch (e) {
      if (e.status != 404) rethrow;
      final signedIn = await client.currentSignIn() != null;
      throw TicketStoreException(
        signedIn
            ? 'There is no repository $repo on GitHub, or your sign-in can\'t see it.'
            : 'There is no public repository $repo on GitHub. If it is private, sign in first.',
        noProject: true,
        needsSignIn: !signedIn,
        status: 404,
      );
    }
  }

  Future<List<Map>> _issues(String state, int page) async => [
    ...(await client.send(
              'GET',
              '/repos/$repo/issues',
              query: {
                'state': state,
                'sort': 'updated',
                'direction': 'desc',
                'per_page': '$pageSize',
                'page': '$page',
              },
            )
            as List)
        .cast<Map>(),
  ];

  @override
  Future<List<Ticket>> load() async {
    if (userId.isEmpty) {
      try {
        await whoAmI();
      } on TicketStoreException catch (e) {
        // Only "assigned to me" needs the name; a public repository's issues can be read without.
        if (e.status == null) rethrow;
      }
    }
    final byNumber = <int, Map>{};
    void add(List<Map> page) {
      for (final i in page) {
        // GitHub lists pull requests as issues too.
        if (i['pull_request'] == null) byNumber.putIfAbsent(i['number'] as int, () => i);
      }
    }

    final recent = await _found(() => _issues('all', 1));
    add(recent);
    // A bigger repository: the open issues matter however long ago they were updated.
    if (recent.length >= pageSize) {
      for (var n = 1; n <= _maxOpenPages; n++) {
        final page = await _issues('open', n);
        add(page);
        if (page.length < pageSize) break;
      }
    }
    return [for (final i in byNumber.values) _ticket(i)];
  }

  static String _number(Ticket t) => '${t.number}';

  Future<Map> _issue(Ticket t) async => await client.send('GET', '/repos/$repo/issues/${_number(t)}') as Map;

  @override
  Future<Ticket> fetch(Ticket ticket) async => _withComments(await _issue(ticket));

  Future<Ticket> _withComments(Map issue) async {
    final comments = <TicketComment>[];
    if ((issue['comments'] as int? ?? 0) > 0) {
      for (var n = 1; ; n++) {
        final page = await client.send('GET', '/repos/$repo/issues/${issue['number']}/comments', query: {'per_page': '$pageSize', 'page': '$n'}) as List;
        for (final c in page.cast<Map>()) {
          comments.add(TicketComment(author: _login(c['user']), date: _date(c['created_at']), body: _text(c['body'])));
        }
        if (page.length < pageSize) break;
      }
    }
    return _ticket(issue, comments: comments);
  }

  static List<String> _labels(Map issue) => [
    for (final l in issue['labels'] as List? ?? const []) l is Map ? '${l['name']}' : '$l',
  ];

  static List<String> _assignees(Map issue) => [for (final a in issue['assignees'] as List? ?? const []) _login(a)];

  /// The issue as a ticket. Without [comments] it counts as complete only if it has none.
  Ticket _ticket(Map issue, {List<TicketComment>? comments}) {
    final labels = _labels(issue);
    final closed = issue['state'] == 'closed';
    final ownType = (issue['type'] as Map?)?['name'] as String?;
    return Ticket(
      id: '#${issue['number']}',
      title: '${issue['title'] ?? ''}',
      status: closed
          ? TicketStatus.done
          : labels.any(_isInProgress)
          ? TicketStatus.inProgress
          : TicketStatus.open,
      statusName: !closed ? null : (issue['state_reason'] == 'not_planned' ? 'Closed as not planned' : 'Closed'),
      type: labels.map(_typeOfLabel).nonNulls.firstOrNull ?? _typeOfLabel(ownType ?? '') ?? 'task',
      assignee: _assignees(issue).firstOrNull ?? '',
      assigneeId: _assignees(issue).firstOrNull ?? '',
      labels: [
        for (final l in labels)
          if (!_isInProgress(l) && _typeOfLabel(l) == null) l,
      ],
      created: _date(issue['created_at']),
      body: _text(issue['body']),
      comments: comments ?? const [],
      extra: {_issueType: ?ownType},
      url: '${issue['html_url'] ?? 'https://${GitHubClient.host}/$repo/issues/${issue['number']}'}',
      detailed: comments != null || (issue['comments'] as int? ?? 0) == 0,
    );
  }

  /// A deleted account has no user.
  static String _login(Object? user) => user is Map ? '${user['login'] ?? ''}' : 'ghost';

  static String _text(Object? s) => '${s ?? ''}'.replaceAll('\r\n', '\n').trim();

  static DateTime _date(Object? s) => (DateTime.tryParse('${s ?? ''}') ?? DateTime(1970)).toLocal();

  /// The types a new ticket can have. Asked for before a ticket is written, so a missing sign-in is said now, not after.
  @override
  Future<List<String>> types() async {
    await _requireSignIn();
    return Ticket.types;
  }

  Future<void> _requireSignIn() async {
    if (await client.currentSignIn() == null) throw client.needsSignIn();
    if (userId.isEmpty) await whoAmI();
  }

  @override
  Future<Ticket> create(Ticket draft, {int above = 0}) async {
    final issue = await _found(
      () async =>
          await client.send(
                'POST',
                '/repos/$repo/issues',
                body: {
                  'title': draft.title,
                  if (draft.body.trim().isNotEmpty) 'body': draft.body,
                  'labels': [...draft.labels, ?_labelOfType(draft.type)],
                  if (draft.assigneeId.isNotEmpty) 'assignees': [draft.assigneeId],
                },
              )
              as Map,
    );
    return _ticket(issue);
  }

  @override
  Future<Ticket> save(Ticket ticket, {Ticket? previous}) async {
    final was = previous;
    bool same(List<String> a, List<String> b) => a.length == b.length && a.toSet().containsAll(b);
    final relabel = was == null || !same(was.labels, ticket.labels) || was.type != ticket.type;
    final reassign = was == null || was.assigneeId != ticket.assigneeId;
    // Labels and assignees are sent as whole lists, so start from what the issue has now:
    // the ones Sprig shows elsewhere, and those of others, stay.
    final now = relabel || reassign ? await _issue(ticket) : const {};
    final changes = <String, Object?>{
      if (was == null || was.title != ticket.title) 'title': ticket.title,
      if (was == null || was.body.trim() != ticket.body.trim()) 'body': ticket.body,
      if (relabel) 'labels': _relabel(_labels(now), was, ticket),
      if (reassign)
        'assignees': [
          if (ticket.assigneeId.isNotEmpty) ticket.assigneeId,
          for (final a in _assignees(now))
            if (a != was?.assigneeId && a != ticket.assigneeId) a,
        ],
      // An issue with a type of its own keeps the two in step.
      if (was != null && was.type != ticket.type && ticket.extra[_issueType] != null) 'type': '${ticket.type[0].toUpperCase()}${ticket.type.substring(1)}',
    };
    if (changes.isEmpty) return fetch(ticket);
    return _withComments(await _patch(ticket, changes));
  }

  static List<String> _relabel(List<String> now, Ticket? was, Ticket ticket) {
    final removed = {...?was?.labels}..removeAll(ticket.labels);
    final retyped = was == null || was.type != ticket.type;
    return {
      for (final l in now)
        if (!removed.contains(l) && !(retyped && _typeOfLabel(l) != null)) l,
      ...ticket.labels,
      if (retyped) ?_labelOfType(ticket.type),
    }.toList();
  }

  Future<Map> _patch(Ticket t, Map<String, Object?> changes) async {
    final issue = await client.send('PATCH', '/repos/$repo/issues/${_number(t)}', body: changes) as Map;
    // Without the rights to label or assign, GitHub leaves those out and still says all is well.
    bool ignored(String field, List<String> has) {
      final wanted = (changes[field] as List?)?.cast<String>().map((x) => x.toLowerCase()).toSet();
      final got = has.map((x) => x.toLowerCase()).toSet();
      return wanted != null && (wanted.length != got.length || !got.containsAll(wanted));
    }

    if (ignored('labels', _labels(issue)) || ignored('assignees', _assignees(issue))) {
      throw TicketStoreException('GitHub didn\'t change the labels or assignee of ${t.id}: you need triage or write access to $repo for that.');
    }
    return issue;
  }

  @override
  Future<Ticket> addComment(Ticket ticket, String body, {required String author}) async {
    await client.send('POST', '/repos/$repo/issues/${_number(ticket)}/comments', body: {'body': body});
    return fetch(ticket);
  }

  static const _toOpen = TicketTransition(id: 'open', name: 'Open', to: TicketStatus.open);
  static const _toInProgress = TicketTransition(id: 'in-progress', name: 'In progress', to: TicketStatus.inProgress);
  static const _toDone = TicketTransition(id: 'completed', name: 'Done', to: TicketStatus.done);
  static const _toNotPlanned = TicketTransition(id: 'not_planned', name: 'Close as not planned', to: TicketStatus.done);

  @override
  Future<List<TicketTransition>> transitions(Ticket ticket) async {
    await _requireSignIn();
    return switch (ticket.status) {
      TicketStatus.open => const [_toInProgress, _toDone, _toNotPlanned],
      TicketStatus.inProgress => const [_toOpen, _toDone, _toNotPlanned],
      TicketStatus.done => const [_toOpen, _toInProgress],
    };
  }

  @override
  Future<Ticket> transition(Ticket ticket, TicketTransition to) async {
    final now = await _issue(ticket);
    final had = _labels(now);
    final others = [
      for (final l in had)
        if (!_isInProgress(l)) l,
    ];
    final start = to.to == TicketStatus.inProgress;
    if (start && others.length == had.length) await _makeInProgressLabel();
    final issue = await _patch(ticket, {
      'state': to.to == TicketStatus.done ? 'closed' : 'open',
      if (to.to == TicketStatus.done) 'state_reason': to.id,
      if (start && others.length == had.length) 'labels': [...others, inProgressLabel],
      if (!start && others.length != had.length) 'labels': others,
    });
    return _withComments(issue);
  }

  /// Adds the label to the repository the first time, so that it says what it is for.
  Future<void> _makeInProgressLabel() async {
    try {
      await client.send('GET', '/repos/$repo/labels/${Uri.encodeComponent(inProgressLabel)}');
      return;
    } on TicketStoreException catch (e) {
      if (e.status != 404) rethrow;
    }
    try {
      await client.send(
        'POST',
        '/repos/$repo/labels',
        body: {'name': inProgressLabel, 'color': 'f2994a', 'description': 'Someone is working on this'},
      );
    } on TicketStoreException catch (e) {
      // Someone else just added it, or the user can't add labels, which changing the issue will say.
      if (!const {403, 404, 422}.contains(e.status)) rethrow;
    }
  }

  @override
  Future<void> delete(Ticket ticket) async => throw TicketStoreException('Close ${ticket.id} instead; Sprig doesn\'t delete GitHub issues.');
}

final _repoName = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*)/[A-Za-z0-9_.-]+$');

/// The "owner/name" in what someone typed or a remote is set to: "owner/name",
/// "https://github.com/owner/name/issues", "git@github.com:owner/name.git"…
/// Null when it isn't a repository on GitHub.
String? parseGitHubRepo(String typed) {
  var s = typed.trim();
  final address = RegExp(
    r'^(?:(?:https?|ssh|git)://)?(?:[^@/\s]+@)?(?:www\.|ssh\.)?github\.com(?::\d+/|[:/])/*(.+)$',
    caseSensitive: false,
  ).firstMatch(s);
  if (address != null) {
    final parts = address[1]!.split(RegExp(r'[/?#]')).where((x) => x.isNotEmpty).toList();
    if (parts.length < 2) return null;
    s = '${parts[0]}/${parts[1]}';
  }
  if (s.toLowerCase().endsWith('.git')) s = s.substring(0, s.length - 4);
  return _repoName.hasMatch(s) && !const {'.', '..'}.contains(s.split('/').last) ? s : null;
}
