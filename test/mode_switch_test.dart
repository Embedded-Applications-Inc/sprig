import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/tickets/filter.dart';
import 'package:sprig/tickets/models.dart';
import 'package:sprig/ui/files_sidebar.dart';
import 'package:sprig/ui/notes_dialog.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/sidebar.dart';
import 'package:sprig/ui/theme.dart';
import 'package:sprig/ui/tickets_sidebar.dart';

/// The Git | Tickets | Files switch: each mode has its own toolbar, left panel, shortcuts and status line.
void main() {
  const old = TicketSprint(id: '1', name: 'Sprint 1', state: 'closed');
  const now = TicketSprint(id: '2', name: 'Sprint 2', state: 'active');
  const next = TicketSprint(id: '3', name: 'Sprint 3', state: 'future');
  Ticket ticket(int n, String title, {TicketStatus status = TicketStatus.open, String assignee = '', List<TicketSprint> sprints = const []}) =>
      Ticket(id: 'T-$n', title: title, status: status, assignee: assignee, sprints: sprints, created: DateTime(2026, 12, n));
  final tickets = [
    ticket(1, 'Alpha', status: TicketStatus.done, sprints: [old]),
    ticket(2, 'Bravo', assignee: 'Sam', sprints: [old, now]),
    ticket(3, 'Charlie', status: TicketStatus.inProgress, sprints: [next]),
    ticket(4, 'Delta', assignee: 'sam'),
  ];

  group('TicketFilter', () {
    List<String> ids(TicketFilter f) => f.apply(tickets, me: 'Sam').map((t) => t.id).toList();

    test('scope, sprint and text combine; in progress comes first, then newest', () {
      expect(ids(const TicketFilter()), ['T-3', 'T-4', 'T-2']);
      expect(ids(const TicketFilter(scope: TicketScope.mine)), ['T-4', 'T-2']);
      expect(ids(const TicketFilter(scope: TicketScope.all)), ['T-3', 'T-4', 'T-2', 'T-1']);
      expect(ids(const TicketFilter(sprint: TicketFilter.runningSprint)), ['T-2']);
      expect(ids(const TicketFilter(sprint: TicketFilter.noSprint)), ['T-4']);
      expect(ids(const TicketFilter(sprint: '1')), ['T-2']);
      expect(ids(const TicketFilter(scope: TicketScope.all, sprint: '1', text: ' ALPHA ')), ['T-1']);
    });

    test('sprints are listed running, planned, finished, and one that is gone is dropped', () {
      final sprints = TicketFilter.sprintsOf(tickets);
      expect(sprints.map((s) => s.id), ['2', '3', '1']);
      expect(const TicketFilter(sprint: '1').validFor(sprints).sprint, '1');
      expect(const TicketFilter(scope: TicketScope.all, sprint: '9', text: 'x').validFor(sprints).sprint, isNull);
      expect(const TicketFilter(scope: TicketScope.all, sprint: '9', text: 'x').validFor(sprints).text, 'x');
      expect(const TicketFilter(sprint: TicketFilter.runningSprint).validFor([old]).sprint, isNull);
      expect(const TicketFilter(sprint: TicketFilter.noSprint).validFor([]).sprint, isNull);
    });
  });

  group('the page', () {
    late Directory dir;
    late RepoController c;

    // The state is filled in by hand, so nothing here waits for git.
    setUp(() {
      dir = Directory.systemTemp.createTempSync('sprig_modes');
      c = RepoController(GitRepository(dir.path))
        ..state = const RepoState(headHash: 'abcdef1234567890', currentBranch: 'main')
        ..userName = 'Sam'
        ..workingChanges = const [FileChange(path: 'a.txt', kind: ChangeKind.modified)]
        ..hasRelease = true
        ..tickets = tickets;
    });
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // A git process may still be winding down; the folder is empty.
      }
    });

    Future<void> pump(WidgetTester tester, {double width = 1600}) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('each mode shows its own controls, and the switch goes both ways', (tester) async {
      await pump(tester);
      for (final s in ['Fetch', 'Pull', 'Push', 'Commit', 'Stash', 'Branch', 'Build', 'main']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.byType(TicketsSidebar), findsNothing);
      expect(find.textContaining('branches'), findsWidgets);

      await tester.tap(find.text('Tickets'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.mode, RepoMode.tickets);
      for (final s in ['Fetch', 'Pull', 'Push', 'Commit', 'Stash', 'Branch']) {
        expect(find.text(s), findsNothing, reason: s);
      }
      for (final s in ['New ticket', 'Build', 'main', '3 of 4 tickets shown']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
      expect(find.byType(Sidebar), findsNothing);
      expect(find.byType(TicketsSidebar), findsOneWidget);

      await tester.tap(find.text('Git'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.mode, RepoMode.git);
      expect(find.text('Fetch'), findsOneWidget);
      expect(find.byType(Sidebar), findsOneWidget);
    });

    testWidgets('the left panel filters the list', (tester) async {
      c.mode = RepoMode.tickets;
      await pump(tester);
      await tester.tap(find.text('Mine'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.shownTickets.map((t) => t.id), ['T-4', 'T-2']);
      await tester.tap(find.textContaining('Running sprint'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.shownTickets.map((t) => t.id), ['T-2']);
      expect(find.text('Charlie'), findsNothing);

      // Finished sprints are there, folded away.
      expect(find.text('Sprint 1'), findsNothing);
      await tester.tap(find.text('FINISHED SPRINTS'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Sprint 1'), findsOneWidget);
    });

    testWidgets('shortcuts follow the mode', (tester) async {
      await pump(tester);
      await ctrl(tester, LogicalKeyboardKey.digit2);
      expect(c.mode, RepoMode.tickets);

      // Ctrl+K has no button here, so it does nothing.
      await ctrl(tester, LogicalKeyboardKey.keyK);
      expect(find.byType(Dialog), findsNothing);

      await ctrl(tester, LogicalKeyboardKey.keyF);
      final search = find.byKey(const ValueKey('ticket search'));
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
      await tester.enterText(search, 'delta');
      await tester.pump();
      expect(find.text('1 of 4 tickets shown'), findsOneWidget);

      // The search box goes away with its mode; the shortcuts must keep working, and the text must stay.
      await ctrl(tester, LogicalKeyboardKey.digit1);
      expect(c.mode, RepoMode.git);
      await ctrl(tester, LogicalKeyboardKey.keyF);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('log search'))).focusNode!.hasFocus, isTrue);
      await ctrl(tester, LogicalKeyboardKey.digit2);
      expect(tester.widget<TextField>(search).controller!.text, 'delta');
    });

    testWidgets('the Files mode has its own panel and filter, which does not keep the focus', (tester) async {
      await pump(tester);
      await ctrl(tester, LogicalKeyboardKey.digit3);
      expect(c.mode, RepoMode.files);
      expect(find.byType(FilesSidebar), findsOneWidget);
      expect(find.byType(Sidebar), findsNothing);
      for (final s in ['Fetch', 'Commit', 'New ticket']) {
        expect(find.text(s), findsNothing, reason: s);
      }
      expect(find.text('Build'), findsOneWidget);
      await ctrl(tester, LogicalKeyboardKey.keyK);
      expect(find.byType(Dialog), findsNothing);

      await ctrl(tester, LogicalKeyboardKey.keyF);
      final focus = tester.widget<TextField>(find.byKey(const ValueKey('file filter'))).focusNode!;
      expect(focus.hasFocus, isTrue);
      await ctrl(tester, LogicalKeyboardKey.digit1);
      expect(c.mode, RepoMode.git);
      expect(focus.hasFocus, isFalse);
      await ctrl(tester, LogicalKeyboardKey.digit2);
      expect(c.mode, RepoMode.tickets);
    });

    testWidgets('the notes open in every mode, with the button or Ctrl+4', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pump(tester);
      await ctrl(tester, LogicalKeyboardKey.digit4);
      expect(find.byType(NotesDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(NotesDialog), findsNothing);

      await ctrl(tester, LogicalKeyboardKey.digit2);
      await tester.tap(find.byIcon(Icons.sticky_note_2_outlined));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(NotesDialog), findsOneWidget);
    });

    testWidgets('the toolbar fits at any width, with a long branch name', (tester) async {
      const branch = 'feature/SPRIG-1234-a-branch-name-that-goes-on-and-on';
      c.state = const RepoState(headHash: 'abcdef1234567890', currentBranch: branch);
      c.refs = const [
        GitRef(kind: RefKind.localBranch, name: branch, fullName: 'refs/heads/$branch', target: 'abc', isCurrent: true, ahead: 12, behind: 3),
      ];
      c.scope = LogScope.current; // its button is labelled with the branch name
      for (final mode in RepoMode.values) {
        c.mode = mode;
        for (var w = 900.0; w <= 1700; w += 50) {
          await pump(tester, width: w);
          expect(tester.takeException(), isNull, reason: '${mode.name} at $w');
          final box = switch (mode) {
            RepoMode.git => 'log search',
            RepoMode.tickets => 'ticket search',
            RepoMode.files => 'file filter',
          };
          final search = tester.getSize(find.byKey(ValueKey(box))).width;
          if (w >= 1000) expect(search, greaterThan(100), reason: '${mode.name} at $w');
          for (final label in ['Tickets', 'Files']) {
            expect(find.text(label), w < 1085 ? findsNothing : findsOneWidget);
          }
        }
      }
    });
  });
}
