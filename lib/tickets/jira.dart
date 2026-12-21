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
///
/// An API token made without scopes is accepted at the site's own address. One
/// made with scopes is only accepted through Atlassian's API gateway, under
/// the site's cloud id. A request the site refuses is therefore tried through
/// the gateway, and once that has worked the gateway is used from then on.
class JiraClient {
  /// The scopes a token made with scopes needs for everything Sprig does:
  /// reading issues and projects, changing issues, and reading who the user is.
  static const scopes = ['read:jira-work', 'write:jira-work', 'read:jira-user'];

  /// The site, e.g. `https://example.atlassian.net`, without a trailing slash.
  final String site;
  final Future<JiraCredentials?> Function() credentials;

  /// Atlassian's API gateway; tests point it at their own server.
  final String gateway;
  JiraClient(this.site, this.credentials, {this.gateway = 'https://api.atlassian.com'});

  /// The site's address behind the gateway, once a request through it has worked.
  String? _gatewayBase;

  /// True once the token turned out to be one that only the gateway accepts.
  bool get usesGateway => _gatewayBase != null;

  String get host => Uri.tryParse(site)?.host ?? site;

  /// Sends a request and returns the decoded JSON reply (null for an empty one).
  /// Throws [TicketStoreException] with a message fit to show.
  Future<dynamic> send(String method, String path, {Object? body, Map<String, String>? query}) async {
    final cred = await credentials();
    if (cred == null || cred.email.isEmpty || cred.token.isEmpty) {
      throw TicketStoreException('Sprig has no Jira sign-in for $host yet.', needsSignIn: true);
    }
    final viaGateway = _gatewayBase;
    if (viaGateway != null) return _request(method, '$viaGateway$path', cred, body: body, query: query);
    try {
      return await _request(method, '$site$path', cred, body: body, query: query);
    } on TicketStoreException catch (refused) {
      if (!refused.needsSignIn) rethrow;
      // Refused at the site: a token made with scopes, if the gateway takes it.
      final base = await _findGateway();
      if (base == null) rethrow;
      try {
        final reply = await _request(method, '$base$path', cred, body: body, query: query);
        _gatewayBase = base;
        return reply;
      } on TicketStoreException catch (e) {
        // Only "the token lacks a scope" says more than the site's refusal did.
        if (e.missingScope) rethrow;
        throw refused;
      }
    }
  }

  /// The gateway address for [site], from the cloud id the site gives out; null if it doesn't.
  Future<String?> _findGateway() async {
    try {
      final info = await _request('GET', '$site/_edge/tenant_info', null);
      final id = info is Map ? '${info['cloudId'] ?? ''}' : '';
      return id.isEmpty ? null : '$gateway/ex/jira/$id';
    } on TicketStoreException {
      return null;
    }
  }

  Future<dynamic> _request(String method, String url, JiraCredentials? cred, {Object? body, Map<String, String>? query}) async {
    final uri = Uri.parse(url).replace(queryParameters: query);
    // The token goes in every request, so never send it unencrypted (a local test server aside).
    if (uri.scheme != 'https' && !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host)) {
      throw TicketStoreException('Sprig only signs in to Jira over https, and ${uri.scheme}://${uri.host} is not.');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl(method, uri);
      req.headers.set('accept', 'application/json');
      if (cred != null) req.headers.set('authorization', 'Basic ${base64Encode(utf8.encode('${cred.email}:${cred.token}'))}');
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
      final said = _said(json);
      // The gateway's refusal of a token without the scope for this request.
      final scope = (res.statusCode == 401 || res.statusCode == 403) && said.toLowerCase().contains('scope');
      throw TicketStoreException(
        scope ? _scopeProblem : _problem(res.statusCode, said),
        needsSignIn: res.statusCode == 401 || scope,
        missingScope: scope,
        status: res.statusCode,
      );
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

  static final _scopeProblem =
      'The API token doesn\'t have a scope this needs. A token made with scopes needs these three for Jira: ${scopes.join(', ')}.';

  /// What Jira's error reply says, where it sent one.
  static String _said(Object? json) => <String>[
    if (json is Map) ...[
      for (final m in json['errorMessages'] as List? ?? const []) '$m',
      if (json['errors'] is Map)
        for (final e in (json['errors'] as Map).entries) '${e.key}: ${e.value}',
      if (json['message'] is String) json['message'] as String,
    ],
  ].where((s) => s.trim().isNotEmpty).join(' ');

  String _problem(int status, String said) => switch (status) {
    401 =>
      "Jira didn't accept the email and API token for $host. Check that the email is the one you sign in to Atlassian with, "
          'and that the token was copied whole and hasn\'t expired.',
    403 => 'Jira says you are not allowed to do that${said.isEmpty ? '' : ': $said'}',
    404 => said.isEmpty ? "Jira couldn't find that on $host." : said,
    429 => 'Jira is limiting requests right now. Try again in a moment.',
    _ => said.isEmpty ? 'Jira returned $status.' : said,
  };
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

  /// The project as Jira describes it. A project that isn't there (or that
  /// the user can't see: Jira doesn't say which) is reported with what to do about it.
  Future<Map> _project() async {
    try {
      return await client.send('GET', '/rest/api/3/project/${Uri.encodeComponent(project)}') as Map;
    } on TicketStoreException catch (e) {
      if (e.status != 404) rethrow;
      throw TicketStoreException(
        'There is no project with the key $project on ${client.host}, or you don\'t have access to it. '
        'Create a project with that key in Jira, or use Local files for this repository instead.',
        noProject: true,
        status: 404,
      );
    }
  }

  /// The project's name; throws if it doesn't exist or can't be seen.
  Future<String> projectName() async => '${(await _project())['name'] ?? project}';

  /// The id of the field that holds an issue's sprints (it differs from site
  /// to site), looked up once; null on a site without sprints.
  String? _sprintField;
  bool _sprintFieldKnown = false;

  Future<void> _findSprintField() async {
    if (_sprintFieldKnown) return;
    try {
      final fields = await client.send('GET', '/rest/api/3/field') as List;
      final sprint = fields.whereType<Map>().where((f) => (f['schema'] as Map?)?['custom'] == 'com.pyxis.greenhopper.jira:gh-sprint').firstOrNull;
      _sprintField = sprint?['id'] as String?;
      _sprintFieldKnown = true;
    } on TicketStoreException catch (e) {
      if (e.needsSignIn) rethrow;
      // Sprints are an extra: without the field list, the tickets still load.
    }
  }

  List<String> get _fieldsForList => [..._listFields, ?_sprintField];

  /// The issues [query] finds, at most [limit].
  Future<List<Ticket>> _search(String query) async {
    final out = <Ticket>[];
    String? next;
    do {
      final page =
          await client.send(
                'POST',
                '/rest/api/3/search/jql',
                body: {'jql': query, 'maxResults': 100, 'fields': _fieldsForList, 'nextPageToken': ?next},
              )
              as Map;
      for (final i in page['issues'] as List? ?? const []) {
        out.add(_ticket(i as Map, detailed: false));
      }
      next = page['isLast'] == true ? null : page['nextPageToken'] as String?;
    } while (next != null && out.length < limit);
    return out;
  }

  @override
  Future<List<Ticket>> load() async {
    if (userId.isEmpty) await signIn();
    await _findSprintField();
    final List<Ticket> out;
    try {
      out = await _search(_query);
    } on TicketStoreException catch (e) {
      if (e.needsSignIn) rethrow;
      // Searching a project that isn't there fails with a query error; say the plain thing instead.
      await _project();
      rethrow;
    }
    // The running sprint is listed in full, even where its issues aren't among the most recently updated.
    if (_sprintField != null && (jql ?? '').trim().isEmpty) {
      try {
        final have = {for (final t in out) t.id};
        out.addAll((await _search('project = "$project" AND sprint in openSprints() ORDER BY updated DESC')).where((t) => have.add(t.id)));
      } on TicketStoreException catch (e) {
        if (e.needsSignIn) rethrow;
        // A project without a board has no sprints to ask for.
      }
    }
    return out;
  }

  @override
  Future<Ticket> fetch(Ticket ticket) => _get(ticket.id);

  Future<Ticket> _get(String key) async => _ticket(
    await client.send(
          'GET',
          '/rest/api/3/issue/${Uri.encodeComponent(key)}',
          query: {
            'fields': [..._allFields, ?_sprintField].join(','),
          },
        )
        as Map,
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
      sprints: _sprints(f[_sprintField]),
    );
  }

  /// An issue's sprints, oldest first. Jira Cloud sends objects; older servers sent one
  /// text per sprint ("…[id=37,name=Sprint 5,state=ACTIVE,…]"), which is read as well.
  static List<TicketSprint> _sprints(Object? value) {
    final out = <TicketSprint>[];
    for (final v in value is List ? value : const []) {
      if (v is Map) {
        out.add(TicketSprint(id: '${v['id'] ?? v['name']}', name: '${v['name'] ?? ''}', state: '${v['state'] ?? ''}'.toLowerCase()));
      } else if (v is String) {
        String? part(String key) => RegExp(r'[\[,]' + key + r'=([^,\]]*)').firstMatch(v)?[1];
        final name = part('name');
        if (name != null) out.add(TicketSprint(id: part('id') ?? name, name: name, state: (part('state') ?? '').toLowerCase()));
      }
    }
    out.sort((a, b) => (int.tryParse(a.id) ?? 0).compareTo(int.tryParse(b.id) ?? 0));
    return out;
  }

  static TicketStatus _status(Object? categoryKey) => switch (categoryKey) {
    'done' => TicketStatus.done,
    'indeterminate' => TicketStatus.inProgress,
    _ => TicketStatus.open,
  };

  static DateTime _date(Object? s) => (DateTime.tryParse('${s ?? ''}') ?? DateTime(1970)).toLocal();

  @override
  Future<List<String>> types() async {
    final p = await _project();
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
