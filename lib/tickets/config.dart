import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'github.dart';

/// Which tracker a repository's tickets are in, from `.tickets.json` in its
/// root. The file is committed, so everyone working on the repository uses the
/// same tracker; sign-ins stay on each computer.
///
/// ```json
/// { "provider": "jira", "site": "https://example.atlassian.net", "project": "SPRIG" }
/// ```
///
/// or, for the issues of a GitHub repository:
///
/// ```json
/// { "provider": "github", "repo": "owner/name" }
/// ```
///
/// Without the file the tickets are local files in `.tickets/`.
class TicketsConfig {
  static const fileName = '.tickets.json';
  static const local = 'local';
  static const jira = 'jira';
  static const github = 'github';

  /// [local], [jira] or [github]; anything else is a tracker this version doesn't know.
  final String provider;

  /// Jira: the site, e.g. `https://example.atlassian.net`.
  final String site;

  /// Jira: the project key, e.g. "SPRIG".
  final String project;

  /// Jira: which issues to list, in JQL; empty for the project's most recently updated.
  final String jql;

  /// GitHub: the repository, "owner/name"; empty when the file has none that is valid.
  final String repo;

  const TicketsConfig({this.provider = local, this.site = '', this.project = '', this.jql = '', this.repo = ''});

  bool get isJira => provider == jira;
  bool get isGitHub => provider == github;

  /// What tells two configurations apart.
  String get signature => '$provider|$site|$project|$jql|$repo';

  factory TicketsConfig.fromJson(Map<String, dynamic> j) => TicketsConfig(
    provider: '${j['provider'] ?? local}'.toLowerCase(),
    site: '${j['site'] ?? ''}'.trim().replaceAll(RegExp(r'/+$'), ''),
    project: '${j['project'] ?? ''}'.trim().toUpperCase(),
    jql: '${j['jql'] ?? ''}'.trim(),
    repo: parseGitHubRepo('${j['repo'] ?? ''}') ?? '',
  );

  Map<String, Object> toJson() => {
    'provider': provider,
    if (isJira) 'site': site,
    if (isJira) 'project': project,
    if (isJira && jql.isNotEmpty) 'jql': jql,
    if (isGitHub) 'repo': repo,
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
