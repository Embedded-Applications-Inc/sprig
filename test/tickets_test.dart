import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/tickets/local_store.dart';
import 'package:sprig/tickets/models.dart';
import 'package:sprig/ui/actions.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/theme.dart';
import 'package:sprig/ui/ticket_chip.dart';
import 'package:sprig/ui/tickets_view.dart';

/// Local tickets: the file format, the store, and the Tickets view.
void main() {
  group('ticket files', () {
    test('a ticket survives being written and read back', () {
      final t = Ticket(
        id: 'T-12',
        title: 'Blame: scroll position is lost #1',
        status: TicketStatus.inProgress,
        type: 'bug',
        assignee: 'Sam Lee',
        labels: const ['ui', 'needs, care'],
        created: DateTime(2026, 12, 20),
        body: 'Steps:\n\n- open blame\n- refresh',
        comments: [
          TicketComment(author: 'Sam Lee', date: DateTime(2026, 12, 21, 14, 5), body: 'Only with "whole file" on.'),
          TicketComment(author: 'Ana', date: DateTime(2026, 12, 22, 9, 0), body: 'Confirmed.\n\nSecond paragraph.'),
        ],
      );
      final text = LocalTicketStore.format(t);
      // A title that YAML would misread is quoted.
      expect(text, contains('title: "Blame: scroll position is lost #1"'));
      expect(text, contains('status: in-progress'));
      expect(text, contains('### Sam Lee, 2026-12-21 14:05'));

      final back = LocalTicketStore.parse(text, fileName: 'T-12-blame.md')!;
      expect(back.id, 'T-12');
      expect(back.title, t.title);
      expect(back.status, TicketStatus.inProgress);
      expect(back.type, 'bug');
      expect(back.assignee, 'Sam Lee');
      expect(back.labels, ['ui', 'needs, care']);
      expect(back.created, DateTime(2026, 12, 20));
      expect(back.body, t.body);
      expect(back.comments.map((c) => c.author), ['Sam Lee', 'Ana']);
      expect(back.comments.first.date, DateTime(2026, 12, 21, 14, 5));
      expect(back.comments.last.body, 'Confirmed.\n\nSecond paragraph.');
      expect(LocalTicketStore.format(back), text);
    });

    test('a file written by hand is read, and fields Sprig does not know are kept', () {
      const text =
          '---\r\n'
          'id: t-7\r\n'
          "title: 'It''s slow'\r\n"
          'status: In Progress\r\n'
          'priority: high\r\n'
          'labels:\r\n'
          '  - perf\r\n'
          '  - "big repos"\r\n'
          '---\r\n'
          '\r\n'
          'Body text.\r\n';
      final t = LocalTicketStore.parse(text, fileName: 'T-7-slow.md', fallbackDate: DateTime(2026, 1, 2))!;
      expect(t.id, 'T-7');
      expect(t.title, "It's slow");
      expect(t.status, TicketStatus.inProgress);
      expect(t.type, 'task');
      expect(t.labels, ['perf', 'big repos']);
      expect(t.created, DateTime(2026, 1, 2));
      expect(t.body, 'Body text.');
      expect(t.extra, {'priority': 'high'});
      expect(LocalTicketStore.format(t), contains('priority: high'));
    });

    test('without front matter the id comes from the file name and the title from the heading', () {
      final t = LocalTicketStore.parse('# Tidy the toolbar\n\nToo many buttons.\n', fileName: 'T-3-toolbar.md')!;
      expect(t.id, 'T-3');
      expect(t.title, 'Tidy the toolbar');
      expect(t.body, 'Too many buttons.');
      // Other notes in the folder aren't tickets.
      expect(LocalTicketStore.parse('# About this folder\n', fileName: 'README.md'), isNull);
    });

    test('a "## Comments" heading followed by other text stays in the body', () {
      final t = LocalTicketStore.parse('---\nid: T-1\ntitle: x\n---\n\nIntro\n\n## Comments\n\nNot a comment header.\n')!;
      expect(t.comments, isEmpty);
      expect(t.body, contains('Not a comment header.'));
    });

    test('status words', () {
      expect(TicketStatus.parse('open'), TicketStatus.open);
      expect(TicketStatus.parse('in_progress'), TicketStatus.inProgress);
      expect(TicketStatus.parse('Closed'), TicketStatus.done);
      expect(TicketStatus.parse('whatever'), TicketStatus.open);
    });

    test('branch names', () {
      Ticket t(String title, String type) => Ticket(id: 'T-12', title: title, type: type, created: DateTime(2026));
      expect(t('Blame view loses its scroll position!', 'bug').branchName, 'bugfix/T-12-blame-view-loses-its-scroll-position');
      expect(t('Add tickets', 'feature').branchName, 'feature/T-12-add-tickets');
      expect(t('Add tickets', 'task').branchName, 'feature/T-12-add-tickets');
      expect(t('???', 'task').branchName, 'feature/T-12');
      expect(slugify('A very long title that goes on and on past the limit of forty').length, lessThanOrEqualTo(40));
    });

    test('ids are found in commit messages and branch names', () {
      List<String> ids(String s) => [for (final m in LocalTicketStore.idRegExp.allMatches(s)) m[0]!.toUpperCase()];
      expect(ids('T-12: fix the blame view (see T-3)'), ['T-12', 'T-3']);
      expect(ids('feature/T-12-fix'), ['T-12']);
      expect(ids('bugfix/t-12-fix'), ['T-12']);
      expect(ids('SPRINT-12 and ART-3 and T-12a'), isEmpty);
      expect(ids('T-123'), ['T-123']);
    });

    test('numbers and duplicates', () {
      expect(LocalTicketStore.highestNumber(['.tickets/T-3-a.md', '.tickets/T-12.md', '.tickets/README.md']), 12);
      expect(LocalTicketStore.highestNumber(const []), 0);
      Ticket t(String id) => Ticket(id: id, title: id, created: DateTime(2026));
      expect(LocalTicketStore.duplicateIds([t('T-1'), t('T-2'), t('T-1')]), {'T-1'});
    });

    test('the message for a tickets commit names what changed', () {
      FileChange f(String name, ChangeKind k) => FileChange(path: '.tickets/$name', kind: k);
      expect(
        RepoActions.ticketCommitMessage([
          f('T-4-new.md', ChangeKind.untracked),
          f('T-2-old.md', ChangeKind.modified),
          f('T-3-other.md', ChangeKind.modified),
          f('T-1-gone.md', ChangeKind.deleted),
        ]),
        'tickets: add T-4; update T-2, T-3; remove T-1',
      );
    });
  });

  group('in a repository', () {
    // Each of these runs dozens of git commands, which is slow on a busy Windows machine.
    const slow = Timeout(Duration(minutes: 3));

    late Directory dir;
    late GitRepository repo;
    late RepoController c;

    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: dir.path);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    Ticket draft(String title, {String type = 'task'}) =>
        Ticket(id: '', title: title, type: type, assignee: 'Tester', created: DateTime(2026, 12, 20));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sprig_tickets');
      repo = GitRepository(dir.path);
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('one\n');
      await git(['add', '-A']);
      await git(['commit', '-qm', 'first']);
      c = RepoController(repo);
    });

    tearDown(() async {
      c.dispose();
      await _removeTemp(dir);
    });

    test('new tickets are numbered in order and show up as uncommitted files', () async {
      await c.refresh(selectHead: true);
      expect(c.tickets, isEmpty);
      expect(c.userName, 'Tester');

      final a = (await c.createTicket(draft('Fix the blame view', type: 'bug')))!;
      final b = (await c.createTicket(draft('Add tickets')))!;
      expect([a.id, b.id], ['T-1', 'T-2']);
      expect(a.path, '.tickets/T-1-fix-the-blame-view.md');
      expect(File(p.join(dir.path, a.path!)).existsSync(), isTrue);
      expect(c.tickets.map((t) => t.id), ['T-1', 'T-2']);
      expect(c.openTicketCount, 2);
      expect(c.selectedTicket?.id, 'T-2');
      expect(c.ticketChanges.map((f) => f.path), ['.tickets/T-1-fix-the-blame-view.md', '.tickets/T-2-add-tickets.md']);

      // Editing keeps the file where it is, even when the title changes.
      await c.saveTicket(c.ticketsById['T-1']!.copyWith(title: 'Fix blame', status: TicketStatus.done));
      expect(c.ticketsById['T-1']!.title, 'Fix blame');
      expect(c.ticketsById['T-1']!.path, a.path);
      expect(c.openTicketCount, 1);
    }, timeout: slow);

    test('committing the tickets leaves other changes alone, and a deleted ticket\'s number is not reused', () async {
      await c.refresh(selectHead: true);
      await c.createTicket(draft('One'));
      await c.createTicket(draft('Two'));
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('changed\n');
      await c.refresh();
      expect(c.workingChanges, hasLength(3));

      await repo.commit(RepoActions.ticketCommitMessage(c.ticketChanges), c.ticketChanges);
      await c.refresh();
      expect(c.ticketChanges, isEmpty);
      expect(c.workingChanges.single.path, 'a.txt');
      expect(c.commits.first.subject, 'tickets: add T-1, T-2');

      await c.deleteTicket(c.ticketsById['T-2']!);
      expect(c.tickets.map((t) => t.id), ['T-1']);
      await repo.commit('tickets: remove T-2', c.ticketChanges);
      final next = (await c.createTicket(draft('Three')))!;
      expect(next.id, 'T-3');
    }, timeout: slow);

    test('a ticket lists the commits and branches that mention it', () async {
      await c.refresh(selectHead: true);
      final t = (await c.createTicket(draft('Fix the blame view', type: 'bug')))!;
      await c.createTicket(draft('Other'));
      await git(['add', '-A']);
      await git(['commit', '-qm', 'tickets: add T-1, T-2']);
      await git(['checkout', '-q', '-b', t.branchName]);
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('two\n');
      await git(['commit', '-qam', 'T-1: keep the scroll position']);
      File(p.join(dir.path, 'a.txt')).writeAsStringSync('three\n');
      await git(['commit', '-qam', 'unrelated, mentions T-11 only']);
      await c.refresh();

      // The commit that only added the ticket files isn't work on the ticket.
      expect((await c.commitsFor(c.ticketsById['T-1']!)).map((x) => x.subject), ['T-1: keep the scroll position']);
      expect(c.branchesFor(c.ticketsById['T-1']!).map((r) => r.name), ['bugfix/T-1-fix-the-blame-view']);
      expect(c.branchesFor(c.ticketsById['T-2']!), isEmpty);
      expect(c.ticketsIn('bugfix/T-1-fix-the-blame-view').single.id, 'T-1');
      expect(c.ticketsIn('T-9 is not a ticket here'), isEmpty);
    }, timeout: slow);

    test('two tickets with one id are flagged and the newer can be renumbered', () async {
      final folder = Directory(p.join(dir.path, '.tickets'))..createSync();
      File(p.join(folder.path, 'T-1-mine.md')).writeAsStringSync('---\nid: T-1\ntitle: Mine\ncreated: 2026-12-01\n---\n');
      File(p.join(folder.path, 'T-1-theirs.md')).writeAsStringSync('---\nid: T-1\ntitle: Theirs\ncreated: 2026-12-05\n---\n');
      await c.refresh(selectHead: true);
      expect(c.duplicateTicketIds, {'T-1'});

      final newer = c.tickets.firstWhere((t) => t.title == 'Theirs');
      final moved = (await c.renumberTicket(newer))!;
      expect(moved.id, 'T-2');
      expect(moved.path, '.tickets/T-2-theirs.md');
      expect(c.duplicateTicketIds, isEmpty);
      expect(c.tickets.map((t) => '${t.id} ${t.title}'), ['T-1 Mine', 'T-2 Theirs']);
      expect(File(p.join(folder.path, 'T-1-theirs.md')).existsSync(), isFalse);
    }, timeout: slow);

    // The body runs inside runAsync: the view starts real git processes, and
    // those only finish cleanly on the real clock.
    testWidgets('the Tickets view, chips in the log, and Start work', (tester) async {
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

      /// Pumps until [done] holds (git can be slow when the whole suite runs), then settles.
      Future<void> waitFor(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        await settle();
      }

      await tester.runAsync(() async {
        await c.refresh(selectHead: true);
        await c.createTicket(
          Ticket(
            id: '',
            title: 'Fix the blame view',
            type: 'bug',
            assignee: 'Tester',
            labels: const ['ui'],
            created: DateTime.now(),
            body: '## Steps\n\n- [x] open `blame`\n- [ ] refresh\n\nSee **T-2** too.',
          ),
        );
        await c.createTicket(draft('Add tickets'));
        File(p.join(dir.path, 'a.txt')).writeAsStringSync('two\n');
        await git(['add', '-A']);
        await git(['commit', '-qm', 'T-1: start on the blame view']);
        await c.refresh(selectHead: true);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
          ),
        );
        await settle();

        // The id in the commit subject is a chip, in the list and in the details.
        expect(find.byType(TicketChip), findsWidgets);
        expect(find.byType(TicketsView, skipOffstage: false), findsOneWidget);
        expect(c.mode, RepoMode.git);

        // The toolbar button shows the tickets.
        await tester.tap(find.text('Tickets'));
        await settle();
        expect(c.mode, RepoMode.tickets);
        expect(find.text('Add tickets'), findsWidgets);
        expect(find.text('Fix the blame view'), findsWidgets);
        // Local tickets have no sprints, so there is no sprint filter.
        expect(find.text('All sprints'), findsNothing);

        // Clicking a chip in the log opens that ticket, with its description and the commits that mention it.
        c.setMode(RepoMode.git);
        await settle();
        await tester.tap(find.byType(TicketChip).first);
        await waitFor(() => find.text('T-1: start on the blame view').evaluate().isNotEmpty);
        expect(c.mode, RepoMode.tickets);
        expect(c.selectedTicket?.id, 'T-1');
        expect(find.text('Steps'), findsOneWidget);
        expect(find.text('T-1: start on the blame view'), findsOneWidget);
        expect(find.text('Start work'), findsOneWidget);

        // Start work makes the branch and moves the ticket on.
        final ctx = tester.element(find.byType(RepoPage));
        final started = RepoActions(ctx, c).startWork(c.ticketsById['T-1']!);
        await settle();
        expect(find.text('Start work on T-1'), findsOneWidget);
        await tester.tap(find.text('Start'));
        await settle();
        await started;
        await settle();
        expect(c.state.currentBranch, 'bugfix/T-1-fix-the-blame-view');
        expect(c.ticketsById['T-1']!.status, TicketStatus.inProgress);
        expect(find.text('On its branch'), findsOneWidget);

        // A comment is written into the file, which then counts as an uncommitted ticket change.
        await tester.enterText(find.widgetWithText(TextField, 'Add a comment  (Ctrl+Enter)'), 'Looks like a **race**.');
        await tester.pump();
        await tester.tap(find.text('Comment'));
        await waitFor(() => c.ticketsById['T-1']!.comments.isNotEmpty && c.ticketChanges.isNotEmpty);
        expect(c.ticketsById['T-1']!.comments.single.author, 'Tester');
        expect(File(p.join(dir.path, c.ticketsById['T-1']!.path!)).readAsStringSync(), contains('Looks like a **race**.'));
        expect(find.text('1 uncommitted ticket change'), findsOneWidget);

        // Let tooltip/menu timers run out before the test ends.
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
