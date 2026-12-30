import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/credentials.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/secrets.dart';
import 'package:sprig/tickets/config.dart';
import 'package:sprig/tickets/filter.dart';
import 'package:sprig/tickets/github.dart';
import 'package:sprig/tickets/models.dart';
import 'package:sprig/tickets/store.dart';
import 'package:sprig/ui/actions.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/theme.dart';

/// The owner's token, and one of someone who may add issues but not label or assign them.
const _token = 'test-token';
const _guestToken = 'guest-token';

/// A stand-in for api.github.com with one public repository, acme/widget.
class FakeGitHub {
  late final HttpServer _server;
  final issues = <int, Map<String, dynamic>>{};
  final comments = <int, List<Map<String, dynamic>>>{};
  final repoLabels = <String>{'bug', 'enhancement', 'docs'};

  /// "METHOD path" of every request, its authorization, and the decoded bodies of the ones that had one.
  final requests = <String>[];
  final auths = <String?>[];
  final bodies = <Map<String, dynamic>>[];
  bool rateLimited = false;
  var _next = 1;

  String get api => 'http://127.0.0.1:${_server.port}';

  int add(
    String title, {
    List<String> labels = const [],
    List<String> assignees = const [],
    String body = '',
    bool closed = false,
    String? reason,
    String? type,
    bool pull = false,
  }) {
    final n = _next++;
    comments[n] = [];
    issues[n] = {
      'number': n,
      'title': title,
      'body': body,
      'state': closed ? 'closed' : 'open',
      'state_reason': reason,
      'labels': [
        for (final l in labels) {'name': l},
      ],
      'assignees': [
        for (final a in assignees) {'login': a},
      ],
      'type': type == null ? null : {'name': type},
      'created_at': '2026-12-20T10:00:00Z',
      'html_url': 'https://github.com/acme/widget/issues/$n',
      if (pull) 'pull_request': <String, dynamic>{},
    };
    return n;
  }

  void comment(int n, String who, String body) => comments[n]!.add({
    'user': {'login': who},
    'created_at': '2026-12-21T09:30:00Z',
    'body': body,
  });

  List<String> labelsOf(int n) => [for (final l in issues[n]!['labels'] as List) '${(l as Map)['name']}'];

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

  Map<String, dynamic> _issue(int n) => {...issues[n]!, 'comments': comments[n]!.length};

  Future<void> _handle(HttpRequest req) async {
    final path = Uri.decodeComponent(req.uri.path);
    final text = await utf8.decoder.bind(req).join();
    final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
    final auth = req.headers.value('authorization');
    requests.add('${req.method} $path');
    auths.add(auth);
    if (text.isNotEmpty) bodies.add(body);

    void reply(int status, [Object? json]) {
      req.response.statusCode = status;
      if (json != null) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(json));
      }
      req.response.close();
    }

    if (rateLimited) {
      req.response.headers.set('x-ratelimit-remaining', '0');
      return reply(403, {'message': 'API rate limit exceeded'});
    }
    final user = switch (auth) {
      'Bearer $_token' => 'sam',
      'Bearer $_guestToken' => 'guest',
      _ => null,
    };
    if (auth != null && user == null) return reply(401, {'message': 'Bad credentials'});
    if (path == '/user') return user == null ? reply(401, {'message': 'Requires authentication'}) : reply(200, {'login': user});
    if (!path.startsWith('/repos/acme/widget')) return reply(404, {'message': 'Not Found'});
    if (user == null && req.method != 'GET') return reply(401, {'message': 'Requires authentication'});
    final mayLabel = user == 'sam';
    final rest = path.substring('/repos/acme/widget'.length);

    void apply(int n) {
      final i = issues[n]!;
      for (final k in ['title', 'body', 'state', 'state_reason']) {
        if (body.containsKey(k)) i[k] = body[k];
      }
      if (body['type'] != null) i['type'] = {'name': body['type']};
      // As GitHub does, leave these out without a word for someone who may not set them.
      if (mayLabel && body['labels'] != null) {
        i['labels'] = [
          for (final l in body['labels'] as List) {'name': l},
        ];
      }
      if (mayLabel && body['assignees'] != null) {
        i['assignees'] = [
          for (final a in body['assignees'] as List) {'login': a},
        ];
      }
    }

    if (rest.isEmpty) {
      return reply(200, {
        'full_name': 'acme/widget',
        'has_issues': true,
        if (user != null) 'permissions': {'triage': mayLabel, 'push': mayLabel},
      });
    }
    if (rest.startsWith('/labels/')) {
      return repoLabels.contains(rest.substring(8)) ? reply(200, {'name': rest.substring(8)}) : reply(404, {'message': 'Not Found'});
    }
    if (rest == '/labels') {
      repoLabels.add('${body['name']}');
      return reply(201, body);
    }
    if (rest == '/issues' && req.method == 'GET') {
      final q = req.uri.queryParameters;
      final size = int.parse(q['per_page']!), page = int.parse(q['page']!);
      final all = issues.keys.toList().reversed.where((n) => q['state'] == 'all' || issues[n]!['state'] == q['state']);
      return reply(200, [for (final n in all.skip(size * (page - 1)).take(size)) _issue(n)]);
    }
    if (rest == '/issues') {
      final n = add('${body['title']}');
      apply(n);
      return reply(201, _issue(n));
    }
    final one = RegExp(r'^/issues/(\d+)(/comments)?$').firstMatch(rest);
    final n = int.tryParse(one?[1] ?? '');
    if (n == null || !issues.containsKey(n)) return reply(404, {'message': 'Not Found'});
    if (one![2] != null) {
      if (req.method == 'POST') {
        comment(n, user!, '${body['body']}');
        return reply(201, comments[n]!.last);
      }
      final size = int.parse(req.uri.queryParameters['per_page']!), page = int.parse(req.uri.queryParameters['page']!);
      return reply(200, comments[n]!.skip(size * (page - 1)).take(size).toList());
    }
    if (req.method == 'PATCH') apply(n);
    reply(200, _issue(n));
  }
}

void main() {
  test('repository names and addresses', () {
    for (final s in [
      'acme/widget',
      ' https://github.com/acme/widget ',
      'https://github.com/acme/widget.git',
      'https://sam@github.com/acme/widget.git',
      'https://github.com/acme/widget/issues/12?x=1',
      'github.com/acme/widget',
      'git@github.com:acme/widget.git',
      'ssh://git@github.com/acme/widget.git',
      'ssh://git@ssh.github.com:443/acme/widget.git',
    ]) {
      expect(parseGitHubRepo(s), 'acme/widget', reason: s);
    }
    for (final s in [
      '',
      'widget',
      'acme/',
      '../widget',
      'acme/..',
      'acme/widget/more',
      'git@bitbucket.org:acme/widget.git',
      'https://example.com/acme/widget',
      'https://notgithub.com/acme/widget',
      'https://github.com.example.com/acme/widget',
      'https://github.com/acme',
    ]) {
      expect(parseGitHubRepo(s), isNull, reason: s);
    }
  });

  test('"Mine" lists nothing while it isn\'t known who the user is', () {
    final t = Ticket(id: '#1', title: 'Unassigned', created: DateTime(2026));
    expect(const TicketFilter(scope: TicketScope.mine).matches(t, me: ''), isFalse);
  });

  group('GitHub store', () {
    late FakeGitHub hub;
    late GitHubTicketStore store;
    GitHubTicketStore storeWith(String? token, {String repo = 'acme/widget', int pageSize = 100}) =>
        GitHubTicketStore(GitHubClient(() async => token == null ? null : GitHubSignIn(token), api: hub.api), repo, pageSize: pageSize);
    Matcher problem(String text, {bool settings = false}) =>
        throwsA(isA<TicketStoreException>().having((e) => e.message, 'message', contains(text)).having((e) => e.needsSettings, 'needsSettings', settings));

    setUp(() async {
      hub = FakeGitHub();
      await hub.start();
      hub.add('Blame loses its place', labels: ['bug', 'ui', 'In Progress'], assignees: ['sam', 'kim'], body: 'Jumps to the **top**.\r\nOften.');
      hub.add('Support GitHub', labels: ['enhancement']);
      hub.add('A pull request', pull: true);
      hub.add('Write the guide', closed: true, reason: 'completed');
      hub.add('Rewrite it all', closed: true, reason: 'not_planned');
      hub.comment(1, 'kim', 'Seen here too');
      store = storeWith(_token);
    });
    tearDown(() => hub.stop());

    test('lists issues, not pull requests, with labels read as status and type', () async {
      final list = await store.load();
      expect(list.map((t) => t.id), ['#5', '#4', '#2', '#1']);
      expect(list.map((t) => t.status), [TicketStatus.done, TicketStatus.done, TicketStatus.open, TicketStatus.inProgress]);
      expect(list.map((t) => t.statusLabel), ['Closed as not planned', 'Closed', 'Open', 'In progress']);
      final t = list.last;
      expect((t.type, t.labels.join(), t.assignee, t.body), ('bug', 'ui', 'sam', 'Jumps to the **top**.\nOften.'));
      expect(t.detailed, isFalse, reason: 'it has a comment that the list came without');
      expect(list[2].detailed, isTrue);
      expect(list[2].type, 'feature');
      expect((store.userId, store.userName), ('sam', 'sam'));
      final full = await store.fetch(t);
      expect(full.comments.single.author, 'kim');
      expect(full.detailed, isTrue);
    });

    test('every open issue of a bigger repository is listed, and every comment', () async {
      for (var i = 0; i < 7; i++) {
        hub.add('Newer $i', closed: true);
        hub.comment(1, 'sam', 'Again $i');
      }
      final paged = storeWith(_token, pageSize: 3);
      final list = await paged.load();
      expect(list.where((t) => t.isOpen).map((t) => t.id), ['#2', '#1']);
      expect((await paged.fetch(list.last)).comments, hasLength(8));
    });

    test('ids in commit messages and branch names', () {
      List<String> ids(String s) => [for (final m in store.idPattern.allMatches(s)) store.normalizeId(m[0]!)];
      expect(ids('Fix #12, closes #3 (#4)'), ['#12', '#3', '#4']);
      expect(ids('feature/12-support-github'), ['#12']);
      expect(ids('origin/bugfix/7'), ['#7']);
      expect(ids("Merge branch 'feature/12-support'"), ['#12']);
      expect(ids('other/repo#12, a#1, #12abc, &#39; page.html/#5'), isEmpty);
      expect(ids('Merged in wip/x (pull request #19)'), isEmpty);
      expect(ids('12-bit samples, feature/2x-speed'), isEmpty);
      expect(Ticket(id: '#12', title: 'Fix it!', created: DateTime(2026)).branchName, 'feature/12-fix-it');
      expect(Ticket(id: '#12', title: 'Fix it!', created: DateTime(2026)).number, 12);
    });

    test('creates an issue', () async {
      final t = await store.create(Ticket(id: '', title: 'New', type: 'bug', labels: const ['ui'], assigneeId: 'sam', body: 'Text', created: DateTime(2026)));
      expect((t.id, t.type, t.labels.join(), t.assignee, t.body), ('#6', 'bug', 'ui', 'sam', 'Text'));
      expect(hub.labelsOf(6), ['ui', 'bug']);
    });

    test('an edit sends only what changed and keeps what Sprig shows elsewhere', () async {
      final was = await store.fetch((await store.load()).last);
      hub.bodies.clear();
      await store.save(was.copyWith(title: 'Blame scrolls away'), previous: was);
      expect(hub.bodies.single, {'title': 'Blame scrolls away'});

      // Someone else adds a label after the ticket was read.
      (hub.issues[1]!['labels'] as List).add({'name': 'urgent'});
      final t = await store.save(
        was.copyWith(type: 'feature', labels: ['docs'], assignee: '', assigneeId: ''),
        previous: was,
      );
      expect(hub.labelsOf(1).toSet(), {'In Progress', 'urgent', 'docs', 'enhancement'});
      expect(t.type, 'feature');
      expect(t.assignee, 'kim', reason: 'the other assignee stays');
      expect(t.comments, hasLength(1));

      hub.bodies.clear();
      await store.save(t, previous: t);
      expect(hub.bodies, isEmpty);
    });

    test('an issue type of the organization is read, and kept in step', () async {
      final n = hub.add('Typed', type: 'Bug');
      final t = (await store.load()).firstWhere((t) => t.id == '#$n');
      expect(t.type, 'bug');
      expect((await store.save(t.copyWith(type: 'task'), previous: t)).type, 'task');
      expect(hub.issues[n]!['type'], {'name': 'Task'});
    });

    test('moves between open, in progress and closed', () async {
      var t = (await store.load()).firstWhere((t) => t.id == '#2');
      Future<void> move(String name) async => t = await store.transition(t, (await store.transitions(t)).firstWhere((m) => m.name == name));

      await move('In progress');
      expect(t.status, TicketStatus.inProgress);
      expect(hub.repoLabels, contains('in progress'));
      expect(hub.labelsOf(2), ['enhancement', 'in progress']);
      await move('Close as not planned');
      expect((t.status, t.statusLabel), (TicketStatus.done, 'Closed as not planned'));
      expect(hub.labelsOf(2), ['enhancement']);
      await move('Open');
      expect(t.status, TicketStatus.open);
      await move('Done');
      expect(hub.issues[2]!['state_reason'], 'completed');

      t = await store.addComment(t, 'Shipped', author: 'sam');
      expect(t.comments.single.body, 'Shipped');
    });

    test('without a sign-in a public repository can be read, and a change asks for one', () async {
      final anonymous = storeWith(null);
      final list = await anonymous.load();
      expect(list, hasLength(4));
      expect(hub.auths, everyElement(isNull));
      final sent = hub.requests.length;
      await expectLater(anonymous.types(), problem('Sign in to GitHub', settings: true));
      await expectLater(anonymous.transitions(list.first), problem('Sign in to GitHub', settings: true));
      await expectLater(anonymous.addComment(list.first, 'x', author: ''), problem('Sign in to GitHub', settings: true));
      expect(hub.requests, hasLength(sent), reason: 'nothing is sent that GitHub would refuse');
    });

    test('a refused sign-in is asked for again once, then not sent any more', () async {
      final tokens = ['expired', _token];
      final renewed = GitHubTicketStore(
        GitHubClient(() async => GitHubSignIn(tokens.length > 1 ? tokens.removeAt(0) : tokens.first), api: hub.api),
        'acme/widget',
      );
      await renewed.load();
      expect(renewed.userName, 'sam');

      final revoked = storeWith('revoked');
      hub.auths.clear();
      expect(await revoked.load(), hasLength(4));
      expect(hub.auths.where((a) => a != null), hasLength(1));
      await expectLater(revoked.types(), problem('may have expired', settings: true));
    });

    test('someone who may not label is told so', () async {
      final guest = storeWith(_guestToken);
      final t = (await guest.load()).firstWhere((t) => t.id == '#2');
      final start = (await guest.transitions(t)).first;
      await expectLater(guest.transition(t, start), problem('you need triage or write access'));
    });

    test('problems come back as messages', () async {
      await expectLater(storeWith(null, repo: 'acme/secret').load(), problem('If it is private, sign in first', settings: true));
      await expectLater(storeWith(_token, repo: 'acme/secret').load(), problem('or your sign-in can\'t see it', settings: true));
      hub.rateLimited = true;
      await expectLater(storeWith(null).load(), problem('only a few requests an hour', settings: true));
      await expectLater(storeWith(_token).load(), problem('limiting requests'));
      expect(() => GitHubClient(() async => null, api: 'http://example.com').send('GET', '/user'), problem('only talks to GitHub over https'));
    });
  });

  group('a repository on GitHub', () {
    late Directory dir;
    late FakeGitHub hub;
    late RepoController c;
    late TicketAccounts accounts;
    const slow = Timeout(Duration(minutes: 3));

    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: dir.path);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    /// Gives the repository a credential helper with this token. The empty entry
    /// drops the computer's own helpers, so no real sign-in is ever used here.
    Future<void> gitHas(String? token) async {
      await git(['config', '--replace-all', 'credential.helper', '']);
      if (token != null) await git(['config', '--add', 'credential.helper', '!f() { test "\$1" = get && echo username=sam && echo password=$token; }; f']);
    }

    Future<void> loaded() async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while ((c.ticketsLoading || (c.tickets.isEmpty && c.ticketsError == null)) && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 30));
      }
    }

    setUp(() async {
      hub = FakeGitHub();
      await hub.start();
      hub.add('Blame loses its place', labels: ['bug'], assignees: ['sam']);
      hub.add('Support GitHub');
      dir = await Directory.systemTemp.createTemp('sprig_github');
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      await git(['remote', 'add', 'origin', 'git@bitbucket.org:acme/old.git']);
      await git(['remote', 'add', 'github', 'https://github.com/acme/widget.git']);
      await gitHas(_token);
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('one\n');
      await git(['add', '-A']);
      await git(['commit', '-qm', 'Keep the place, fixes #1']);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      accounts = TicketAccounts(prefs, PrefsSecretStore(prefs));
      c = RepoController(GitRepository(dir.path))
        ..accounts = accounts
        ..gitHubApi = hub.api;
    });

    tearDown(() async {
      c.dispose();
      await hub.stop();
      await _removeTemp(dir);
    });

    const config = TicketsConfig(provider: TicketsConfig.github, repo: 'acme/widget');

    test('.tickets.json is read and written, and can\'t name a server or anything but a repository', () async {
      await config.write(dir.path);
      expect(jsonDecode(File(p.join(dir.path, TicketsConfig.fileName)).readAsStringSync()), {'provider': 'github', 'repo': 'acme/widget'});
      expect(TicketsConfig.read(dir.path).signature, config.signature);
      for (final bad in ['../../user', 'https://example.com/acme/widget', '']) {
        expect(TicketsConfig.fromJson({'provider': 'github', 'repo': bad}).repo, '', reason: bad);
      }
      File(p.join(dir.path, TicketsConfig.fileName)).writeAsStringSync('{"provider": "github"}');
      await c.refresh();
      expect(c.ticketsError, contains('not the repository'));
    });

    test('git\'s sign-in is found, and none is an answer too', () async {
      final creds = GitCredentials(dir.path);
      expect((await creds.find('github.com'))!.password, _token);
      await gitHas(null);
      expect(await creds.find('github.com'), isNull);
    });

    test('the repository comes from the remotes, the original before a fork', () async {
      expect(await c.gitHubRepoFromRemotes(), 'acme/widget');
      await git(['remote', 'add', 'upstream', 'git@github.com:original/widget.git']);
      expect(await c.gitHubRepoFromRemotes(), 'original/widget');
    });

    test('tickets load with git\'s sign-in, link to commits, and change on GitHub only', () async {
      await config.write(dir.path);
      await git(['add', '-A']);
      await git(['commit', '-qm', 'Use GitHub tickets']);
      await c.refresh(selectHead: true);
      await loaded();
      expect(c.tickets.map((t) => t.id), ['#2', '#1']);
      expect(c.ticketUser, 'sam');
      expect(c.ticketsIn('Keep the place, fixes #1').single.title, 'Blame loses its place');
      expect((await c.commitsFor(c.ticketsById['#1']!)).single.subject, 'Keep the place, fixes #1');

      final t = await c.createTicket(Ticket(id: '', title: 'From Sprig', created: DateTime.now()));
      expect(t!.id, '#3');
      await git(['branch', t.branchName]);
      await c.refresh();
      expect(c.branchesFor(t).single.name, 'feature/3-from-sprig');
      expect(c.workingChanges, isEmpty);
    });

    test('a token pasted into Sprig comes before git\'s, and signing in takes effect at once', () async {
      await gitHas(null);
      await config.write(dir.path);
      await c.refresh();
      await loaded();
      expect(c.tickets, hasLength(2));
      expect(c.ticketUser, '');
      expect(await c.ticketTypes(), isNull);
      expect(c.ticketsNeedSettings, isTrue);

      await accounts.setGitHubToken(_token);
      await c.setTicketsConfig(config);
      expect(c.ticketUser, 'sam');
      expect(c.ticketsError, isNull);
      expect(await c.ticketTypes(), Ticket.types);
      await accounts.forgetGitHubToken();
      expect(await accounts.gitHubToken(), isNull);
    });

    testWidgets('setting up GitHub from the dialog, then starting work', (tester) async {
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
        await c.refresh(selectHead: true);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await settle();
        await tester.tap(find.text('Tickets'));
        await settle();
        await tester.tap(find.text('Use GitHub or Jira instead…'));
        await settle();
        await tester.tap(find.text('GitHub'));
        await waitFor(() => find.textContaining('the GitHub sign-in git already has').evaluate().isNotEmpty);

        // Nothing to fill in: the repository and the sign-in are already there.
        expect(tester.widget<TextField>(find.widgetWithText(TextField, 'Repository')).controller!.text, 'acme/widget');
        expect(find.textContaining('the GitHub sign-in git already has'), findsOneWidget);
        expect(find.textContaining('Still needed'), findsNothing);
        expect(find.text('Site'), findsNothing);
        await tester.tap(find.text('Test connection'));
        await waitFor(() => find.textContaining('Signed in as').evaluate().isNotEmpty);
        expect(find.text('Signed in as sam with git\'s sign-in. acme/widget was found.'), findsOneWidget);

        await tester.tap(find.text('Save'));
        await waitFor(() => c.tickets.isNotEmpty);
        expect(c.ticketsConfig.isGitHub, isTrue);
        expect(find.textContaining('GitHub · acme/widget'), findsOneWidget);

        c.openTicket('#2');
        await settle();
        await tester.tap(find.text('Start work'));
        await settle();
        expect(find.text('feature/2-support-github'), findsOneWidget);
        await tester.tap(find.text('Start'));
        await waitFor(() => c.ticketsById['#2']!.status == TicketStatus.inProgress);
        expect(hub.labelsOf(2), ['in progress']);
        expect(c.state.currentBranch, 'feature/2-support-github');
        expect(find.text('On its branch'), findsOneWidget);

        // Without a sign-in the dialog says so and offers to sign in or paste a token.
        await gitHas(null);
        RepoActions(tester.element(find.byType(RepoPage)), c).trackerSettings();
        await waitFor(() => find.text('Sign in…').evaluate().isNotEmpty);
        await tester.tap(find.text('Sign in…'));
        await waitFor(() => find.textContaining('has no way to ask').evaluate().isNotEmpty);
        expect(find.textContaining('has no way to ask'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextField, 'GitHub token (optional)'), _guestToken);
        await settle(2);
        await tester.tap(find.text('Test connection'));
        await waitFor(() => find.textContaining('Signed in as guest').evaluate().isNotEmpty);
        expect(find.textContaining('but not labels'), findsOneWidget);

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
