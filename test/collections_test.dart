import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/collections.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/main.dart';
import 'package:sprig/ui/repo_page.dart';

/// Collections: named sets of repositories that open as a group of tabs behind a colored chip.
///
/// The widget test bodies run inside runAsync: opening a tab starts real git processes, and those
/// only finish cleanly on the real clock.
void main() {
  group('tabBarRuns', () {
    test('keeps loose tabs in place and gathers a group where its first tab is', () {
      // Records compare lists by identity, so compare them as text.
      expect(
        [
          for (final r in tabBarRuns([null, 'g', null, 'g', 'h'])) '$r',
        ],
        ['(null, [0])', '(g, [1, 3])', '(null, [2])', '(h, [4])'],
      );
    });

    test('no tabs, no runs', () => expect(tabBarRuns([]), isEmpty));
  });

  group('RepoCollection', () {
    test('round-trips through JSON', () {
      final saved = RepoCollection.encode([
        RepoCollection(id: '1', name: 'Work', color: 3, paths: ['/a', '/b']),
      ]);
      final back = RepoCollection.decode(saved).single;
      expect((back.id, back.name, back.color), ('1', 'Work', 3));
      expect(back.paths, ['/a', '/b']);
    });

    test('unreadable saved data gives no collections', () {
      expect(RepoCollection.decode('not json'), isEmpty);
      expect(RepoCollection.decode(null), isEmpty);
    });
  });

  late Directory a, b, c;
  late String rootA, rootB, rootC;
  final missing = p.join(Directory.systemTemp.path, 'sprig_collection_gone_${DateTime.now().microsecondsSinceEpoch}');
  final menu = find.byType(PopupMenuItem<int>);

  Future<Directory> repo(String prefix) async {
    final d = await Directory.systemTemp.createTemp(prefix);
    final r = await Process.run('git', ['init', '-q', '-b', 'main'], workingDirectory: d.path);
    if (r.exitCode != 0) fail('git init: ${r.stderr}');
    return d;
  }

  Future<void> settle(WidgetTester tester, {int rounds = 8}) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < rounds; i++) {
      await Future.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
  }

  /// Pumps until [done] holds (git can be slow when the whole suite runs), then settles.
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
    await settle(tester);
  }

  Future<void> click(WidgetTester tester, Finder f, {int buttons = kPrimaryButton}) async {
    await tester.tap(f, buttons: buttons);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<SharedPreferences> pumpApp(WidgetTester tester, Map<String, Object> values) async {
    tester.view.physicalSize = const Size(2400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(values);
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(SprigApp(prefs: prefs));
    await settle(tester);
    return prefs;
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, rounds: 40);
  }

  String work(List<String> paths) => RepoCollection.encode([
    RepoCollection(id: 'c1', name: 'Work', paths: paths),
  ]);

  Map<String, dynamic> openGroups(SharedPreferences prefs) => jsonDecode(prefs.getString('openGroups') ?? '{}') as Map<String, dynamic>;

  /// The chip of the group named [name] on the tab bar.
  Finder chip(String name) => find.descendant(of: find.byKey(const ValueKey('group:c1')), matching: find.text(name));

  /// Which open repos have loaded, by folder name.
  Map<String, bool> loaded(WidgetTester tester) => {
    for (final page in tester.widgetList<RepoPage>(find.byType(RepoPage, skipOffstage: false))) page.c.repo.name: page.c.started,
  };

  /// The close buttons of the tabs in group [id] on the tab bar.
  Finder tabsIn(String id) => find.descendant(of: find.byKey(ValueKey('group:$id')), matching: find.byTooltip('Close'));

  setUp(() async {
    a = await repo('sprig_colA');
    b = await repo('sprig_colB');
    c = await repo('sprig_colC');
    rootA = (await GitRepository.findRoot(a.path))!;
    rootB = (await GitRepository.findRoot(b.path))!;
    rootC = (await GitRepository.findRoot(c.path))!;
  });

  tearDown(() async {
    for (final d in [a, b, c]) {
      try {
        await d.delete(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('opening a collection from the + menu opens its repos as one group', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'collections': work([rootA, missing, rootB]),
      });

      await click(tester, find.byIcon(Icons.add));
      await click(tester, find.descendant(of: menu, matching: find.text('Work')));
      await waitFor(tester, () => (prefs.getStringList('open') ?? []).length == 2);

      expect(prefs.getStringList('open'), [rootA, rootB]);
      expect(openGroups(prefs), {rootA: 'c1', rootB: 'c1'});
      expect(prefs.getInt('active'), 0, reason: 'the first repo of the collection is shown');
      expect(chip('Work'), findsOneWidget);
      expect(find.textContaining('could not be found'), findsOneWidget, reason: 'the missing folder is reported');
      expect(loaded(tester), {p.basename(rootA): true, p.basename(rootB): false}, reason: 'only the shown tab loads');

      // Clicking the chip hides the group's tabs; with nothing else open, the start page shows.
      await click(tester, chip('Work'));
      expect(prefs.getStringList('collapsedGroups'), ['c1']);
      expect(prefs.getInt('active'), -1);
      expect(tabsIn('c1'), findsNothing);

      // Clicking it again brings them back.
      await click(tester, chip('Work'));
      expect(prefs.getStringList('collapsedGroups'), isEmpty);
      expect(tabsIn('c1'), findsNWidgets(2));

      // Middle-click on the chip closes the group, but the collection keeps its repos.
      await click(tester, chip('Work'), buttons: kTertiaryButton);
      expect(prefs.getStringList('open'), isEmpty);
      expect(RepoCollection.decode(prefs.getString('collections')).single.paths, [rootA, missing, rootB]);
      await closeApp(tester);
    });
  });

  testWidgets('a tab can be put in a new collection from its right-click menu', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'recent': [rootA],
      });
      await click(tester, find.byIcon(Icons.add));
      await click(tester, find.descendant(of: menu, matching: find.text(p.basename(rootA))));
      await waitFor(tester, () => prefs.getStringList('open')?.isNotEmpty ?? false);

      await click(tester, find.text(p.basename(rootA)).first, buttons: kSecondaryButton);
      await click(tester, find.descendant(of: menu, matching: find.text('Add to collection…')));
      await click(tester, find.descendant(of: menu, matching: find.text('New collection…')));
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Firmware');
      await click(tester, find.text('Create'));
      await settle(tester);

      final saved = RepoCollection.decode(prefs.getString('collections')).single;
      expect(saved.name, 'Firmware');
      expect(saved.paths, [rootA]);
      expect(openGroups(prefs), {rootA: saved.id});
      expect(find.descendant(of: find.byKey(ValueKey('group:${saved.id}')), matching: find.text('Firmware')), findsOneWidget);

      // Removing it from the collection takes it out of the group; the tab stays open.
      await click(tester, find.text(p.basename(rootA)).first, buttons: kSecondaryButton);
      await click(tester, find.descendant(of: menu, matching: find.text('Remove from Firmware')));
      await settle(tester);
      expect(RepoCollection.decode(prefs.getString('collections')).single.paths, isEmpty);
      expect(openGroups(prefs), isEmpty);
      expect(prefs.getStringList('open'), [rootA]);
      await closeApp(tester);
    });
  });

  testWidgets('groups come back after a restart', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'collections': work([rootB, rootC]),
        'open': [rootA, rootB, rootC],
        'openGroups': jsonEncode({rootB: 'c1', rootC: 'c1'}),
        'active': 0,
      });
      await waitFor(tester, () => find.byTooltip('Close').evaluate().length == 3);

      expect(chip('Work'), findsOneWidget);
      expect(chip('2'), findsOneWidget, reason: 'the chip counts its open tabs');
      expect(openGroups(prefs), {rootB: 'c1', rootC: 'c1'});
      expect(prefs.getInt('active'), 0);
      await closeApp(tester);
    });
  });

  testWidgets('a collapsed group stays collapsed after a restart', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'collections': work([rootB, rootC]),
        'open': [rootA, rootB, rootC],
        'openGroups': jsonEncode({rootB: 'c1', rootC: 'c1'}),
        'collapsedGroups': ['c1'],
        'active': 0,
      });
      await waitFor(tester, () => prefs.getStringList('recent')?.length == 3);

      expect(chip('Work'), findsOneWidget);
      expect(tabsIn('c1'), findsNothing);
      expect(prefs.getStringList('collapsedGroups'), ['c1']);
      expect(prefs.getInt('active'), 0);
      await closeApp(tester);
    });
  });

  testWidgets('at startup only the last-used tab loads; the others load when first shown', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'open': [rootA, rootB, rootC],
        'active': 1,
      });
      await waitFor(tester, () => loaded(tester).length == 3);
      expect(prefs.getStringList('open'), [rootA, rootB, rootC]);
      expect(prefs.getInt('active'), 1);
      expect(loaded(tester), {p.basename(rootA): false, p.basename(rootB): true, p.basename(rootC): false});

      await click(tester, find.text(p.basename(rootC)).first);
      await settle(tester);
      expect(loaded(tester), {p.basename(rootA): false, p.basename(rootB): true, p.basename(rootC): true});
      expect(prefs.getInt('active'), 2);
      await closeApp(tester);
    });
  });

  testWidgets('dragging a tab onto a collection chip adds it to the collection', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'collections': work([rootB]),
        'open': [rootA, rootB],
        'openGroups': jsonEncode({rootB: 'c1'}),
        'active': 0,
      });
      await waitFor(tester, () => find.byTooltip('Close').evaluate().length == 2);

      /// Drags with the mouse (a touch drag would scroll the tab bar instead).
      Future<void> drag(Finder from, Finder to) async {
        final g = await tester.startGesture(tester.getCenter(from), kind: PointerDeviceKind.mouse);
        final end = tester.getCenter(to);
        for (var i = 1; i <= 10; i++) {
          await g.moveTo(Offset.lerp(tester.getCenter(from), end, i / 10)!);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await settle(tester);
      }

      // A tab already in the group: dropping it on its own chip changes nothing.
      await drag(find.descendant(of: find.byKey(const ValueKey('group:c1')), matching: find.text(p.basename(rootB))), chip('Work'));
      expect(RepoCollection.decode(prefs.getString('collections')).single.paths, [rootB]);

      await drag(find.text(p.basename(rootA)).first, chip('Work'));
      expect(RepoCollection.decode(prefs.getString('collections')).single.paths, [rootB, rootA]);
      expect(openGroups(prefs), {rootA: 'c1', rootB: 'c1'});
      expect(tabsIn('c1'), findsNWidgets(2));
      expect(prefs.getStringList('open'), [rootA, rootB], reason: 'both tabs stay open');
      await closeApp(tester);
    });
  });

  testWidgets('closing a tab to the left of the active one keeps the active tab', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester, {
        'open': [rootA, rootB, rootC],
        'active': 1,
      });
      await waitFor(tester, () => find.byTooltip('Close').evaluate().length == 3);
      expect(prefs.getInt('active'), 1);

      await click(tester, find.text(p.basename(rootA)).first, buttons: kTertiaryButton);
      expect(prefs.getStringList('open'), [rootB, rootC]);
      expect(prefs.getInt('active'), 0, reason: 'B stays active');
      await closeApp(tester);
    });
  });
}
