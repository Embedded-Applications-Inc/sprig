import 'package:flutter/foundation.dart';

import '../git/repository.dart';
import '../syntax.dart';
import 'file_contents.dart';
import 'file_tree.dart';
import 'markdown_file.dart';

/// The state of the Files view: the files of the checked-out branch as they are on disk, and the one that is shown.
class FileBrowser extends ChangeNotifier {
  final GitRepository repo;
  FileBrowser(this.repo);

  FileTree tree = FileTree(const []);
  bool loading = false;

  /// Why the files couldn't be listed.
  String? error;

  String filter = '';
  final _open = <String>{};
  List<FileRow>? _rows;

  /// The path of the file that is shown.
  String? selected;

  /// What is in [selected]; null until it has been read.
  FileContents? contents;

  /// Whether Markdown is shown as formatted text rather than as it is written.
  bool formatted = true;

  /// Whether [contents] can be shown as formatted text. It is laid out as a whole, which takes too long for a very
  /// long file.
  bool get canFormat => isMarkdown(selected ?? '') && (contents?.text.lines.length ?? 0) <= maxFormattedLines;
  static const maxFormattedLines = 5000;

  /// The colors of the code in [contents], null when its language isn't known. The view starts it.
  SyntaxColorer? syntax;

  int _listToken = 0;
  int _fileToken = 0;
  bool _disposed = false;

  /// The rows of the tree, for the open folders and the [filter].
  List<FileRow> get rows => _rows ??= tree.rows(open: _open, filter: filter);

  /// Lists the files again, and reads the one that is shown again.
  Future<void> load() async {
    final token = ++_listToken;
    loading = true;
    _notify();
    try {
      final paths = await repo.listFiles();
      if (token != _listToken) return;
      tree = FileTree(paths);
      _rows = null;
      error = null;
    } on GitException catch (e) {
      if (token != _listToken) return;
      error = e.message;
    }
    loading = false;
    // Another branch may not have the file.
    await select(tree.paths.contains(selected) ? selected : null);
  }

  Future<void> select(String? path) async {
    final token = ++_fileToken;
    if (path != selected) {
      selected = path;
      _setContents(null);
    }
    _notify();
    if (path == null) return;
    final read = await FileContents.read(repo.path, path);
    // The same text is kept as it is, with its colors.
    if (token != _fileToken || (contents?.sameAs(read) ?? false)) return;
    _setContents(read);
    _notify();
  }

  /// Selects the file at [path] and opens the folders it is in.
  Future<void> reveal(String path) {
    for (var i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
      _open.add(path.substring(0, i));
    }
    _rows = null;
    return select(path);
  }

  void toggleFormatted() {
    formatted = !formatted;
    _notify();
  }

  void _setContents(FileContents? v) {
    contents = v;
    // The view stops listening to the old one when it is rebuilt.
    syntax?.dispose();
    final language = v?.kind == FileKind.text ? syntaxLanguageOf(selected!) : null;
    syntax = language == null ? null : SyntaxColorer(language, () async => v!.text);
  }

  void setFilter(String v) {
    filter = v;
    _rows = null;
    _notify();
  }

  void toggleFolder(String path) {
    if (!_open.remove(path)) _open.add(path);
    _rows = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _listToken++;
    _fileToken++;
    syntax?.dispose();
    super.dispose();
  }
}
