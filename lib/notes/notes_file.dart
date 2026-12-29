import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Thrown by [NotesFile.save] when another program changed the file since it was read.
class NotesChangedException implements Exception {
  const NotesChangedException();
}

/// A Markdown file with notes, usually `TODO.md` in the root of a repository. Its text is given out with `\n` line breaks; saving keeps the line endings
/// and byte order mark the file has.
class NotesFile {
  static const defaultName = 'TODO.md';
  static const _bom = [0xEF, 0xBB, 0xBF];

  final File _file;

  /// The file's bytes as last read or written; null when there was no file.
  Uint8List? _bytes;

  /// The file at [path], which need not exist yet.
  NotesFile(String path) : _file = File(path);

  /// The repository's own notes.
  NotesFile.of(String repoPath) : this(_find(repoPath) ?? p.join(repoPath, defaultName));

  String get path => _file.path;
  String get name => p.basename(path);
  bool get exists => _bytes != null;

  /// The notes in the nearest folder above [repoPath] that has some, for projects of several repositories; null if none has.
  static String? findAbove(String repoPath) {
    for (var folder = p.dirname(p.absolute(repoPath)); ; folder = p.dirname(folder)) {
      final found = _find(folder);
      if (found != null) return found;
      if (p.dirname(folder) == folder) return null;
    }
  }

  /// The notes in [folder]. They may be spelled `todo.md`, which is another file where names are case-sensitive.
  static String? _find(String folder) {
    final usual = p.join(folder, defaultName);
    if (File(usual).existsSync()) return usual;
    try {
      for (final e in Directory(folder).listSync()) {
        if (e is File && p.basename(e.path).toLowerCase() == defaultName.toLowerCase()) return e.path;
      }
    } on FileSystemException {
      // A folder that can't be listed has no notes to offer.
    }
    return null;
  }

  Uint8List? _readBytes() => _file.existsSync() ? _file.readAsBytesSync() : null;

  static String _decode(Uint8List? bytes) => bytes == null ? '' : utf8.decode(bytes);

  /// Reads the file; empty when there is none. Throws a [FormatException] if it isn't UTF-8.
  String read() {
    final bytes = _readBytes();
    final text = _decode(bytes).replaceAll('\r\n', '\n');
    _bytes = bytes;
    return text;
  }

  /// Writes [text]. Throws a [NotesChangedException], and writes nothing, if the file isn't as it was last read,
  /// unless [overwrite] is set.
  void save(String text, {bool overwrite = false}) {
    final now = _readBytes();
    if (!overwrite && !listEquals(now, _bytes)) throw const NotesChangedException();
    final old = _bytes;
    final marked = old != null && old.length >= 3 && listEquals(old.sublist(0, 3), _bom);
    final bytes = Uint8List.fromList([if (marked) ..._bom, ...utf8.encode(keepLineEndings(_decode(old), text))]);
    _file.writeAsBytesSync(bytes, flush: true);
    _bytes = bytes;
  }
}

/// [edited], whose line breaks are `\n`, with the line endings of [original]. Lines above and below the change keep
/// their own; changed ones get the ending of the first line.
String keepLineEndings(String original, String edited) {
  List<String> lines(String s) => [for (final m in RegExp(r'[^\n]*\n|[^\n]+$').allMatches(s)) m[0]!];
  String plain(String line) => line.endsWith('\r\n') ? '${line.substring(0, line.length - 2)}\n' : line;

  final old = lines(original);
  if (old.isEmpty || !original.contains('\r\n')) return edited;
  final now = lines(edited);
  final shorter = old.length < now.length ? old.length : now.length;
  var top = 0;
  while (top < shorter && plain(old[top]) == now[top]) {
    top++;
  }
  var bottom = 0;
  while (bottom < shorter - top && plain(old[old.length - 1 - bottom]) == now[now.length - 1 - bottom]) {
    bottom++;
  }
  final crlf = old.first.endsWith('\r\n');
  final changed = now.sublist(top, now.length - bottom).join();
  return old.take(top).join() + (crlf ? changed.replaceAll('\n', '\r\n') : changed) + old.skip(old.length - bottom).join();
}
