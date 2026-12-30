import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/diff_settings.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/diff_view.dart';
import 'package:sprig/ui/repo_page.dart';
import 'package:sprig/ui/theme.dart';

final _divider = find.byKey(const ValueKey('diff divider'));

void main() {
  group('side by side', () {
    late DiffSettings settings;
    final long = 'long ${'x' * 300} end';

    Future<void> show(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final diff = FileDiff([
        const DiffLine(DiffLineKind.hunkHeader, '@@ -1,2 +1,2 @@'),
        const DiffLine(DiffLineKind.context, 'same', oldNo: 1, newNo: 1),
        const DiffLine(DiffLineKind.removed, 'short', oldNo: 2),
        DiffLine(DiffLineKind.added, long, newNo: 2),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: settings,
              builder: (_, _) => DiffView(
                diff: diff,
                sideBySide: true,
                split: settings.split,
                onSplit: (v, {required done}) => settings.setSplit(v, save: done),
              ),
            ),
          ),
        ),
      );
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      settings = DiffSettings(await SharedPreferences.getInstance());
    });

    testWidgets('splits evenly even with a very long line', (tester) async {
      await show(tester);
      expect(tester.getCenter(_divider).dx, 500);
      expect(tester.getTopLeft(find.text('same').at(1)).dx - tester.getTopLeft(find.text('same').at(0)).dx, 500);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolling sideways moves the text of both sides, not the line numbers or the divider', (tester) async {
      await show(tester);
      final texts = find.text('same');
      final before = [tester.getTopLeft(texts.at(0)).dx, tester.getTopLeft(texts.at(1)).dx];
      final number = tester.getTopLeft(find.text('1').first);
      final h = tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)).controller!;
      h.jumpTo(120);
      await tester.pump();
      expect(tester.getTopLeft(texts.at(0)).dx, closeTo(before[0] - 120, 0.01));
      expect(tester.getTopLeft(texts.at(1)).dx, closeTo(before[1] - 120, 0.01));
      expect(tester.getTopLeft(find.text('1').first), number);
      expect(tester.getCenter(_divider).dx, 500);
      // Scrolled all the way, the end of the longest line shows.
      h.jumpTo(h.position.maxScrollExtent);
      await tester.pump();
      expect(tester.getTopRight(find.textContaining(' end')).dx, lessThanOrEqualTo(1000));
    });

    testWidgets('the divider can be dragged, is remembered, and goes back to the middle on a double-click', (tester) async {
      await show(tester);
      await tester.drag(_divider, const Offset(-200, 0), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.getCenter(_divider).dx, closeTo(300, 1));
      expect(DiffSettings(settings.prefs).split, closeTo(0.3, 0.001));

      // It stops before a side is gone.
      await tester.drag(_divider, const Offset(-900, 0), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.getCenter(_divider).dx, 100);

      await tester.tap(_divider);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(_divider);
      await tester.pumpAndSettle();
      expect(tester.getCenter(_divider).dx, 500);
      expect(DiffSettings(settings.prefs).split, 0.5);
    });

    test('the view is remembered', () {
      expect(settings.sideBySide, isFalse);
      settings.sideBySide = true;
      expect(DiffSettings(settings.prefs).sideBySide, isTrue);
    });
  });

  group('full view', () {
    late Directory dir;
    late RepoController c;

    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: dir.path);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 80)));
        await tester.pump();
      }
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sprig_full');
      await git(['init', '-q', '-b', 'main']);
      await git(['config', 'user.name', 'Tester']);
      await git(['config', 'user.email', 't@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);
      for (final f in ['a', 'b', 'c']) {
        File('${dir.path}/$f.txt').writeAsStringSync([for (var i = 0; i < 200; i++) '$f line $i\n'].join());
      }
      await git(['add', '-A']);
      await git(['commit', '-qm', 'first']);
    });

    tearDown(() async {
      c.dispose();
      for (var i = 0; ; i++) {
        try {
          return dir.deleteSync(recursive: true);
        } on FileSystemException {
          if (i == 10) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });

    testWidgets('fills the page, steps through the files, and Esc goes back', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      c = RepoController(GitRepository(dir.path));
      await tester.runAsync(() => c.refresh(selectHead: true));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(body: RepoPage(c: c, sidebarMaxRows: 15)),
        ),
      );
      await settle(tester);
      final small = tester.getSize(find.byType(DiffView));
      expect(small.width, lessThan(1000));

      // The scroll position comes along.
      ScrollController vertical() => tester.widget<ListView>(find.descendant(of: find.byType(DiffView), matching: find.byType(ListView))).controller!;
      vertical().jumpTo(380);
      await tester.pump();

      await tester.runAsync(() => tester.tap(find.byTooltip('Full view: use the whole page, and step through the changed files')));
      await settle(tester);
      expect(tester.getSize(find.byType(DiffView)).width, 1440);
      expect(tester.getSize(find.byType(DiffView)).height, greaterThan(840));
      expect(vertical().offset, 380);
      expect(find.byIcon(Icons.sync), findsNothing);
      expect(find.text('1 of 3'), findsOneWidget);

      await tester.runAsync(() => tester.tap(find.byTooltip('Next file (Alt+↓)')));
      await settle(tester);
      expect(c.selectedFile?.path, 'b.txt');
      expect(find.text('2 of 3'), findsOneWidget);

      Future<void> alt(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.runAsync(() => tester.sendKeyEvent(key)); // Stepping runs git.
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await settle(tester);
      }

      await alt(LogicalKeyboardKey.arrowDown);
      expect(c.selectedFile?.path, 'c.txt');
      await alt(LogicalKeyboardKey.arrowDown); // the last one
      expect(c.selectedFile?.path, 'c.txt');
      await alt(LogicalKeyboardKey.arrowUp);
      expect(c.selectedFile?.path, 'b.txt');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(c.diffFull, isFalse);
      expect(tester.getSize(find.byType(DiffView)), small);
      expect(find.byIcon(Icons.sync), findsOneWidget);

      // Switching to side by side and back keeps the place too.
      vertical().jumpTo(190);
      await tester.pump();
      for (final tip in ['Side by side', 'Unified']) {
        await tester.tap(find.byTooltip(tip));
        await settle(tester);
        expect(c.diffSettings.sideBySide, tip == 'Side by side');
        expect(vertical().offset, 190);
      }
      expect(tester.takeException(), isNull);

      // Searching the log leaves full view, as the search box is behind it.
      c.setDiffFull(true);
      await settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(c.diffFull, isFalse);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('log search'))).focusNode!.hasFocus, isTrue);
    });
  });
}
