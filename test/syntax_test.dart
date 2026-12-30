import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/diff_settings.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/syntax.dart';
import 'package:sprig/ui/details_panel.dart';
import 'package:sprig/ui/diff_view.dart';
import 'package:sprig/ui/theme.dart';
import 'package:val_highlight/languages/all.dart';
import 'package:val_highlight/val_highlight.dart';

/// What the part of [line] that starts at [text] is.
Syntax at(LineColors colors, String line, String text) {
  final i = line.indexOf(text);
  return colors.firstWhere((p) => p.$1 > i).$2;
}

/// A diff of [n] context lines, whose texts come from [text].
FileDiff plainDiff(int n, String Function(int line) text, {int from = 1}) =>
    FileDiff([for (var i = from; i < from + n; i++) DiffLine(DiffLineKind.context, text(i), oldNo: i, newNo: i)]);

List<LineColors> colorsOf(Grammar language, List<String> lines) {
  final r = const Highlighter().highlight(lines.join('\n'), language: language);
  return [for (var i = 0; i < lines.length; i++) SyntaxColorer.lineColors(r, i)];
}

void main() {
  test('the language goes by the file name', () {
    const names = {
      'a/b.c': 'c',
      'x.cs': 'csharp',
      'src/x.cpp': 'cpp',
      'lib/m.dart': 'dart',
      'k.kt': 'kotlin',
      'build.gradle': 'groovy',
      's.mjs': 'javascript',
      't.py': 'python',
      'p.json': 'json',
      'l/app_en.arb': 'json',
      '.github/w.yml': 'yaml',
      'pubspec.lock': 'yaml',
      'CMakeLists.txt': 'cmake',
      'Dockerfile.dev': 'dockerfile',
      'Makefile': 'makefile',
      'rules.mk': 'makefile',
      'App.csproj': 'xml',
      'V.xaml': 'xml',
      'b.CMD': 'batch',
      's.ps1': 'powershell',
      '.editorconfig': 'ini',
    };
    expect({for (final f in names.keys) f: syntaxLanguageOf(f)?.name}, names);
    for (final f in ['notes.txt', 'README', 'a.c/noext', '.gitignore', 'x.', 'x.bin']) {
      expect(syntaxLanguageOf(f), isNull, reason: f);
    }
  });

  test('the parts of a line', () {
    void check(String file, String line, Map<String, Syntax> parts) {
      final colors = colorsOf(syntaxLanguageOf(file)!, [line]).single;
      expect(colors.last.$1, line.length);
      expect({for (final p in parts.keys) p: at(colors, line, p)}, parts);
    }

    check('a.c', r'static adc_state_t s = f(0x1F, "a\n"); /* foo_t */', {
      'static': Syntax.keyword,
      'adc_state_t': Syntax.type,
      's =': Syntax.plain,
      'f(': Syntax.function,
      '0x1F': Syntax.number,
      '"a': Syntax.string,
      r'\n': Syntax.escape,
      'foo_t': Syntax.comment,
    });
    check('a.c', 'HAL_StatusTypeDef x; return HAL_OK;', {'HAL_StatusTypeDef': Syntax.type, 'return': Syntax.control, 'HAL_OK': Syntax.plain});
    check('a.cs', 'foreach (var d in All()) { Task<Args> t = d.Open(true); await t; } // n', {
      'foreach': Syntax.control,
      'var': Syntax.keyword,
      'All': Syntax.function,
      'await': Syntax.control,
      'Open': Syntax.function,
      'Args': Syntax.type,
      'true': Syntax.keyword,
      '// n': Syntax.comment,
    });
    check('a.dart', r"final Widget w = SizedBox(child: '${n + 1} of');", {
      'final': Syntax.keyword,
      'Widget': Syntax.type,
      'SizedBox': Syntax.type,
      'n +': Syntax.plain,
      '1': Syntax.number,
      'of': Syntax.string,
    });
    check('a.yaml', 'name: "x" # note', {'name': Syntax.property, '"x"': Syntax.string, '# note': Syntax.comment});
  });

  test('every language keeps the lines', () {
    for (final l in allLanguages) {
      const lines = ['/* " \' <a b="c"> # x = 1', '', '\tif (x) { return "y"; } // z', '*/ end'];
      final colors = colorsOf(l, lines);
      expect(colors, hasLength(lines.length), reason: l.name);
      expect(colors[1], isEmpty, reason: l.name);
      for (var i = 0; i < lines.length; i++) {
        if (colors[i].isNotEmpty) expect(colors[i].last.$1, lines[i].length, reason: l.name);
      }
    }
  });

  test('a comment that starts far above the diff is seen', () async {
    // Line 400 is in a comment that starts at 250. The diff on screen has only three lines of it.
    final all = plainDiff(1000, (i) => i == 250 ? '/* open' : (i == 420 ? 'close */' : 'int a$i = 1;'));
    final shown = plainDiff(3, (i) => all.lines[i - 1].text, from: 400).lines;
    final after = plainDiff(3, (i) => all.lines[i - 1].text, from: 500).lines;
    var loads = 0, told = 0;
    final s = SyntaxColorer(cLanguage, () async {
      loads++;
      return all;
    })..addListener(() => told++);
    expect(s[shown.first], isEmpty);
    await s.start();
    await s.start();
    for (final l in shown) {
      expect(s[l], [(l.text.length, Syntax.comment)]);
    }
    expect(at(s[after.first], after.first.text, 'int'), Syntax.type);
    expect((loads, told), (1, 1));
    s.dispose();
  });

  test('both versions have their own colors, and parts of a file are apart', () async {
    // The old version is in a comment that the new one doesn't have, and that ends in a part the diff leaves out.
    const lines = [
      DiffLine(DiffLineKind.hunkHeader, '@@ -1,3 +1,2 @@'),
      DiffLine(DiffLineKind.removed, '/*', oldNo: 1),
      DiffLine(DiffLineKind.removed, 'int a;', oldNo: 2),
      DiffLine(DiffLineKind.added, 'int b;', newNo: 1),
      DiffLine(DiffLineKind.context, 'int c;', oldNo: 3, newNo: 2),
      DiffLine(DiffLineKind.hunkHeader, '@@ -90 +89 @@'),
      DiffLine(DiffLineKind.removed, 'int d;', oldNo: 90),
      DiffLine(DiffLineKind.added, 'int e;', newNo: 89),
    ];
    final s = SyntaxColorer(cLanguage, () async => const FileDiff(lines));
    await s.start();
    expect(
      [for (final l in lines) s[l].firstOrNull?.$2],
      [
        null,
        Syntax.comment,
        Syntax.comment,
        ...[Syntax.type, Syntax.type],
        null,
        ...[Syntax.type, Syntax.type],
      ],
    );
    s.dispose();
  });

  test('a large file is colored the same, in the background', () async {
    final d = plainDiff(20000, (i) => 'static foo_t a$i = f("x"); // note');
    final s = SyntaxColorer(syntaxLanguageOf('a.c')!, () async => d);
    await s.start();
    final line = d.lines[19000];
    expect(s[line], colorsOf(syntaxLanguageOf('a.c')!, [line.text]).single);
    expect(s[line], hasLength(greaterThan(5)));
    s.dispose();
  });

  test('lines stay plain when they are too long, changed since or cannot be read', () async {
    final long = '"${'x' * SyntaxColorer.maxLine}"';
    final d = plainDiff(3, (i) => i == 2 ? long : 'int x;');
    var s = SyntaxColorer(cLanguage, () async => d);
    await s.start();
    expect(s[d.lines[1]], isEmpty);
    expect(s[d.lines[2]], isNotEmpty);
    s.dispose();

    s = SyntaxColorer(cLanguage, () async => plainDiff(2, (i) => 'char y;'));
    await s.start();
    expect([for (final l in d.lines) s[l]], [isEmpty, isEmpty, isEmpty]);
    s.dispose();

    s = SyntaxColorer(cLanguage, () async => throw GitException(['diff'], 1, 'no'));
    await s.start();
    expect(s[d.lines[0]], isEmpty);
    s.dispose();

    // Closing the diff before its colors are there is fine.
    for (final lines in [3, 20000]) {
      s = SyntaxColorer(cLanguage, () async => plainDiff(lines, (i) => 'int x;'));
      final started = s.start();
      if (lines > 3) await Future<void>.delayed(const Duration(milliseconds: 1));
      s.dispose();
      await started;
      expect(s.ready, isFalse);
    }
  });

  test('the colors are readable on every background of a diff', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    for (final b in Brightness.values) {
      final scheme = buildTheme(b).colorScheme;
      final c = DiffColors(b == Brightness.dark, scheme);
      for (final (line, word) in [(c.addBg, c.addWord), (c.remBg, c.remWord)]) {
        final on = Color.alphaBlend(line, scheme.surface);
        for (final (bg, colors) in [(scheme.surface, c.syntax), (on, c.syntax), (Color.alphaBlend(word, on), c.syntaxChanged)]) {
          expect(colors.keys.toSet(), Syntax.values.toSet().difference({Syntax.plain}));
          for (final e in colors.entries) {
            expect(contrast(e.value, bg), greaterThanOrEqualTo(4.5), reason: '${b.name} ${e.key.name} on $bg');
          }
        }
      }
    }
  });

  group('in the diff view', () {
    Color? colorOf(WidgetTester tester, String line, String part) {
      Color? found;
      final rich = tester.widgetList<RichText>(find.byType(RichText)).firstWhere((r) => r.text.toPlainText() == line);
      rich.text.visitChildren((s) {
        if (s is TextSpan && (s.text ?? '').contains(part)) found = s.style?.color;
        return true;
      });
      return found;
    }

    testWidgets('both views are colored, wherever they are scrolled to', (tester) async {
      tester.view.physicalSize = const Size(900, 380); // 20 rows
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final d = plainDiff(3000, (i) => 'int\ta$i = 1;');
      final s = SyntaxColorer(cLanguage, () async => d);
      addTearDown(s.dispose);
      final colors = syntaxColors(Brightness.dark);
      for (final side in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: DiffView(diff: d, syntax: s, sideBySide: side),
            ),
          ),
        );
        await tester.pump();
        for (final (row, line) in [(0, 5), (2000, 2006)]) {
          tester.widget<ListView>(find.byType(ListView)).controller!.jumpTo(19.0 * row);
          await tester.pump();
          expect(colorOf(tester, 'int    a$line = 1;', 'int'), colors[Syntax.type]);
          expect(colorOf(tester, 'int    a$line = 1;', '1'), colors[Syntax.number]);
        }
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('the changed part keeps its background', (tester) async {
      const lines = [DiffLine(DiffLineKind.removed, 'return "one two";', oldNo: 1), DiffLine(DiffLineKind.added, 'return "one six";', newNo: 1)];
      final s = SyntaxColorer(cLanguage, () async => const FileDiff(lines));
      addTearDown(s.dispose);
      await s.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: DiffView(diff: const FileDiff(lines), syntax: s),
          ),
        ),
      );
      final rich = tester.widgetList<RichText>(find.byType(RichText)).firstWhere((r) => r.text.toPlainText() == 'return "one six";');
      final parts = <(String, bool, Color?)>[];
      rich.text.visitChildren((t) {
        if (t is TextSpan && t.text != null) parts.add((t.text!, t.style?.backgroundColor != null, t.style?.color));
        return true;
      });
      final colors = syntaxColors(Brightness.light), changed = syntaxColors(Brightness.light, changed: true);
      expect(parts, [
        ('return', false, colors[Syntax.control]),
        (' ', false, null),
        ('"one ', false, colors[Syntax.string]),
        ('six', true, changed[Syntax.string]),
        ('"', false, colors[Syntax.string]),
        (';', false, null),
      ]);
    });

    testWidgets('a file from a repository, and the button that turns it off', (tester) async {
      final dir = Directory.systemTemp.createTempSync('sprig_syntax');
      late RepoController c;
      await tester.runAsync(() async {
        Future<void> git(List<String> a) async {
          final r = await Process.run('git', a, workingDirectory: dir.path);
          if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
        }

        await git(['init', '-q', '-b', 'main']);
        await git(['config', 'user.name', 'Tester']);
        await git(['config', 'user.email', 't@example.com']);
        await git(['config', 'commit.gpgsign', 'false']);
        final f = File('${dir.path}/a.py');
        final text = ['"""', for (var i = 0; i < 60; i++) 'words $i', '"""', 'x = 1'];
        f.writeAsStringSync('${text.join('\n')}\n');
        await git(['add', '-A']);
        await git(['commit', '-qm', 'first']);
        text[40] = 'return changed';
        f.writeAsStringSync('${text.join('\n')}\n');
        await git(['commit', '-qam', 'second']);
        c = RepoController(GitRepository(dir.path))..diffSettings = DiffSettings();
        await c.refresh(selectHead: true);
      });
      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: c,
                builder: (_, _) => DiffPane(c: c),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 300 && !c.syntax!.ready; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      await tester.pump();
      // The docstring starts far above the three lines of context.
      expect(colorOf(tester, 'return changed', 'return'), syntaxColors(Brightness.dark)[Syntax.string]);

      await tester.tap(find.byTooltip('Turn syntax colors off'));
      await tester.pump();
      expect(c.diffSettings.syntax, isFalse);
      expect(colorOf(tester, 'return changed', 'return'), buildTheme(Brightness.dark).colorScheme.onSurface);
      expect(find.byTooltip('Turn syntax colors on'), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.dispose();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        dir.deleteSync(recursive: true);
      });
    });
  });
}
