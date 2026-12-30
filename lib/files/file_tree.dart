/// A row of the folder tree: a folder or a file.
class FileRow {
  final String path;
  final int depth;
  final bool isFolder;

  /// Whether the rows of a folder's contents follow.
  final bool isOpen;
  const FileRow(this.path, {required this.depth, this.isFolder = false, this.isOpen = false});

  String get name => path.substring(path.lastIndexOf('/') + 1);
}

/// Files by folder: folders first, then files, each by name.
class FileTree {
  final Set<String> paths;
  final _root = _Folder('');

  /// [paths] are relative to the repository, with forward slashes.
  FileTree(Iterable<String> paths) : paths = paths.toSet() {
    for (final path in this.paths) {
      var folder = _root;
      for (var i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
        final at = path.substring(0, i);
        folder = folder.folders.putIfAbsent(at, () => _Folder(at));
      }
      folder.files.add(path);
    }
    _root.sort();
  }

  /// The rows to show when the folders in [open] are open. With a [filter], the files that have it in their path
  /// instead, and the folders they are in.
  List<FileRow> rows({Set<String> open = const {}, String filter = ''}) {
    final rows = <FileRow>[];
    final text = filter.trim().toLowerCase();
    if (text.isEmpty) {
      _add(rows, _root, 0, open.contains);
    } else {
      FileTree(paths.where((path) => path.toLowerCase().contains(text)))._addAll(rows);
    }
    return rows;
  }

  void _addAll(List<FileRow> rows) => _add(rows, _root, 0, (_) => true);

  static void _add(List<FileRow> rows, _Folder folder, int depth, bool Function(String path) isOpen) {
    for (final f in folder.folders.values) {
      final open = isOpen(f.path);
      rows.add(FileRow(f.path, depth: depth, isFolder: true, isOpen: open));
      if (open) _add(rows, f, depth + 1, isOpen);
    }
    for (final path in folder.files) {
      rows.add(FileRow(path, depth: depth));
    }
  }
}

class _Folder {
  final String path;
  Map<String, _Folder> folders = {};
  final files = <String>[];
  _Folder(this.path);

  void sort() {
    files.sort(_byName);
    folders = {for (final path in folders.keys.toList()..sort(_byName)) path: folders[path]!..sort()};
  }

  /// Upper and lower case together. Two names that differ only in case still have a fixed order.
  static int _byName(String a, String b) {
    final order = a.toLowerCase().compareTo(b.toLowerCase());
    return order != 0 ? order : a.compareTo(b);
  }
}
