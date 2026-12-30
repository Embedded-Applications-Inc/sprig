import 'package:path/path.dart' as p;

bool isMarkdown(String path) => const {'.md', '.markdown'}.contains(p.posix.extension(path).toLowerCase());

/// [text] with the settings some files start with, between two lines of `---`, as a code block. As Markdown they would
/// be a line and a heading.
String frontMatterAsCode(String text) {
  final settings = RegExp(r'^---\n(.*?)\n---(?:\n|$)', dotAll: true).firstMatch(text);
  return settings == null ? text : '```yaml\n${settings[1]}\n```\n\n${text.substring(settings.end)}';
}

/// The path in the repository that [link] in the file at [from] leads to. A leading slash is the repository's root.
/// Null when it leads elsewhere: to the web, out of the repository, or to a place in the same file.
String? linkedPath(String from, String link) {
  final uri = Uri.tryParse(link);
  if (uri == null || uri.hasScheme || uri.hasAuthority || uri.path.isEmpty) return null;
  final path = _decode(uri.path);
  if (path == null) return null;
  final full = p.posix.normalize(path.startsWith('/') ? path.substring(1) : p.posix.join(p.posix.dirname(from), path));
  return full == '..' || full.startsWith('../') || full.startsWith('/') ? null : full;
}

/// The heading that [link] leads to in its file, as [headingAnchor] names it; null if it names none.
String? linkedHeading(String link) {
  final heading = _decode(Uri.tryParse(link)?.fragment ?? '');
  return heading == null || heading.isEmpty ? null : heading.toLowerCase();
}

/// Null when the bytes that [text] gives as `%xx` are not UTF-8.
String? _decode(String text) {
  try {
    return Uri.decodeComponent(text);
  } on FormatException {
    return null;
  }
}

/// Whether [link] is one to hand to the browser or mail program. A file may come from anyone, so nothing else is.
bool isWebLink(String link) => const {'http', 'https', 'mailto'}.contains(Uri.tryParse(link)?.scheme);

/// What GitHub calls the heading [text] in a link such as `#getting-started`.
String headingAnchor(String text) =>
    text.trim().toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}_\- ]', unicode: true), '').replaceAll(' ', '-');
