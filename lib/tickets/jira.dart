import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'adf.dart';
import 'models.dart';
import 'store.dart';

/// An email and API token for a Jira Cloud site.
class JiraCredentials {
  final String email;
  final String token;
  const JiraCredentials(this.email, this.token);
}

/// Calls the Jira Cloud REST API (version 3) of one site.
class JiraClient {
  /// The site, e.g. `https://example.atlassian.net`, without a trailing slash.
  final String site;
  final Future<JiraCredentials?> Function() credentials;
  JiraClient(this.site, this.credentials);

  String get host => Uri.tryParse(site)?.host ?? site;

  /// Sends a request and returns the decoded JSON reply (null for an empty one).
  /// Throws [TicketStoreException] with a message fit to show.
  Future<dynamic> send(String method, String path, {Object? body, Map<String, String>? query}) async {
    final cred = await credentials();
    if (cred == null || cred.email.isEmpty || cred.token.isEmpty) {
      throw TicketStoreException('Sprig has no Jira sign-in for $host yet.', needsSignIn: true);
    }
    final uri = Uri.parse('$site$path').replace(queryParameters: query);
    // The token goes in every request, so never send it unencrypted (a local test server aside).
    if (uri.scheme != 'https' && !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host)) {
      throw TicketStoreException('Sprig only signs in to Jira over https, and $site is not.');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl(method, uri);
      req.headers
        ..set('accept', 'application/json')
        ..set('authorization', 'Basic ${base64Encode(utf8.encode('${cred.email}:${cred.token}'))}');
      if (body != null) {
        req.headers.set('content-type', 'application/json; charset=utf-8');
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close().timeout(const Duration(seconds: 45));
      final text = await res.transform(utf8.decoder).join();
      Object? json;
      try {
        json = text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        json = null;
      }
      if (res.statusCode >= 200 && res.statusCode < 300) return json;
      throw TicketStoreException(_problem(res.statusCode, json), needsSignIn: res.statusCode == 401);
    } on TimeoutException {
      throw TicketStoreException('$host took too long to answer.');
    } on SocketException catch (e) {
      throw TicketStoreException("Couldn't reach $host: ${e.osError?.message ?? e.message}");
    } on HandshakeException catch (e) {
      throw TicketStoreException("Couldn't make a secure connection to $host: ${e.message}");
    } on HttpException catch (e) {
      throw TicketStoreException("Couldn't reach $host: ${e.message}");
    } finally {
      client.close(force: true);
    }
  }

  /// What went wrong, from Jira's error reply where it sent one.
  String _problem(int status, Object? json) {
    final said = <String>[
      if (json is Map) ...[
        for (final m in json['errorMessages'] as List? ?? const []) '$m',
        if (json['errors'] is Map)
          for (final e in (json['errors'] as Map).entries) '${e.key}: ${e.value}',
        if (json['message'] is String) json['message'] as String,
      ],
    ].where((s) => s.trim().isNotEmpty).join(' ');
    return switch (status) {
      401 => "Jira didn't accept the email and API token for $host.",
      403 => 'Jira says you are not allowed to do that${said.isEmpty ? '' : ': $said'}',
      404 => said.isEmpty ? "Jira couldn't find that on $host." : said,
      429 => 'Jira is limiting requests right now. Try again in a moment.',
      _ => said.isEmpty ? 'Jira returned $status.' : said,
    };
  }
}

/// The tickets of one Jira project.
class JiraTicketStore implements TicketStore {
  final JiraClient client;

  /// The project key, e.g. "SPRIG".
  final String project;

  /// Which issues to list, when not the project's most recently updated ones.
  final String? jql;

  /// How many issues [load] lists at most.
  final int limit;

  JiraTicketStore(this.client, this.project, {this.jql, this.limit = 300});

  static const _listFields = ['summary', 'status', 'issuetype', 'assignee', 'labels', 'created'];
  static const _allFields = [..._listFields, 'description', 'comment'];

  @override
  String get label => 'Jira';

  @override
  String get place => '$project at ${client.host}';

  @override
  bool get isLocal => false;

  @override
  late final RegExp idPattern = RegExp('(?<![A-Za-z0-9-])${RegExp.escape(project)}-\\d+(?![A-Za-z0-9])', caseSensitive: false);

  @override
  String normalizeId(String match) => match.toUpperCase();

  @override
  String userName = '';

  @override
  String userId = '';

  @override
  bool get canDelete => false;

  String get _query => (jql ?? '').trim().isNotEmpty ? jql!.trim() : 'project = "$project" ORDER BY updated DESC';

  /// Who the credentials belong to. Also the cheapest way to check them.
  Future<String> signIn() async {
    final me = await client.send('GET', '/rest/api/3/myself') as Map;
    userId = '${me['accountId'] ?? ''}';
    userName = '${me['displayName'] ?? ''}';
    return userName;
  }

  /// The project's name; throws if it doesn't exist or can't be seen.
  Future<String> projectName() async =>
      '${(await client.send('GET', '/rest/api/3/project/${Uri.encodeComponent(project)}') as Map)['name'] ?? project}';

  @override
  Future<List<Ticket>> load() async {
    if (userId.isEmpty) await signIn();
    final out = <Ticket>[];
    String? next;
    do {
      final page =
          await client.send('POST', '/rest/api/3/search/jql', body: {'jql': _query, 'maxResults': 100, 'fields': _listFields, 'nextPageToken': ?next})
              as Map;
      for (final i in page['issues'] as List? ?? const []) {
        out.add(_ticket(i as Map, detailed: false));
      }
      next = page['isLast'] == true ? null : page['nextPageToken'] as String?;
    } while (next != null && out.length < limit);
    return out;
  }

  @override
  Future<Ticket> fetch(Ticket ticket) => _get(ticket.id);

  Future<Ticket> _get(String key) async => _ticket(
    await client.send('GET', '/rest/api/3/issue/${Uri.encodeComponent(key)}', query: {'fields': _allFields.join(',')}) as Map,
    detailed: true,
  );

  Ticket _ticket(Map issue, {required bool detailed}) {
    final f = issue['fields'] as Map? ?? const {};
    final status = f['status'] as Map? ?? const {};
    final assignee = f['assignee'] as Map?;
    final body = adfToMarkdown(f['description']);
    final key = '${issue['key']}';
    return Ticket(
      id: key,
      title: '${f['summary'] ?? ''}',
      status: _status((status['statusCategory'] as Map?)?['key']),
      statusName: status['name'] as String?,
      type: '${(f['issuetype'] as Map?)?['name'] ?? 'Task'}',
      assignee: '${assignee?['displayName'] ?? ''}',
      assigneeId: '${assignee?['accountId'] ?? ''}',
      labels: [for (final l in f['labels'] as List? ?? const []) '$l'],
      created: _date(f['created']),
      body: body.markdown,
      bodyEditable: body.lossless,
      comments: [
        for (final c in (f['comment'] as Map?)?['comments'] as List? ?? const [])
          if (c is Map)
            TicketComment(
              author: '${(c['author'] as Map?)?['displayName'] ?? ''}',
              date: _date(c['created']),
              body: adfToMarkdown(c['body']).markdown,
            ),
      ],
      url: '${client.site}/browse/$key',
      detailed: detailed,
    );
  }

  static TicketStatus _status(Object? categoryKey) => switch (categoryKey) {
    'done' => TicketStatus.done,
    'indeterminate' => TicketStatus.inProgress,
    _ => TicketStatus.open,
  };

  static DateTime _date(Object? s) => (DateTime.tryParse('${s ?? ''}') ?? DateTime(1970)).toLocal();

  @override
  Future<List<String>> types() async {
    final p = await client.send('GET', '/rest/api/3/project/${Uri.encodeComponent(project)}') as Map;
    return [
      for (final t in p['issueTypes'] as List? ?? const [])
        if (t is Map && t['subtask'] != true) '${t['name']}',
    ];
  }

  @override
  Future<Ticket> create(Ticket draft, {int above = 0}) async {
    final made =
        await client.send(
              'POST',
              '/rest/api/3/issue',
              body: {
                'fields': {
                  'project': {'key': project},
                  'summary': draft.title,
                  'issuetype': {'name': draft.type},
                  if (draft.body.trim().isNotEmpty) 'description': markdownToAdf(draft.body),
                  if (draft.labels.isNotEmpty) 'labels': draft.labels,
                  if (draft.assigneeId.isNotEmpty) 'assignee': {'accountId': draft.assigneeId},
                },
              },
            )
            as Map;
    return _get('${made['key']}');
  }

  @override
  Future<Ticket> save(Ticket ticket, {Ticket? previous}) async {
    final was = previous;
    bool same(List<String> a, List<String> b) => a.length == b.length && a.toSet().containsAll(b);
    final fields = <String, Object?>{
      if (was == null || was.title != ticket.title) 'summary': ticket.title,
      if (was == null || was.type != ticket.type) 'issuetype': {'name': ticket.type},
      if (was == null || !same(was.labels, ticket.labels)) 'labels': ticket.labels,
      if (was == null || was.assigneeId != ticket.assigneeId) 'assignee': ticket.assigneeId.isEmpty ? null : {'accountId': ticket.assigneeId},
      // A description Sprig can't hold in full is never written back.
      if (ticket.bodyEditable && (was == null || was.body.trim() != ticket.body.trim()))
        'description': ticket.body.trim().isEmpty ? null : markdownToAdf(ticket.body),
    };
    if (fields.isNotEmpty) await client.send('PUT', '/rest/api/3/issue/${Uri.encodeComponent(ticket.id)}', body: {'fields': fields});
    return _get(ticket.id);
  }

  @override
  Future<Ticket> addComment(Ticket ticket, String body, {required String author}) async {
    await client.send('POST', '/rest/api/3/issue/${Uri.encodeComponent(ticket.id)}/comment', body: {'body': markdownToAdf(body)});
    return _get(ticket.id);
  }

  @override
  Future<List<TicketTransition>> transitions(Ticket ticket) async {
    final r = await client.send('GET', '/rest/api/3/issue/${Uri.encodeComponent(ticket.id)}/transitions') as Map;
    return [
      for (final t in r['transitions'] as List? ?? const [])
        if (t is Map && t['isAvailable'] != false)
          TicketTransition(
            id: '${t['id']}',
            // Jira names the move ("Start progress"); the status it leads to is what people look for.
            name: '${(t['to'] as Map?)?['name'] ?? t['name']}',
            to: _status(((t['to'] as Map?)?['statusCategory'] as Map?)?['key']),
          ),
    ];
  }

  @override
  Future<Ticket> transition(Ticket ticket, TicketTransition to) async {
    await client.send(
      'POST',
      '/rest/api/3/issue/${Uri.encodeComponent(ticket.id)}/transitions',
      body: {
        'transition': {'id': to.id},
      },
    );
    return _get(ticket.id);
  }

  @override
  Future<void> delete(Ticket ticket) async => throw TicketStoreException('Delete ${ticket.id} in Jira; Sprig doesn\'t delete Jira issues.');
}

/// [typed] as a site address: "example.atlassian.net/jira/…" → "https://example.atlassian.net".
/// Returns null when it isn't one.
String? normalizeJiraSite(String typed) {
  var s = typed.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || u.host.isEmpty || (u.scheme != 'https' && u.scheme != 'http')) return null;
  return '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}';
}
