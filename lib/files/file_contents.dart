import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../git/models.dart';

enum FileKind { text, binary, tooLarge, longLines, missing, link, repository, unreadable }

/// What is on disk at a path of the repository.
class FileContents {
  /// Larger files aren't read.
  static const maxBytes = 2 * 1024 * 1024;

  /// A line is laid out as a whole, so a very long one (minified code, data) would hold up the app.
  static const maxLine = 20000;

  final FileKind kind;

  /// The text as unchanged lines, which is what the diff view shows; empty unless [kind] is [FileKind.text].
  final FileDiff text;

  /// Where a link points, or why the file can't be read.
  final String detail;
  const FileContents(this.kind, {this.text = FileDiff.empty, this.detail = ''});

  /// Reads the file at [path] in the repository at [root]. A link isn't followed, as it can lead out of the repository.
  static Future<FileContents> read(String root, String path) async {
    final full = p.join(root, path);
    try {
      final type = await FileSystemEntity.type(full, followLinks: false);
      if (type == FileSystemEntityType.notFound) return const FileContents(FileKind.missing);
      if (type == FileSystemEntityType.link) return FileContents(FileKind.link, detail: await Link(full).target());
      // Git lists files, so a folder is a submodule or another repository inside this one.
      if (type == FileSystemEntityType.directory) return const FileContents(FileKind.repository);
      final file = File(full);
      if (await file.length() > maxBytes) return const FileContents(FileKind.tooLarge);
      return of(await file.readAsBytes());
    } on FileSystemException catch (e) {
      return FileContents(FileKind.unreadable, detail: e.osError?.message ?? e.message);
    }
  }

  static FileContents of(Uint8List bytes) {
    // Git's own test for a binary file, so that a file is one here when it is one in a diff.
    if (bytes.sublist(0, math.min(bytes.length, 8000)).contains(0)) return const FileContents(FileKind.binary);
    final lines = const LineSplitter().convert(const Utf8Decoder(allowMalformed: true).convert(bytes));
    if (lines.any((l) => l.length > maxLine)) return const FileContents(FileKind.longLines);
    return FileContents(
      FileKind.text,
      text: FileDiff([for (final (i, l) in lines.indexed) DiffLine(DiffLineKind.context, l, oldNo: i + 1, newNo: i + 1)]),
    );
  }

  bool sameAs(FileContents other) {
    final a = text.lines, b = other.text.lines;
    if (kind != other.kind || detail != other.detail || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].text != b[i].text) return false;
    }
    return true;
  }
}
