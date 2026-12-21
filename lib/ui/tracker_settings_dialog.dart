import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../repo_controller.dart';
import '../tickets/config.dart';
import '../tickets/jira.dart';
import '../tickets/local_store.dart';
import '../tickets/store.dart';
import 'actions.dart';
import 'menus.dart';
import 'theme.dart';

/// Chooses where the repository's tickets live (local files or Jira) and signs in to Jira.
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

  RepoController get c => widget.c;

  late String _provider = c.ticketsConfig.isJira ? TicketsConfig.jira : TicketsConfig.local;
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
  }

  @override
  void dispose() {
    for (final t in [_site, _project, _jql, _email, _token]) {
      t.dispose();
    }
    super.dispose();
  }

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

  Future<void> _test() async {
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final note = TextStyle(fontSize: 12.5, color: scheme.outline);
    final jira = _provider == TicketsConfig.jira;
    final problem = _problem;
    // Local tickets that switching to Jira would hide.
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
                      value: TicketsConfig.jira,
                      title: Text('Jira'),
                      subtitle: Text('The issues of one project on a Jira Cloud site'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ],
                ),
              ),
              if (_others.isNotEmpty)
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
                        secrets == null
                            ? 'Your sign-in stays on this computer.'
                            : 'Your sign-in stays on this computer: the token goes in ${secrets.place}.',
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
                        text:
                            '\nread:jira-work lists and shows issues, write:jira-work creates and changes them, read:jira-user tells Sprig who you are. ',
                      ),
                      const TextSpan(text: 'A token lasts at most a year.'),
                    ],
                  ),
                ),
              ] else if (c.ticketsConfig.isJira)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Saving removes ${TicketsConfig.fileName}. Nothing changes in Jira.', style: note),
                ),
              if (jira && localCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'The $localCount local ticket${localCount == 1 ? '' : 's'} in ${LocalTicketStore.folder}/ stay${localCount == 1 ? 's' : ''} in the repository, '
                    'but ${localCount == 1 ? 'is' : 'are'} not shown while Jira is the tracker.',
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
        if (jira)
          Tooltip(
            message: problem ?? 'Check the sign-in and the project without saving',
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
