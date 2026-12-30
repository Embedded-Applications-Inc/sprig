import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/main.dart';

/// The + button and right-click on the tab line list recently viewed repositories.
///
/// The test bodies run inside runAsync: opening a tab starts real git processes, and those only
/// finish cleanly on the real clock (under the fake clock their timers are left pending).
void main() {
  late Directory a, b;
  late String rootA, rootB;
  final missing = p.join(Directory.systemTemp.path, 'sprig_recent_gone_${DateTime.now().microsecondsSinceEpoch}');
  final menu = find.byType(PopupMenuItem<int>);

  Future<Directory> repo(String prefix) async {
    final d = await Directory.systemTemp.createTemp(prefix);
    final r = await Process.run('git', ['init', '-q', '-b', 'main'], workingDirectory: d.path);
    if (r.exitCode != 0) fail('git init: ${r.stderr}');
    return d;
  }

  /// Runs animations to the end and gives git calls (real time) a moment to finish.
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
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
    await settle(tester);
  }

  Future<void> rightClick(WidgetTester tester, Finder f) async {
    await tester.tap(f, buttons: kSecondaryButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<SharedPreferences> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'recent': [rootB, rootA, missing],
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(SprigApp(prefs: prefs));
    await settle(tester);
    return prefs;
  }

  /// Closes the app and lets the tabs' git calls finish.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, rounds: 40);
  }

  setUp(() async {
    a = await repo('sprig_recentA');
    b = await repo('sprig_recentB');
    rootA = (await GitRepository.findRoot(a.path))!;
    rootB = (await GitRepository.findRoot(b.path))!;
  });

  tearDown(() async {
    for (final d in [a, b]) {
      try {
        await d.delete(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('right-click the tab line lists recent repos and opens one', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester);

      await rightClick(tester, find.text('Start').first);
      expect(find.descendant(of: menu, matching: find.text(p.basename(rootA))), findsOneWidget);
      expect(find.descendant(of: menu, matching: find.text(p.basename(rootB))), findsOneWidget);
      expect(find.descendant(of: menu, matching: find.text('Open repository…')), findsOneWidget);
      // A repo whose folder no longer exists is listed but disabled.
      final gone = tester.widget<PopupMenuItem<int>>(find.ancestor(of: find.text(p.basename(missing)), matching: menu));
      expect(gone.enabled, isFalse);

      await tester.tap(find.descendant(of: menu, matching: find.text(p.basename(rootA))));
      await waitFor(tester, () => prefs.getStringList('open')?.isNotEmpty ?? false);

      // A tab is open for A, and A moved to the top of the recent list.
      expect(prefs.getStringList('open'), [rootA]);
      expect(prefs.getStringList('recent')!.first, rootA);

      // Right-click on the active repo tab: A itself is left out, B is offered.
      await rightClick(tester, find.text(p.basename(rootA)).first);
      expect(find.descendant(of: menu, matching: find.text('Open repository folder')), findsOneWidget);
      expect(find.descendant(of: menu, matching: find.text(p.basename(rootA))), findsNothing);
      expect(find.descendant(of: menu, matching: find.text(p.basename(rootB))), findsOneWidget);
      await tester.tapAt(const Offset(5, 880)); // dismiss
      await closeApp(tester);
    });
  });

  testWidgets('the + button lists open/create/clone and the recent repos', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester);

      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      for (final label in ['Open repository…', 'Create repository…', 'Clone repository…', p.basename(rootA), p.basename(rootB)]) {
        expect(
          find.descendant(of: menu, matching: find.text(label)),
          findsOneWidget,
          reason: label,
        );
      }

      await tester.tap(find.descendant(of: menu, matching: find.text(p.basename(rootB))));
      await waitFor(tester, () => prefs.getStringList('open')?.isNotEmpty ?? false);
      expect(prefs.getStringList('open'), [rootB]);
      await closeApp(tester);
    });
  });

  testWidgets('switching tabs moves that repo to the top of the recent list', (tester) async {
    await tester.runAsync(() async {
      final prefs = await pumpApp(tester);

      for (final r in [rootA, rootB]) {
        await rightClick(tester, find.text('Start').first);
        await tester.tap(find.descendant(of: menu, matching: find.text(p.basename(r))));
        await waitFor(tester, () => prefs.getStringList('open')?.contains(r) ?? false);
      }
      expect(prefs.getStringList('recent')!.take(2), [rootB, rootA]);

      await tester.tap(find.text(p.basename(rootA)).first);
      await settle(tester);
      expect(prefs.getStringList('recent')!.take(2), [rootA, rootB]);
      await closeApp(tester);
    });
  });
}
