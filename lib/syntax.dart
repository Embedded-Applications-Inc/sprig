import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:val_highlight/advanced.dart';
import 'package:val_highlight/languages/all.dart';

import 'git/models.dart';

/// What a piece of code is, which decides its color.
enum Syntax { plain, keyword, control, type, function, string, escape, number, comment, meta, property }

/// A line's colors: each part's end in the text, and what it is. Empty for a plain line.
typedef LineColors = List<(int, Syntax)>;

/// Types that C code names itself: foo_t by custom, and FooTypeDef in ST's libraries.
const _cTypes = [TokenRule(r'\b[A-Za-z_]\w*(?:_t|TypeDef)\b', scope: Scopes.type)];

final _languages = LanguageRegistry([
  ...allLanguages.where((l) => l != cLanguage && l != cppLanguage),
  cLanguage.extend(rules: _cTypes),
  cppLanguage.extend(rules: _cTypes),
]);

/// File names that the languages don't list themselves.
const _alike = {
  'arb': 'json',
  'axaml': 'xml',
  'bashrc': 'bash',
  'clang-format': 'yaml',
  'clang-tidy': 'yaml',
  'config': 'xml',
  'csproj': 'xml',
  'desktop': 'ini',
  'editorconfig': 'ini',
  'filters': 'xml',
  'gitconfig': 'ini',
  'gitmodules': 'ini',
  'ino': 'cpp',
  'ipynb': 'json',
  'jsonc': 'json',
  'manifest': 'xml',
  'mak': 'makefile',
  'mk': 'makefile',
  'nuspec': 'xml',
  'plist': 'xml',
  'props': 'xml',
  'psd1': 'powershell',
  'psm1': 'powershell',
  'resx': 'xml',
  'slnx': 'xml',
  'storyboard': 'xml',
  'targets': 'xml',
  'vcxproj': 'xml',
  'xaml': 'xml',
  'xib': 'xml',
  'xsd': 'xml',
};

/// The language of the file at [path], going by its name; null when it isn't known.
Grammar? syntaxLanguageOf(String path) {
  final name = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
  if (name == 'pubspec.lock') return _languages.lookup('yaml');
  if (name == 'cargo.lock') return _languages.lookup('toml');
  if (name.startsWith('dockerfile.')) return _languages.lookup('dockerfile');
  final alike = _alike[name.substring(name.lastIndexOf('.') + 1)];
  final found = _languages.forFileName(name) ?? (alike == null ? null : _languages.lookup(alike));
  return found?.name == 'plaintext' ? null : found;
}

/// The colors of the code in a diff. [start] goes through the text once, in the background when there is much of it, and
/// tells listeners; after that a line's colors are looked up as it is drawn.
///
/// A line's color can depend on what comes long before it, such as the start of a comment, and the diff on screen may
/// not have that. [_load] gets a diff with [context] lines around the changes, which is all of nearly every file.
class SyntaxColorer extends ChangeNotifier {
  static const context = 5000;

  /// Longer lines stay plain. They are data or generated code.
  static const maxLine = 2000;

  /// More text than this, which takes some milliseconds, is left to another isolate.
  static const _maxHere = 100000;

  final Grammar language;
  final Future<FileDiff> Function() _load;
  SyntaxColorer(this.language, this._load);

  List<_Piece> _old = const [], _new = const [];
  final _colors = Map<DiffLine, LineColors>.identity();
  bool _started = false;
  bool _disposed = false;

  /// Whether the colors are known.
  bool get ready => _ready;
  bool _ready = false;

  /// Gets the colors, unless that was done or is going on.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      final lines = (await _load()).lines;
      if (_disposed) return;
      final old = _pieces(lines, (l) => l.oldNo), now = _pieces(lines, (l) => l.newNo);
      // Unchanged lines are taken from the new version, so the old one matters only for what was removed.
      if (!lines.any((l) => l.kind == DiffLineKind.removed)) old.clear();
      final texts = [for (final p in old.followedBy(now)) p.$2.join('\n')];
      final many = texts.fold(0, (n, t) => n + t.length) > _maxHere;
      final results = many ? await _highlightApart(language, texts) : _highlight(language, texts);
      if (_disposed) return;
      final pieces = [for (final (i, p) in old.followedBy(now).indexed) (first: p.$1, code: results[i])];
      _old = pieces.sublist(0, old.length);
      _new = pieces.sublist(old.length);
    } catch (e) {
      debugPrint('Syntax colors: $e'); // Everything stays plain.
      if (_disposed) return;
    }
    _ready = true;
    notifyListeners();
  }

  /// The stretches of a version without gaps: the number of the first line, and the lines.
  static List<(int, List<String>)> _pieces(List<DiffLine> lines, int? Function(DiffLine) number) {
    final pieces = <(int, List<String>)>[];
    for (final l in lines) {
      final n = number(l);
      if (n == null) continue;
      if (pieces.isEmpty || n != pieces.last.$1 + pieces.last.$2.length) pieces.add((n, []));
      pieces.last.$2.add(l.text.length > maxLine ? '' : l.text);
    }
    return pieces;
  }

  static List<HighlightResult> _highlight(Grammar language, List<String> texts) => [
    for (final t in texts) const Highlighter().highlight(t, language: language),
  ];

  // Apart from [start], whose variables would be sent along.
  static Future<List<HighlightResult>> _highlightApart(Grammar language, List<String> texts) => Isolate.run(() => _highlight(language, texts));

  /// The colors of [line]: empty when it is plain, or while they aren't known.
  LineColors operator [](DiffLine line) => _ready ? _colors[line] ??= _colorsOf(line) : const [];

  LineColors _colorsOf(DiffLine line) {
    final removed = line.kind == DiffLineKind.removed;
    final n = removed ? line.oldNo : line.newNo;
    if (n == null) return const [];
    for (final (:first, :code) in removed ? _old : _new) {
      final i = n - first;
      if (i < 0 || i >= code.lineCount) continue;
      // It differs when it is too long, or when the file was changed since the diff was made.
      return code.code.substring(code.lineStart(i), code.lineEnd(i)) == line.text ? lineColors(code, i) : const [];
    }
    return const [];
  }

  /// The colors of line [i] of [code].
  static LineColors lineColors(HighlightResult code, int i) {
    final colors = <(int, Syntax)>[];
    final start = code.lineStart(i);
    code.forEachSegment(i, (from, to, stack) {
      var s = _syntaxOf(code.scopes.scopesOf(stack));
      if (s == Syntax.keyword && _control.contains(code.code.substring(from, to))) s = Syntax.control;
      if (colors.isNotEmpty && colors.last.$2 == s) colors.removeLast();
      colors.add((to - start, s));
    });
    return colors;
  }

  /// The keywords that VS Code gives a color of their own: those that decide what runs next, and imports.
  static const _control = {
    ...['if', 'else', 'elif', 'for', 'foreach', 'while', 'do', 'loop', 'switch', 'case', 'default', 'when', 'match', 'break', 'continue', 'goto'],
    ...['return', 'yield', 'await', 'try', 'catch', 'except', 'finally', 'throw', 'throws', 'raise', 'rethrow', 'guard', 'defer', 'with', 'pass'],
    ...['import', 'export', 'from', 'part', 'library', 'package', 'using', 'use', 'then', 'fi', 'done', 'esac', 'assert'],
  };

  /// What the innermost of [scopes] that says anything is.
  static Syntax _syntaxOf(List<String> scopes) {
    for (final s in scopes.reversed) {
      final found = switch (s) {
        Scopes.comment || Scopes.commentDoc || Scopes.quote => Syntax.comment,
        Scopes.keyword || Scopes.literal || Scopes.variableLanguage || Scopes.tag || Scopes.heading => Syntax.keyword,
        Scopes.type || Scopes.typeBuiltin => Syntax.type,
        Scopes.function => Syntax.function,
        Scopes.string || Scopes.regexp || Scopes.link || Scopes.code => Syntax.string,
        Scopes.stringEscape => Syntax.escape,
        Scopes.number => Syntax.number,
        Scopes.meta => Syntax.meta,
        Scopes.property || Scopes.attribute || Scopes.variable => Syntax.property,
        Scopes.interpolation || Scopes.operator || Scopes.punctuation => Syntax.plain,
        _ => null,
      };
      if (found != null) return found;
    }
    return Syntax.plain;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Highlighted lines that follow each other, of which the first is line [first] of its version.
typedef _Piece = ({int first, HighlightResult code});
