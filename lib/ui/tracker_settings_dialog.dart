import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../git/credentials.dart';
import '../repo_controller.dart';
import '../tickets/config.dart';
import '../tickets/github.dart';
import '../tickets/jira.dart';
import '../tickets/local_store.dart';
import '../tickets/store.dart';
import 'actions.dart';
import 'menus.dart';
import 'theme.dart';

/// Chooses where the repository's tickets live (local files, GitHub or Jira) and signs in to it.
Future<void> showTrackerSettings(BuildContext context, RepoController c) => showDialog<void>(
  context: context,
  builder: (_) => _TrackerSettings(c: c),
);

class _TrackerSettings extends StatefulWidget {
  final RepoController c;
  const _TrackerSettings({required this.c});

  @override
  State<_TrackerSettings> createState() => _TrackerSettingsState();
}

class _TrackerSettingsState extends State<_TrackerSettings> {
  static const _tokensPage = 'https://id.atlassian.com/manage-profile/security/api-tokens';
  static const _gitHubTokensPage = 'https://github.com/settings/personal-access-tokens/new';

  RepoController get c => widget.c;

  late String _provider = c.ticketsConfig.isJira
      ? TicketsConfig.jira
      : c.ticketsConfig.isGitHub
      ? TicketsConfig.github
      : TicketsConfig.local;
  late final _repo = TextEditingController(text: c.ticketsConfig.repo);
  final _gitHubToken = TextEditingController();

  /// Whether a GitHub token is saved in Sprig, and whether git has a sign-in for GitHub; null until known.
  bool? _hasGitHubToken;
  bool? _gitSignedIn;

  /// Shows the token field where git's own sign-in would do.
  bool _ownToken = false;
  late final _site = TextEditingController(text: c.ticketsConfig.site);
  late final _project = TextEditingController(text: c.ticketsConfig.project);
  late final _jql = TextEditingController(text: c.ticketsConfig.jql);
  late final _email = TextEditingController(text: c.ticketsConfig.site.isEmpty ? '' : c.accounts?.jiraEmail(c.ticketsConfig.site) ?? '');
  final _token = TextEditingController();

  /// The token already saved for the site in the form, if any.
  String? _savedToken;
  String _savedFor = '';
  bool _busy = false;
  String? _result;
  bool _resultOk = false;

  @override
  void initState() {
    super.initState();
    _loadSaved();
    _loadGitHub();
  }

  @override
  void dispose() {
    for (final t in [_site, _project, _jql, _email, _token, _repo, _gitHubToken]) {
      t.dispose();
    }
    super.dispose();
  }

  /// Fills in the repository from the remotes, and looks for the sign-ins there are.
  Future<void> _loadGitHub() async {
    final found = await c.gitHubRepoFromRemotes().catchError((Object _) => null);
    if (!mounted) return;
    if (_repo.text.isEmpty && found != null) setState(() => _repo.text = found);
    final token = await c.accounts?.gitHubToken();
    final git = await _git.find(GitHubClient.host, path: _credentialPath);
    if (!mounted) return;
    setState(() {
      _hasGitHubToken = token != null;
      _gitSignedIn = git != null;
    });
  }

  GitCredentials get _git => GitCredentials(c.repo.path);
  String? get _gitHubRepo => parseGitHubRepo(_repo.text);
  String get _credentialPath => _gitHubRepo == null ? '' : '$_gitHubRepo.git';

  /// Lets git's credential helper sign in, which opens a window or the browser with a helper that can.
  Future<void> _signInWithGit() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    final path = _credentialPath;
    final found = await _git.find(GitHubClient.host, path: path, interactive: true);
    var text =
        'Git couldn\'t sign in to GitHub: its credential helper has no way to ask. '
        'Set up Git Credential Manager (it comes with a current Git for Windows) or GitHub CLI, or use a token below.';
    var ok = false;
    if (found != null) {
      try {
        final who = await GitHubTicketStore(GitHubClient(() async => GitHubSignIn(found.password, fromGit: true), api: c.gitHubApi), _repo.text).whoAmI();
        await _git.remember(GitHubClient.host, found, path: path);
        text = 'Signed in as $who.';
        ok = true;
      } on TicketStoreException catch (e) {
        text = e.message;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _gitSignedIn = ok;
      _ownToken = !ok;
      _result = text;
      _resultOk = ok;
    });
  }

  Future<void> _forgetGitHubToken() async {
    try {
      await c.accounts?.forgetGitHubToken();
    } catch (e) {
      if (mounted) _show('Could not remove the token: $e', ok: false);
      return;
    }
    if (mounted) setState(() => _hasGitHubToken = false);
  }

  void _show(String text, {required bool ok}) => setState(() {
    _busy = false;
    _result = text;
    _resultOk = ok;
  });

  String? get _siteUrl => normalizeJiraSite(_site.text);

  /// The Jira settings of the other repositories Sprig knows, to copy from:
  /// each distinct setting once, with the names of the repositories that use it.
  late final List<({TicketsConfig config, List<String> repos})> _others = () {
    final found = <String, ({TicketsConfig config, List<String> repos})>{};
    for (final path in c.otherRepos?.call() ?? const <String>[]) {
      final cfg = TicketsConfig.read(path);
      if (!cfg.isJira || cfg.site.isEmpty || cfg.project.isEmpty) continue;
      found.putIfAbsent(cfg.signature, () => (config: cfg, repos: <String>[])).repos.add(p.basename(path));
    }
    return found.values.toList();
  }();

  void _copyFrom(TicketsConfig cfg) {
    setState(() {
      _provider = TicketsConfig.jira;
      _site.text = cfg.site;
      _project.text = cfg.project;
      _jql.text = cfg.jql;
      _result = null;
    });
    // The sign-in is kept per site, so one saved for that site applies here too.
    _loadSaved();
  }

  /// Looks up the sign-in saved for the site as typed, and fills in its email.
  Future<void> _loadSaved() async {
    final site = _siteUrl;
    if (site == null || site == _savedFor) return;
    _savedFor = site;
    final saved = await c.accounts?.jira(site);
    if (!mounted || _savedFor != site) return;
    setState(() {
      _savedToken = saved?.token;
      if (_email.text.trim().isEmpty && saved != null) _email.text = saved.email;
    });
  }

  String get _tokenToUse => _token.text.trim().isNotEmpty ? _token.text.trim() : (_savedToken ?? '');

  String? get _problem {
    if (_provider == TicketsConfig.github) return _gitHubRepo == null ? 'Enter the repository as owner/name, or paste its address on github.com' : null;
    if (_provider != TicketsConfig.jira) return null;
    if (_siteUrl == null) return 'Enter the Jira site, e.g. https://yourcompany.atlassian.net';
    if (_project.text.trim().isEmpty) return 'Enter the project key: the letters before the number in an issue id, e.g. SPRIG for SPRIG-12';
    if (_email.text.trim().isEmpty) return 'Enter the email you sign in to Atlassian with';
    if (_tokenToUse.isEmpty) return 'Paste an API token';
    return null;
  }

  JiraTicketStore _store() => JiraTicketStore(
    JiraClient(_siteUrl!, () async => JiraCredentials(_email.text.trim(), _tokenToUse)),
    _project.text.trim().toUpperCase(),
    jql: _jql.text.trim(),
  );

  Future<void> _testGitHub() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    final name = _gitHubRepo!;
    final typed = _gitHubToken.text.trim();
    final client = typed.isEmpty ? c.gitHubClient(name) : GitHubClient(() async => GitHubSignIn(typed), api: c.gitHubApi);
    final store = GitHubTicketStore(client, name);
    try {
      final by = await client.currentSignIn();
      final who = await store.whoAmI().onError<TicketStoreException>((e, _) {
        // A public repository can still be read; the message below says the sign-in was refused.
        if (e.status == 401 || e.needsSignIn) return '';
        throw e;
      });
      final repo = await store.repository();
      if (!mounted) return;
      if (repo['has_issues'] == false) return _show('$name was found, but issues are turned off in its settings on GitHub.', ok: false);
      if (who.isEmpty) {
        return client.signInRefused
            ? _show('GitHub didn\'t accept the sign-in. $name is public, so its issues can be read but not changed.', ok: false)
            : _show('$name was found. Not signed in, so its issues can be read but not changed.', ok: true);
      }
      final rights = repo['permissions'] as Map? ?? const {};
      final canLabel = rights['triage'] == true || rights['push'] == true;
      _show(
        'Signed in as $who${by!.fromGit ? ' with git\'s sign-in' : ''}. $name was found.'
        '${canLabel ? '' : ' You can add issues and comments, but not labels, which mark an issue as in progress.'}',
        ok: true,
      );
    } on TicketStoreException catch (e) {
      if (mounted) _show(e.message, ok: false);
    }
  }

  Future<void> _saveGitHub() async {
    final typed = _gitHubToken.text.trim();
    if (typed.isNotEmpty) {
      setState(() => _busy = true);
      try {
        await c.accounts?.setGitHubToken(typed);
      } catch (e) {
        if (mounted) _show('Could not save the token: $e', ok: false);
        return;
      }
    }
    if (!mounted) return;
    Navigator.pop(context);
    await c.setTicketsConfig(TicketsConfig(provider: TicketsConfig.github, repo: _gitHubRepo!));
  }

  Future<void> _test() async {
    if (_provider == TicketsConfig.github) return _testGitHub();
    setState(() {
      _busy = true;
      _result = null;
    });
    String text;
    var ok = false;
    String? who;
    try {
      final store = _store();
      who = await store.signIn();
      final name = await store.projectName();
      text = 'Signed in as $who. Project ${store.project} is "$name".';
      ok = true;
    } on TicketStoreException catch (e) {
      // When only the project is wrong, say that the sign-in itself is fine.
      text = who == null ? e.message : 'Signed in as $who, so the email and token are fine.\n\n${e.message}';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = text;
      _resultOk = ok;
    });
  }

  Future<void> _save() async {
    if (_provider == TicketsConfig.github) return _saveGitHub();
    if (_provider != TicketsConfig.jira) {
      Navigator.pop(context);
      await c.setTicketsConfig(const TicketsConfig());
      return;
    }
    final site = _siteUrl!;
    setState(() => _busy = true);
    try {
      await c.accounts?.setJira(site, _email.text.trim(), _tokenToUse);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _result = 'Could not save the sign-in: $e';
        _resultOk = false;
      });
      return;
    }
    if (!mounted) return;
    Navigator.pop(context);
    await c.setTicketsConfig(
      TicketsConfig(provider: TicketsConfig.jira, site: site, project: _project.text.trim().toUpperCase(), jql: _jql.text.trim()),
    );
  }

  List<Widget> _gitHubForm(ColorScheme scheme, TextStyle note) {
    final secrets = c.accounts?.secrets;
    final saved = _hasGitHubToken ?? false;
    final (icon, status) = switch ((saved, _gitSignedIn)) {
      (true, _) => (Icons.check_circle_outline, 'Signed in with the token saved in Sprig.'),
      (_, null) => (Icons.hourglass_empty, 'Looking for git\'s GitHub sign-in…'),
      (_, true) => (Icons.check_circle_outline, 'Signed in: Sprig uses the GitHub sign-in git already has.'),
      (_, false) => (Icons.info_outline, 'Not signed in. A public repository\'s issues can be read, but not changed.'),
    };
    final signedIn = saved || (_gitSignedIn ?? false);
    return [
      const SizedBox(height: 10),
      TextField(
        controller: _repo,
        onChanged: (_) => setState(() => _result = null),
        decoration: const InputDecoration(labelText: 'Repository', hintText: 'owner/name'),
      ),
      const SizedBox(height: 6),
      Text('Saved in ${TicketsConfig.fileName} in the repository, for everyone who works on it.', style: note),
      const SizedBox(height: 14),
      Row(
        children: [
          Icon(icon, size: 18, color: signedIn ? scheme.primary : scheme.outline),
          const SizedBox(width: 8),
          Expanded(child: Text(status, style: const TextStyle(fontSize: 13))),
          if (saved)
            TextButton(onPressed: _busy ? null : _forgetGitHubToken, child: const Text('Remove token'))
          else if (_gitSignedIn == false)
            FilledButton.tonal(onPressed: _busy ? null : _signInWithGit, child: const Text('Sign in…')),
        ],
      ),
      if (!saved && !_ownToken)
        TextButton(onPressed: () => setState(() => _ownToken = true), child: const Text('Use a token instead…'))
      else if (!saved) ...[
        const SizedBox(height: 10),
        TextField(
          controller: _gitHubToken,
          obscureText: true,
          onChanged: (_) => setState(() => _result = null),
          decoration: const InputDecoration(labelText: 'GitHub token (optional)'),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                'Choose this repository and give the token the "Issues: Read and write" permission. '
                '${secrets == null ? 'It stays on this computer.' : 'It stays on this computer, in ${secrets.place}.'}',
                style: secrets != null && !secrets.protected ? note.copyWith(color: scheme.error) : note,
              ),
            ),
            TextButton(onPressed: () => RepoActions.launch(_gitHubTokensPage), child: const Text('Create a token…')),
          ],
        ),
      ],
      const SizedBox(height: 8),
      Text(
        'GitHub issues are only open or closed, so Sprig marks one as in progress with the label "${GitHubTicketStore.inProgressLabel}".',
        style: note,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final note = TextStyle(fontSize: 12.5, color: scheme.outline);
    final jira = _provider == TicketsConfig.jira;
    final gitHub = _provider == TicketsConfig.github;
    final trackerName = gitHub ? 'GitHub' : 'Jira';
    final problem = _problem;
    // Local tickets that switching to a tracker would hide.
    final localCount = c.ticketStore.isLocal ? c.tickets.length : 0;
    final secrets = c.accounts?.secrets;

    return AlertDialog(
      title: const Text('Ticket tracker'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioGroup<String>(
                groupValue: _provider,
                onChanged: (v) => setState(() {
                  _provider = v ?? TicketsConfig.local;
                  _result = null;
                }),
                child: const Column(
                  children: [
                    RadioListTile<String>(
                      value: TicketsConfig.local,
                      title: Text('Local files'),
                      subtitle: Text('Markdown files in ${LocalTicketStore.folder}/, committed with the code'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                    RadioListTile<String>(
                      value: TicketsConfig.github,
                      title: Text('GitHub'),
                      subtitle: Text('The issues of a repository on github.com'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                    RadioListTile<String>(
                      value: TicketsConfig.jira,
                      title: Text('Jira'),
                      subtitle: Text('The issues of one project on a Jira Cloud site'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ],
                ),
              ),
              if (_others.isNotEmpty && !gitHub)
                Builder(
                  builder: (context) => TextButton.icon(
                    icon: const Icon(Icons.copy_all_outlined, size: 18),
                    label: const Text('Copy the settings of another repository…'),
                    onPressed: () {
                      final box = context.findRenderObject() as RenderBox;
                      showActionMenu(context, box.localToGlobal(Offset(0, box.size.height)), [
                        for (final o in _others)
                          MenuAction(
                            '${o.config.project} at ${Uri.tryParse(o.config.site)?.host ?? o.config.site}',
                            icon: Icons.cloud_outlined,
                            detail: 'used by ${o.repos.take(3).join(', ')}${o.repos.length > 3 ? ' and ${o.repos.length - 3} more' : ''}',
                            onTap: () => _copyFrom(o.config),
                          ),
                      ]);
                    },
                  ),
                ),
              if (gitHub) ..._gitHubForm(scheme, note),
              if (jira) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _site,
                        onChanged: (_) {
                          setState(() => _result = null);
                          _loadSaved();
                        },
                        decoration: const InputDecoration(labelText: 'Site', hintText: 'for example https://yourcompany.atlassian.net'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _project,
                        onChanged: (_) => setState(() => _result = null),
                        decoration: const InputDecoration(labelText: 'Project key', hintText: 'for example ABC'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _jql,
                  decoration: const InputDecoration(
                    labelText: 'Issues to list (JQL, optional)',
                    helperText: 'Leave empty for the project\'s 300 most recently updated issues',
                  ),
                ),
                const SizedBox(height: 6),
                Text('These three are saved in ${TicketsConfig.fileName} in the repository, for everyone who works on it.', style: note),
                const SizedBox(height: 14),
                TextField(
                  controller: _email,
                  onChanged: (_) => setState(() => _result = null),
                  decoration: const InputDecoration(labelText: 'Your Atlassian email'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _token,
                  obscureText: true,
                  onChanged: (_) => setState(() => _result = null),
                  decoration: InputDecoration(
                    labelText: 'API token',
                    helperText: _savedToken == null ? null : 'A token is saved for this site. Leave empty to keep it.',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        secrets == null ? 'Your sign-in stays on this computer.' : 'Your sign-in stays on this computer: the token goes in ${secrets.place}.',
                        style: secrets != null && !secrets.protected ? note.copyWith(color: scheme.error) : note,
                      ),
                    ),
                    TextButton(onPressed: () => RepoActions.launch(_tokensPage), child: const Text('Create a token…')),
                  ],
                ),
                const SizedBox(height: 4),
                // Selectable, so the scope names can be copied into the search box on Atlassian's page.
                SelectableText.rich(
                  TextSpan(
                    style: note,
                    children: [
                      const TextSpan(
                        text: 'On that page, "Create API token" (without scopes) needs nothing more. With "Create API token with scopes", choose ',
                      ),
                      const TextSpan(
                        text: 'Jira',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const TextSpan(text: ' and these three scopes, the least Sprig works with:\n'),
                      TextSpan(
                        text: JiraClient.scopes.join('   '),
                        style: monoStyle.copyWith(fontSize: 12, color: scheme.onSurface),
                      ),
                      const TextSpan(
                        text: '\nread:jira-work lists and shows issues, write:jira-work creates and changes them, read:jira-user tells Sprig who you are. ',
                      ),
                      const TextSpan(text: 'A token lasts at most a year.'),
                    ],
                  ),
                ),
              ] else if (!gitHub && (c.ticketsConfig.isJira || c.ticketsConfig.isGitHub))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Saving removes ${TicketsConfig.fileName}. Nothing changes in ${c.ticketsConfig.isJira ? 'Jira' : 'GitHub'}.', style: note),
                ),
              if ((jira || gitHub) && localCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'The $localCount local ticket${localCount == 1 ? '' : 's'} in ${LocalTicketStore.folder}/ stay${localCount == 1 ? 's' : ''} in the repository, '
                    'but ${localCount == 1 ? 'is' : 'are'} not shown while $trackerName is the tracker.',
                    style: note,
                  ),
                ),
              // Test connection and Save stay off until the form is complete; say what it is waiting for.
              if (problem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 16, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Still needed: $problem', style: TextStyle(fontSize: 12.5, color: scheme.primary)),
                      ),
                    ],
                  ),
                ),
              if (_result != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 12),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: _resultOk ? scheme.secondaryContainer : scheme.errorContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: SelectableText(_result!, style: TextStyle(color: _resultOk ? scheme.onSecondaryContainer : scheme.onErrorContainer)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (jira || gitHub)
          Tooltip(
            message: problem ?? 'Check the sign-in and the ${gitHub ? 'repository' : 'project'} without saving',
            child: TextButton(
              onPressed: _busy || problem != null ? null : _test,
              child: _busy ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Test connection'),
            ),
          ),
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        Tooltip(
          message: problem ?? '',
          child: FilledButton(onPressed: _busy || problem != null ? null : _save, child: const Text('Save')),
        ),
      ],
    );
  }
}
