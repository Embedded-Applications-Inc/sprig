import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/secrets.dart';
import 'package:sprig/tickets/adf.dart';
import 'package:sprig/tickets/config.dart';
import 'package:sprig/tickets/jira.dart';
import 'package:sprig/tickets/models.dart';
import 'package:sprig/tickets/store.dart';
import 'package:sprig/ui/actions.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/theme.dart';

const _email = 'sam@example.com';

/// A token made without scopes: accepted at the site's own address.
const _token = 'test-token';

/// Tokens made with scopes: accepted only through the gateway, the second without the scope to write.
const _scopedToken = 'scoped-token';
const _readOnlyToken = 'scoped-read-only';

Map<String, dynamic> _text(String s, [String? mark]) => {
  'type': 'text',
  'text': s,
  if (mark != null)
    'marks': [
      {'type': mark},
    ],
};

Map<String, dynamic> _para(List<Map<String, dynamic>> content) => {'type': 'paragraph', 'content': content};

Map<String, dynamic> _doc(List<Map<String, dynamic>> content) => {'type': 'doc', 'version': 1, 'content': content};

/// A stand-in for a Jira Cloud site with one project, SPRIG, serving the REST calls Sprig makes.
class FakeJira {
  late final HttpServer _server;
  final issues = <String, Map<String, dynamic>>{};

  /// "METHOD path" of every request, and the decoded bodies of the ones that had one.
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];
  var _next = 1;

  /// False for a site without Jira Software: no sprint field, and asking for sprints is an error.
  bool hasSprints = true;
  static const sprintField = 'customfield_10020';

  String get site => 'http://127.0.0.1:${_server.port}';

  static Map<String, dynamic> _status(String name) => {
    'name': name,
    'statusCategory': {
      'key': switch (name) {
        'Done' => 'done',
        'To Do' => 'new',
        _ => 'indeterminate',
      },
    },
  };

  String add(
    String summary, {
    String status = 'To Do',
    String type = 'Task',
    bool mine = false,
    Object? description,
    List<String> labels = const [],
    List<(int, String, String)> sprints = const [],
  }) {
    final key = 'SPRIG-${_next++}';
    issues[key] = {
      'summary': summary,
      'status': _status(status),
      'issuetype': {'name': type},
      'assignee': mine ? {'accountId': 'acc-1', 'displayName': 'Sam Lee'} : null,
      'labels': labels,
      'created': '2026-12-20T10:00:00.000-0800',
      'description': description,
      'comment': {'comments': <Map<String, dynamic>>[], 'total': 0},
      if (sprints.isNotEmpty)
        sprintField: [
          for (final (id, name, state) in sprints) {'id': id, 'name': name, 'state': state, 'boardId': 1},
        ],
    };
    return key;
  }

  HttpOverrides? _testOverrides;

  Future<void> start() async {
    // flutter_test answers every HTTP request with a 400; let Sprig's reach this server.
    _testOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() async {
    await _server.close(force: true);
    HttpOverrides.global = _testOverrides;
  }

  Map<String, dynamic> _issue(String key) => {'key': key, 'fields': issues[key]};

  Future<void> _handle(HttpRequest req) async {
    var path = req.uri.path;
    final text = await utf8.decoder.bind(req).join();
    final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
    requests.add('${req.method} $path');
    if (text.isNotEmpty) bodies.add(body);

    void reply(int status, [Object? json]) {
      req.response.statusCode = status;
      if (json != null) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(json));
      }
      req.response.close();
    }

    // The cloud id is given out without a sign-in, as on a real site.
    if (req.uri.path == '/_edge/tenant_info') return reply(200, {'cloudId': 'cloud-1'});
    // This server is also the gateway: the same API under /ex/jira/<cloud id>, for tokens made with scopes.
    const gatewayPrefix = '/ex/jira/cloud-1';
    final viaGateway = req.uri.path.startsWith(gatewayPrefix);
    if (viaGateway) path = path.substring(gatewayPrefix.length);
    String basic(String token) => 'Basic ${base64Encode(utf8.encode('$_email:$token'))}';
    final auth = req.headers.value('authorization');
    final accepted = viaGateway ? (auth == basic(_scopedToken) || auth == basic(_readOnlyToken)) : auth == basic(_token);
    if (!accepted) {
      return reply(401, {
        'errorMessages': ['Client must be authenticated to access this resource.'],
      });
    }
    if (auth == basic(_readOnlyToken) && req.method != 'GET' && path != '/rest/api/3/search/jql') {
      return reply(401, {'code': 401, 'message': 'Unauthorized; scope does not match'});
    }
    final issue = RegExp(r'^/rest/api/3/issue/([^/]+)(/transitions|/comment)?$').firstMatch(path);
    if (path == '/rest/api/3/field') {
      return reply(200, [
        {
          'id': 'summary',
          'name': 'Summary',
          'custom': false,
          'schema': {'type': 'string', 'system': 'summary'},
        },
        if (hasSprints)
          {
            'id': sprintField,
            'name': 'Sprint',
            'custom': true,
            'schema': {'type': 'array', 'items': 'json', 'custom': 'com.pyxis.greenhopper.jira:gh-sprint'},
          },
      ]);
    }
    if (path == '/rest/api/3/myself') {
      return reply(200, {'accountId': 'acc-1', 'displayName': 'Sam Lee'});
    }
    if (path.startsWith('/rest/api/3/project/')) {
      if (!path.endsWith('/SPRIG')) {
        return reply(404, {
          'errorMessages': ["No project could be found with key '${path.split('/').last}'."],
        });
      }
      return reply(200, {
        'name': 'Sprig',
        'issueTypes': [
          {'name': 'Task', 'subtask': false},
          {'name': 'Bug', 'subtask': false},
          {'name': 'Sub-task', 'subtask': true},
        ],
      });
    }
    if (path == '/rest/api/3/search/jql' && req.method == 'POST') {
      // As Jira does, refuse a query for a project that isn't there.
      final asked = RegExp(r'project = "([^"]+)"').firstMatch('${body['jql']}')?[1];
      if (asked != null && asked != 'SPRIG') {
        return reply(400, {
          'errorMessages': ["The value '$asked' does not exist for the field 'project'."],
        });
      }
      final jql = '${body['jql']}';
      if (jql.contains('sprint') && !hasSprints) {
        return reply(400, {
          'errorMessages': ["Field 'sprint' does not exist or you do not have permission to view it."],
        });
      }
      bool running(String k) => (issues[k]![sprintField] as List? ?? const []).any((s) => (s as Map)['state'] == 'active');
      // Two issues a page, newest first, to exercise paging.
      final keys = issues.keys.toList().reversed.where((k) => !jql.contains('openSprints()') || running(k)).toList();
      final from = int.tryParse('${body['nextPageToken'] ?? 0}') ?? 0;
      final page = keys.skip(from).take(2).toList();
      final last = from + 2 >= keys.length;
      return reply(200, {
        'issues': [for (final k in page) _issue(k)],
        'isLast': last,
        if (!last) 'nextPageToken': '${from + 2}',
      });
    }
    if (path == '/rest/api/3/issue' && req.method == 'POST') {
      final f = body['fields'] as Map<String, dynamic>;
      final key = add(
        '${f['summary']}',
        type: '${(f['issuetype'] as Map)['name']}',
        mine: f['assignee'] != null,
        description: f['description'],
        labels: [...?(f['labels'] as List?)?.cast<String>()],
      );
      return reply(201, {'id': '1', 'key': key});
    }
    if (issue != null) {
      final key = issue[1]!;
      final fields = issues[key];
      if (fields == null) {
        return reply(404, {
          'errorMessages': ['Issue does not exist or you do not have permission to see it.'],
        });
      }
      switch ((req.method, issue[2])) {
        case ('GET', null):
          return reply(200, _issue(key));
        case ('PUT', null):
          final f = body['fields'] as Map<String, dynamic>;
          for (final e in f.entries) {
            fields[e.key] = e.key == 'assignee' && e.value != null ? {'accountId': 'acc-1', 'displayName': 'Sam Lee'} : e.value;
          }
          return reply(204);
        case ('GET', '/transitions'):
          return reply(200, {
            'transitions': [
              for (final (id, move, to) in [
                ('11', 'Start progress', 'In Progress'),
                ('21', 'Send to review', 'In Review'),
                ('31', 'Resolve', 'Done'),
              ])
                if ((fields['status'] as Map)['name'] != to) {'id': id, 'name': move, 'to': _status(to)},
            ],
          });
        case ('POST', '/transitions'):
          fields['status'] = _status(switch ((body['transition'] as Map)['id']) {
            '11' => 'In Progress',
            '21' => 'In Review',
            _ => 'Done',
          });
          return reply(204);
        case ('POST', '/comment'):
          final c = fields['comment'] as Map<String, dynamic>;
          (c['comments'] as List).add({
            'author': {'displayName': 'Sam Lee'},
            'created': '2026-12-21T09:30:00.000-0800',
            'body': body['body'],
          });
          return reply(201, {'id': '100'});
      }
    }
    reply(404, {
      'errorMessages': ['No such endpoint in the fake: ${req.method} $path'],
    });
  }
}

void main() {
  group('Jira rich text', () {
    test('reads as Markdown', () {
      final r = adfToMarkdown(
        _doc([
          {
            'type': 'heading',
            'attrs': {'level': 2},
            'content': [_text('Steps')],
          },
          _para([
            _text('Open '),
            _text('Blame', 'strong'),
            _text(' and press '),
            _text('F5', 'code'),
            {'type': 'hardBreak'},
            _text('See '),
            {
              'type': 'text',
              'text': 'the docs',
              'marks': [
                {
                  'type': 'link',
                  'attrs': {'href': 'https://example.com/docs'},
                },
              ],
            },
          ]),
          {
            'type': 'bulletList',
            'content': [
              {
                'type': 'listItem',
                'content': [
                  _para([_text('one')]),
                  {
                    'type': 'orderedList',
                    'content': [
                      {
                        'type': 'listItem',
                        'content': [
                          _para([_text('nested')]),
                        ],
                      },
                    ],
                  },
                ],
              },
              {
                'type': 'listItem',
                'content': [
                  _para([_text('two')]),
                ],
              },
            ],
          },
          {
            'type': 'codeBlock',
            'attrs': {'language': 'dart'},
            'content': [_text('final x = 1;')],
          },
        ]),
      );
      expect(r.lossless, isTrue);
      expect(
        r.markdown,
        '## Steps\n\n'
        'Open **Blame** and press `F5`\nSee [the docs](https://example.com/docs)\n\n'
        '- one\n  1. nested\n- two\n\n'
        '```dart\nfinal x = 1;\n```',
      );
    });

    test('says when something would be lost', () {
      expect(adfToMarkdown(null), (markdown: '', lossless: true));
      final table = adfToMarkdown(
        _doc([
          _para([_text('Before')]),
          {'type': 'table', 'content': []},
        ]),
      );
      expect(table.lossless, isFalse);
      expect(table.markdown, 'Before\n\n[table]');
      final mention = adfToMarkdown(
        _doc([
          _para([
            {
              'type': 'mention',
              'attrs': {'id': 'acc-2', 'text': '@Ana Ruiz'},
            },
            _text(' please look'),
          ]),
        ]),
      );
      expect(mention.lossless, isFalse);
      expect(mention.markdown, '@Ana Ruiz please look');
    });

    test('Markdown becomes a document, and comes back the same', () {
      const md =
          '## Steps\n\n'
          'Open **Blame** and press `F5`\nthen ~~wait~~ *look*\n\n'
          '1. first\n2. second\n   - inner\n\n'
          '- [x] done\n- [ ] not done\n\n'
          '> quoted\n\n'
          '---\n\n'
          '```\ncode here\n```\n\n'
          'See https://example.com/x and [docs](https://example.com/docs).';
      final doc = markdownToAdf(md);
      expect(doc['type'], 'doc');
      expect(doc['version'], 1);
      final types = [for (final b in doc['content'] as List) (b as Map)['type']];
      expect(types, ['heading', 'paragraph', 'orderedList', 'bulletList', 'blockquote', 'rule', 'codeBlock', 'paragraph']);
      // A check box stays as text: Jira descriptions have no task lists.
      expect(jsonEncode(doc), contains('[x] done'));
      expect(jsonEncode(doc), isNot(contains('taskList')));

      final back = adfToMarkdown(doc);
      expect(back.lossless, isTrue);
      expect(back.markdown, md.replaceFirst('   - inner', '  - inner').replaceFirst('See https://example.com/x', 'See https://example.com/x'));
    });
  });

  group('Jira store', () {
    late FakeJira jira;
    late JiraTicketStore store;

    JiraTicketStore storeWith(String token, {String project = 'SPRIG'}) =>
        JiraTicketStore(JiraClient(jira.site, () async => JiraCredentials(_email, token), gateway: jira.site), project);

    setUp(() async {
      jira = FakeJira();
      await jira.start();
      jira.add(
        'Blame view loses its scroll position',
        type: 'Bug',
        status: 'In Progress',
        mine: true,
        labels: ['ui'],
        description: _doc([
          _para([_text('Jumps to the '), _text('top', 'strong'), _text('.')]),
        ]),
      );
      jira.add('Tickets: support Jira');
      jira.add('Write the user guide', status: 'Done');
      store = storeWith(_token);
    });

    tearDown(() => jira.stop());

    test('lists the project\'s issues, page by page', () async {
      final list = await store.load();
      expect(list.map((t) => t.id), ['SPRIG-3', 'SPRIG-2', 'SPRIG-1']);
      // Two pages of the project's issues, then one more search for the running sprint.
      expect(jira.requests.where((r) => r.endsWith('/search/jql')), hasLength(3));
      expect(store.userName, 'Sam Lee');
      expect(store.userId, 'acc-1');

      final bug = list.last;
      expect(bug.title, 'Blame view loses its scroll position');
      expect(bug.status, TicketStatus.inProgress);
      expect(bug.statusLabel, 'In Progress');
      expect(bug.type, 'Bug');
      expect(bug.assignee, 'Sam Lee');
      expect(bug.labels, ['ui']);
      expect(bug.url, '${jira.site}/browse/SPRIG-1');
      expect(bug.branchName, 'bugfix/SPRIG-1-blame-view-loses-its-scroll-position');
      expect(bug.detailed, isFalse);
      expect(list.first.status, TicketStatus.done);
      expect(list[1].status, TicketStatus.open);

      final full = await store.fetch(bug);
      expect(full.detailed, isTrue);
      expect(full.body, 'Jumps to the **top**.');
      expect(full.bodyEditable, isTrue);
    });

    test('ids are found in commit messages and branch names', () {
      List<String> ids(String s) => [for (final m in store.idPattern.allMatches(s)) store.normalizeId(m[0]!)];
      expect(ids('SPRIG-12: fix (see sprig-3)'), ['SPRIG-12', 'SPRIG-3']);
      expect(ids('feature/SPRIG-12-fix'), ['SPRIG-12']);
      expect(ids('OTHER-1 and XSPRIG-2 and T-3'), isEmpty);
    });

    test('creates an issue and reads it back', () async {
      expect(await store.types(), ['Task', 'Bug']);
      final made = await store.create(
        Ticket(
          id: '',
          title: 'New from Sprig',
          type: 'Bug',
          assignee: 'Sam Lee',
          assigneeId: 'acc-1',
          labels: const ['ui'],
          created: DateTime.now(),
          body: 'Some **bold** text.',
        ),
      );
      expect(made.id, 'SPRIG-4');
      expect(made.type, 'Bug');
      expect(made.assignee, 'Sam Lee');
      expect(made.body, 'Some **bold** text.');
      final sent = jira.bodies.last['fields'] as Map;
      expect(sent['project'], {'key': 'SPRIG'});
      expect(sent['issuetype'], {'name': 'Bug'});
      expect(sent['assignee'], {'accountId': 'acc-1'});
      expect((sent['description'] as Map)['type'], 'doc');
    });

    test('an edit sends only what changed, and never a description it could not hold', () async {
      final was = await store.fetch((await store.load()).last);
      final saved = await store.save(was.copyWith(title: 'Blame view jumps to the top'), previous: was);
      expect(saved.title, 'Blame view jumps to the top');
      expect(jira.bodies.last, {
        'fields': {'summary': 'Blame view jumps to the top'},
      });

      // Unassigning sends a null assignee.
      await store.save(
        saved.copyWith(assignee: '', assigneeId: ''),
        previous: saved,
      );
      expect(jira.bodies.last, {
        'fields': {'assignee': null},
      });

      // A description with a table: the Markdown is a stand-in, and writing it back would drop the table.
      jira.issues['SPRIG-2']!['description'] = _doc([
        {'type': 'table', 'content': []},
      ]);
      final locked = await store.fetch((await store.load())[1]);
      expect(locked.bodyEditable, isFalse);
      final puts = jira.requests.where((r) => r.startsWith('PUT')).length;
      await store.save(locked.copyWith(body: 'typed over it'), previous: locked);
      expect(jira.requests.where((r) => r.startsWith('PUT')), hasLength(puts), reason: 'nothing changed that may be sent');
      expect((jira.issues['SPRIG-2']!['description'] as Map)['content'], hasLength(1));
    });

    test('moves through the workflow and comments', () async {
      final t = (await store.load())[1];
      final moves = await store.transitions(t);
      expect(moves.map((m) => m.name), ['In Progress', 'In Review', 'Done']);
      expect(moves.map((m) => m.to), [TicketStatus.inProgress, TicketStatus.inProgress, TicketStatus.done]);

      final moved = await store.transition(t, moves[1]);
      expect(moved.status, TicketStatus.inProgress);
      expect(moved.statusLabel, 'In Review');

      final commented = await store.addComment(moved, 'Looks like a **race**.', author: 'ignored');
      expect(commented.comments.single.author, 'Sam Lee');
      expect(commented.comments.single.body, 'Looks like a **race**.');
    });

    test('problems come back as messages', () async {
      await expectLater(
        storeWith('wrong').load(),
        throwsA(
          isA<TicketStoreException>()
              .having((e) => e.needsSignIn, 'needsSignIn', isTrue)
              .having((e) => e.message, 'message', contains("didn't accept")),
        ),
      );
      // A project that isn't there: say what to do, whichever request ran into it.
      final noProject = isA<TicketStoreException>()
          .having((e) => e.noProject, 'noProject', isTrue)
          .having((e) => e.needsSettings, 'needsSettings', isTrue)
          .having((e) => e.needsSignIn, 'needsSignIn', isFalse)
          .having(
            (e) => e.message,
            'message',
            allOf(contains('no project with the key NOPE'), contains('Create a project with that key in Jira'), contains('use Local files')),
          );
      await expectLater(storeWith(_token, project: 'NOPE').projectName(), throwsA(noProject));
      await expectLater(storeWith(_token, project: 'NOPE').load(), throwsA(noProject));
      await expectLater(storeWith(_token, project: 'NOPE').types(), throwsA(noProject));
      final none = JiraTicketStore(JiraClient(jira.site, () async => null), 'SPRIG');
      await expectLater(none.load(), throwsA(isA<TicketStoreException>().having((e) => e.needsSignIn, 'needsSignIn', isTrue)));
      // The token is never sent over plain http to another machine.
      final plain = JiraTicketStore(JiraClient('http://jira.example.com', () async => const JiraCredentials(_email, _token)), 'SPRIG');
      await expectLater(plain.load(), throwsA(isA<TicketStoreException>().having((e) => e.message, 'message', contains('https'))));
    });

    test('sprints come with the tickets, and the running sprint is listed in full', () async {
      // The project has moved on since the sprint's issues were last touched.
      final old = jira.add('Left over in the sprint', sprints: [(1, 'Sprint 1', 'closed'), (2, 'Sprint 2', 'active')]);
      jira.add('Planned', sprints: [(3, 'Sprint 3', 'future')]);
      for (var i = 0; i < 4; i++) {
        jira.add('Newer $i');
      }
      final few = JiraTicketStore(JiraClient(jira.site, () async => const JiraCredentials(_email, _token), gateway: jira.site), 'SPRIG', limit: 4);
      final list = await few.load();
      expect(list.take(4).map((t) => t.title), ['Newer 3', 'Newer 2', 'Newer 1', 'Newer 0']);
      final inSprint = list.firstWhere((t) => t.id == old, orElse: () => fail('the running sprint\'s issue is missing'));
      expect(inSprint.sprints.map((s) => '${s.name} ${s.state}'), ['Sprint 1 closed', 'Sprint 2 active']);
      expect(inSprint.sprint?.name, 'Sprint 2');
      expect(list.where((t) => t.sprints.isEmpty), hasLength(4));
      // The description fetch keeps them.
      expect((await few.fetch(inSprint)).sprints, hasLength(2));
      expect(jira.requests.where((r) => r == 'GET /rest/api/3/field'), hasLength(1));
      await few.load();
      expect(jira.requests.where((r) => r == 'GET /rest/api/3/field'), hasLength(1), reason: 'the sprint field is looked up once');
    });

    test('a site without sprints loads the same, without them', () async {
      jira.hasSprints = false;
      final list = await store.load();
      expect(list, hasLength(3));
      expect(list.every((t) => t.sprints.isEmpty), isTrue);
      expect(jira.bodies.where((b) => '${b['jql']}'.contains('sprint')), isEmpty);
    });

    test('a token made with scopes goes through the gateway', () async {
      final scoped = storeWith(_scopedToken);
      expect(scoped.client.usesGateway, isFalse);
      expect((await scoped.load()).map((t) => t.id), ['SPRIG-3', 'SPRIG-2', 'SPRIG-1']);
      expect(scoped.userName, 'Sam Lee');
      expect(scoped.client.usesGateway, isTrue);
      // The site refused it once; after that every request goes straight to the gateway.
      expect(jira.requests.where((r) => r == 'GET /rest/api/3/myself'), hasLength(1));
      expect(jira.requests.where((r) => r == 'GET /_edge/tenant_info'), hasLength(1));
      final before = jira.requests.length;
      await scoped.fetch((await scoped.load()).first);
      expect(jira.requests.skip(before).every((r) => r.contains('/ex/jira/cloud-1/')), isTrue);
      final made = await scoped.create(Ticket(id: '', title: 'Through the gateway', type: 'Task', created: DateTime.now()));
      expect(made.id, 'SPRIG-4');

      // A token made without scopes still never touches the gateway.
      final classic = storeWith(_token);
      await classic.load();
      expect(classic.client.usesGateway, isFalse);
    });

    test('a token without the scope to write says which scopes are needed', () async {
      final readOnly = storeWith(_readOnlyToken);
      final list = await readOnly.load();
      expect(list, hasLength(3));
      await expectLater(
        readOnly.addComment(list.first, 'hello', author: ''),
        throwsA(
          isA<TicketStoreException>()
              .having((e) => e.missingScope, 'missingScope', isTrue)
              .having((e) => e.message, 'message', allOf(contains('read:jira-work'), contains('write:jira-work'), contains('read:jira-user'))),
        ),
      );
    });

    test('site addresses', () {
      expect(normalizeJiraSite('example.atlassian.net'), 'https://example.atlassian.net');
      expect(normalizeJiraSite(' https://example.atlassian.net/jira/software/projects/SPRIG/boards/1 '), 'https://example.atlassian.net');
      expect(normalizeJiraSite('http://127.0.0.1:8080/'), 'http://127.0.0.1:8080');
      expect(normalizeJiraSite(''), isNull);
      expect(normalizeJiraSite('ftp://example.com'), isNull);
    });
  });

  group('secrets', () {
    test('the settings file store', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final s = PrefsSecretStore(prefs);
      expect(s.protected, isFalse);
      expect(await s.read('k'), isNull);
      await s.write('k', 'v');
      expect(await s.read('k'), 'v');
      await s.delete('k');
      expect(await s.read('k'), isNull);
    });

    test('Windows Credential Manager', () async {
      final s = WindowsCredentialStore(prefix: 'Sprig test: ');
      final key = 'roundtrip-${DateTime.now().microsecondsSinceEpoch}';
      addTearDown(() => s.delete(key));
      expect(await s.read(key), isNull);
      await s.write(key, 'tøken-✓-123');
      expect(await s.read(key), 'tøken-✓-123');
      await s.write(key, 'replaced');
      expect(await s.read(key), 'replaced');
      await s.delete(key);
      expect(await s.read(key), isNull);
      await s.delete(key); // deleting what isn't there is fine
    }, skip: Platform.isWindows ? false : 'Windows only');

    test('tracker sign-ins: the email in settings, the token in the secret store', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final accounts = TicketAccounts(prefs, PrefsSecretStore(prefs));
      expect(await accounts.jira('https://example.atlassian.net'), isNull);
      await accounts.setJira('https://example.atlassian.net', ' $_email ', ' $_token ');
      expect(await accounts.jira('https://example.atlassian.net/'), (email: _email, token: _token));
      expect(accounts.jiraEmail('https://example.atlassian.net'), _email);
      expect(await accounts.jira('https://other.atlassian.net'), isNull);
      await accounts.forgetJira('https://example.atlassian.net');
      expect(await accounts.jira('https://example.atlassian.net'), isNull);
    });
  });

  group('a repository that uses Jira', () {
    late Directory dir;
    late FakeJira jira;
    late RepoController c;
    late TicketAccounts accounts;
    const slow = Timeout(Duration(minutes: 3));

    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: dir.path);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    /// Waits for the tickets the controller fetches in the background.
    Future<void> loaded() async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while ((c.ticketsLoading || (c.tickets.isEmpty && c.ticketsError == null)) && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 30));
      }
    }

    setUp(() async {
      jira = FakeJira();
      await jira.start();
      jira.add('Blame view loses its scroll position', type: 'Bug', mine: true);
      jira.add('Tickets: support Jira');
      dir = await Directory.systemTemp.createTemp('sprig_jira');
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('one\n');
      await TicketsConfig(provider: TicketsConfig.jira, site: jira.site, project: 'SPRIG').write(dir.path);
      await git(['add', '-A']);
      await git(['commit', '-qm', 'SPRIG-1: keep the scroll position']);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      accounts = TicketAccounts(prefs, PrefsSecretStore(prefs));
      c = RepoController(GitRepository(dir.path))..accounts = accounts;
    });

    tearDown(() async {
      c.dispose();
      await jira.stop();
      await _removeTemp(dir);
    });

    test('.tickets.json is read and written', () async {
      final cfg = TicketsConfig.read(dir.path);
      expect(cfg.isJira, isTrue);
      expect(cfg.site, jira.site);
      expect(cfg.project, 'SPRIG');
      expect(jsonDecode(File(p.join(dir.path, '.tickets.json')).readAsStringSync()), {'provider': 'jira', 'site': jira.site, 'project': 'SPRIG'});
      // Local tickets need no file.
      await const TicketsConfig().write(dir.path);
      expect(File(p.join(dir.path, '.tickets.json')).existsSync(), isFalse);
      expect(TicketsConfig.read(dir.path).isJira, isFalse);
    }, timeout: slow);

    test('without a sign-in the view says so; with one the tickets load', () async {
      await c.refresh(selectHead: true);
      await loaded();
      expect(c.ticketStore.isLocal, isFalse);
      expect(c.tickets, isEmpty);
      expect(c.ticketsNeedSettings, isTrue);
      expect(c.ticketsError, contains('no Jira sign-in'));

      await accounts.setJira(jira.site, _email, _token);
      await c.reloadTickets();
      expect(c.ticketsError, isNull);
      expect(c.tickets.map((t) => t.id), ['SPRIG-2', 'SPRIG-1']);
      expect(c.ticketUser, 'Sam Lee');
      expect(c.openTicketCount, 2);
      expect(c.ticketChanges, isEmpty);
      expect(c.ticketsIn('SPRIG-1: keep the scroll position').single.title, 'Blame view loses its scroll position');
      expect((await c.commitsFor(c.ticketsById['SPRIG-1']!)).single.subject, 'SPRIG-1: keep the scroll position');
    }, timeout: slow);

    test('tickets are created, moved and commented on in Jira, and nothing is written to the repository', () async {
      await accounts.setJira(jira.site, _email, _token);
      await c.refresh(selectHead: true);
      await loaded();

      final made = (await c.createTicket(Ticket(id: '', title: 'From Sprig', type: 'Task', created: DateTime.now(), body: 'Hello')))!;
      expect(made.id, 'SPRIG-3');
      expect(c.tickets.first.id, 'SPRIG-3');
      expect(c.selectedTicket?.id, 'SPRIG-3');

      final moves = await c.ticketTransitions(made);
      expect(await c.transitionTicket(made, moves.firstWhere((m) => m.to == TicketStatus.done)), isTrue);
      expect(c.ticketsById['SPRIG-3']!.statusLabel, 'Done');
      expect(c.openTicketCount, 2);

      expect(await c.addTicketComment(c.ticketsById['SPRIG-1']!, 'On it.'), isTrue);
      expect(c.ticketsById['SPRIG-1']!.comments.single.body, 'On it.');

      await c.refresh();
      expect(c.workingChanges, isEmpty);
      expect(Directory(p.join(dir.path, '.tickets')).existsSync(), isFalse);
    }, timeout: slow);

    test('switching back to local files', () async {
      await accounts.setJira(jira.site, _email, _token);
      await c.refresh(selectHead: true);
      await loaded();
      expect(c.tickets, hasLength(2));

      await c.setTicketsConfig(const TicketsConfig());
      expect(c.ticketStore.isLocal, isTrue);
      expect(c.tickets, isEmpty);
      final t = (await c.createTicket(Ticket(id: '', title: 'A local one', created: DateTime.now())))!;
      expect(t.id, 'T-1');
    }, timeout: slow);

    testWidgets('setting up Jira from the dialog: the buttons come on once the form is complete', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<void> settle([int rounds = 8]) async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < rounds; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      }

      bool enabled(String label) =>
          tester.widget<ButtonStyleButton>(find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()).first).onPressed !=
          null;
      Future<void> type(String label, String text) async {
        await tester.enterText(find.widgetWithText(TextField, label), text);
        await settle(2);
      }

      await tester.runAsync(() async {
        HttpOverrides.global = null;
        // Start from a repository with local tickets, as a first-time setup does.
        await const TicketsConfig().write(dir.path);
        await c.refresh(selectHead: true);
        expect(c.ticketStore.isLocal, isTrue);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await settle();
        final ctx = tester.element(find.byType(RepoPage));
        RepoActions(ctx, c).trackerSettings();
        await settle();

        await tester.tap(find.text('Jira'));
        await settle(2);
        expect(enabled('Save'), isFalse);
        expect(find.textContaining('Still needed: Enter the Jira site'), findsOneWidget);

        await type('Site', jira.site);
        expect(find.textContaining('Still needed: Enter the project key'), findsOneWidget);
        await type('Project key', 'sprig');
        expect(find.textContaining('Still needed: Enter the email'), findsOneWidget);
        await type('Your Atlassian email', _email);
        expect(find.textContaining('Still needed: Paste an API token'), findsOneWidget);
        expect(enabled('Save'), isFalse);
        expect(enabled('Test connection'), isFalse);
        await type('API token', _token);
        expect(find.textContaining('Still needed'), findsNothing);
        expect(enabled('Save'), isTrue);
        expect(enabled('Test connection'), isTrue);

        await tester.tap(find.text('Test connection'));
        for (var i = 0; i < 100 && find.textContaining('Signed in as').evaluate().isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        expect(find.text('Signed in as Sam Lee. Project SPRIG is "Sprig".'), findsOneWidget);

        await tester.tap(find.text('Save'));
        for (var i = 0; i < 200 && c.tickets.isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        expect(c.ticketsConfig.isJira, isTrue);
        expect(c.ticketsConfig.project, 'SPRIG');
        expect(await accounts.jira(jira.site), (email: _email, token: _token));
        expect(c.tickets.map((t) => t.id), ['SPRIG-2', 'SPRIG-1']);

        await tester.pumpWidget(const SizedBox());
        await settle(20);
      });
    }, timeout: slow);

    testWidgets('the sprint filter, and copying the settings of another repository', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<void> settle([int rounds = 8]) async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < rounds; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      }

      await tester.runAsync(() async {
        HttpOverrides.global = null;
        jira.add('In the sprint', sprints: [(2, 'Sprint 2', 'active')]);
        jira.add('Done last sprint', status: 'Done', sprints: [(1, 'Sprint 1', 'closed')]);
        // Another repository Sprig knows, set up for a different project on another site.
        final other = await Directory.systemTemp.createTemp('sprig_jira_other');
        addTearDown(() => other.delete(recursive: true).catchError((_) => other));
        await const TicketsConfig(
          provider: TicketsConfig.jira,
          site: 'https://example.atlassian.net',
          project: 'ABC',
          jql: 'project = ABC',
        ).write(other.path);
        c.otherRepos = () => [other.path, p.join(other.path, 'not-a-repo')];

        await accounts.setJira(jira.site, _email, _token);
        await c.refresh(selectHead: true);
        await loaded();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await settle();
        await tester.tap(find.text('Tickets'));
        await settle();

        // The project has sprints, so the filter is there; it starts on everything.
        expect(find.text('All sprints'), findsOneWidget);
        expect(find.text('Tickets: support Jira'), findsWidgets);
        expect(find.text('In the sprint'), findsWidgets);

        // The left panel lists the sprints, with the finished ones folded away.
        expect(find.text('Not in a sprint'), findsOneWidget);
        await tester.tap(find.text('FINISHED SPRINTS'));
        await settle(3);
        expect(find.text('Sprint 1'), findsOneWidget);
        await tester.tap(find.textContaining('Running sprint'));
        await settle(3);
        expect(find.text('In the sprint'), findsWidgets);
        expect(find.text('Tickets: support Jira'), findsNothing);
        expect(find.text('Blame view loses its scroll position'), findsNothing);

        // The tracker dialog offers the other repository's settings.
        final ctx = tester.element(find.byType(RepoPage));
        RepoActions(ctx, c).trackerSettings();
        await settle();
        await tester.tap(find.text('Copy the settings of another repository…'));
        await settle(3);
        expect(find.text('used by ${p.basename(other.path)}'), findsOneWidget);
        await tester.tap(find.text('ABC at example.atlassian.net'));
        await settle(3);
        String field(String label) => tester.widget<TextField>(find.widgetWithText(TextField, label)).controller!.text;
        expect(field('Site'), 'https://example.atlassian.net');
        expect(field('Project key'), 'ABC');
        expect(field('Issues to list (JQL, optional)'), 'project = ABC');
        Navigator.of(ctx).pop();

        await tester.pumpWidget(const SizedBox());
        await settle(20);
      });
    }, timeout: slow);

    // The body runs inside runAsync: the view starts real git processes and
    // talks to the fake server, and those only finish cleanly on the real clock.
    testWidgets('the Tickets view shows Jira\'s tickets and statuses', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<void> settle([int rounds = 8]) async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < rounds; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      }

      Future<void> waitFor(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        await settle();
      }

      await tester.runAsync(() async {
        HttpOverrides.global = null;
        await accounts.setJira(jira.site, _email, _token);
        await c.refresh(selectHead: true);
        await loaded();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await settle();

        await tester.tap(find.text('Tickets'));
        await waitFor(() => c.selectedTicket?.detailed ?? false);
        expect(find.textContaining('Jira · SPRIG at 127.0.0.1'), findsOneWidget);
        expect(find.text('Tickets: support Jira'), findsWidgets);
        expect(find.text('To Do'), findsOneWidget);
        expect(find.text('Start work'), findsOneWidget);

        // The status button lists where Jira lets the ticket go.
        await tester.tap(find.text('To Do'));
        await waitFor(() => find.text('In Review').evaluate().isNotEmpty);
        expect(find.text('In Review'), findsOneWidget);
        await tester.tap(find.text('In Review'));
        await waitFor(() => c.ticketsById['SPRIG-2']!.statusLabel == 'In Review');
        expect(c.ticketsById['SPRIG-2']!.status, TicketStatus.inProgress);

        // The tracker settings open from the left panel's Tracker section.
        final ctx = tester.element(find.byType(RepoPage));
        RepoActions(ctx, c).trackerSettings();
        await settle();
        expect(find.text('Ticket tracker'), findsOneWidget);
        expect(find.text('Test connection'), findsOneWidget);
        Navigator.of(ctx).pop();

        await tester.pumpWidget(const SizedBox());
        await settle(20);
      });
    }, timeout: slow);
  });
}

/// Deletes a test's temporary repository. On Windows a git process that is still
/// winding down keeps the folder in use for a moment, so this tries for a while.
Future<void> _removeTemp(Directory dir) async {
  for (var i = 0; i < 15; i++) {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }
}
