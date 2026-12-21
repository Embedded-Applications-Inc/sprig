import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Which tracker a repository's tickets are in, from `.tickets.json` in its
/// root. The file is committed, so everyone working on the repository uses the
/// same tracker; sign-ins stay on each computer.
///
/// ```json
/// { "provider": "jira", "site": "https://example.atlassian.net", "project": "SPRIG" }
/// ```
///
/// Without the file the tickets are local files in `.tickets/`.
class TicketsConfig {
  static const fileName = '.tickets.json';
  static const local = 'local';
  static const jira = 'jira';

  /// [local] or [jira]; anything else is a tracker this version doesn't know.
  final String provider;

  /// Jira: the site, e.g. `https://example.atlassian.net`.
  final String site;

  /// Jira: the project key, e.g. "SPRIG".
  final String project;

  /// Jira: which issues to list, in JQL; empty for the project's most recently updated.
  final String jql;

  const TicketsConfig({this.provider = local, this.site = '', this.project = '', this.jql = ''});

  bool get isJira => provider == jira;

  /// What tells two configurations apart.
  String get signature => '$provider|$site|$project|$jql';

  factory TicketsConfig.fromJson(Map<String, dynamic> j) => TicketsConfig(
    provider: '${j['provider'] ?? local}'.toLowerCase(),
    site: '${j['site'] ?? ''}'.trim().replaceAll(RegExp(r'/+$'), ''),
    project: '${j['project'] ?? ''}'.trim().toUpperCase(),
    jql: '${j['jql'] ?? ''}'.trim(),
  );

  Map<String, Object> toJson() => {
    'provider': provider,
    if (isJira) 'site': site,
    if (isJira) 'project': project,
    if (isJira && jql.isNotEmpty) 'jql': jql,
  };

  static File _file(String repoPath) => File(p.join(repoPath, fileName));

  /// The repository's configuration; local when there is no file or it can't be read.
  static TicketsConfig read(String repoPath) {
    try {
      final f = _file(repoPath);
      if (!f.existsSync()) return const TicketsConfig();
      final j = jsonDecode(f.readAsStringSync());
      return j is Map<String, dynamic> ? TicketsConfig.fromJson(j) : const TicketsConfig();
    } on FileSystemException {
      return const TicketsConfig();
    } on FormatException {
      return const TicketsConfig();
    }
  }

  /// Writes the file, or removes it for local tickets, which need none.
  Future<void> write(String repoPath) async {
    final f = _file(repoPath);
    if (provider == local) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.writeAsString('${const JsonEncoder.withIndent('  ').convert(toJson())}\n');
  }
}
