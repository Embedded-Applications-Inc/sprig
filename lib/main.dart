import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'git/repository.dart';
import 'repo_controller.dart';
import 'ui/actions.dart';
import 'ui/dialogs.dart';
import 'ui/first_commit_dialog.dart';
import 'ui/menus.dart';
import 'ui/repo_page.dart';
import 'ui/settings_dialog.dart';
import 'ui/theme.dart';

final messengerKey = GlobalKey<ScaffoldMessengerState>();

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(SprigApp(prefs: prefs, initialPaths: args));
}

class SprigApp extends StatefulWidget {
  final SharedPreferences prefs;
  final List<String> initialPaths;
  const SprigApp({super.key, required this.prefs, this.initialPaths = const []});

  @override
  State<SprigApp> createState() => _SprigAppState();
}

class _SprigAppState extends State<SprigApp> {
  late ThemeMode _mode = ThemeMode.values.byName(widget.prefs.getString('theme') ?? 'system');

  void _cycleTheme() {
    setState(() {
      _mode = switch (_mode) {
        ThemeMode.system => ThemeMode.dark,
        ThemeMode.dark => ThemeMode.light,
        ThemeMode.light => ThemeMode.system,
      };
    });
    widget.prefs.setString('theme', _mode.name);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sprig',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: messengerKey,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: _mode,
      home: Shell(prefs: widget.prefs, initialPaths: widget.initialPaths, themeMode: _mode, onCycleTheme: _cycleTheme),
    );
  }
}

/// Tabbed shell: one tab per open repository plus a start page.
class Shell extends StatefulWidget {
  final SharedPreferences prefs;
  final List<String> initialPaths;
  final ThemeMode themeMode;
  final VoidCallback onCycleTheme;
  const Shell({super.key, required this.prefs, required this.initialPaths, required this.themeMode, required this.onCycleTheme});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  final _tabs = <RepoController>[];
  int _active = -1; // -1 = start page
  bool _dragging = false; // a file drag is over the window
  late int _sidebarMaxRows = widget.prefs.getInt('sidebarMaxRows') ?? defaultSidebarMaxRows;

  List<String> get _recent => widget.prefs.getStringList('recent') ?? [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final t in _tabs) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back to the window: pick up changes made in editors/terminals.
    if (state == AppLifecycleState.resumed && _active >= 0) _tabs[_active].refresh();
  }

  Future<void> _restore() async {
    final paths = widget.initialPaths.isNotEmpty ? widget.initialPaths : (widget.prefs.getStringList('open') ?? []);
    for (final path in paths) {
      await _open(path, quiet: widget.initialPaths.isEmpty);
    }
    final last = widget.prefs.getInt('active') ?? 0;
    if (widget.initialPaths.isEmpty && _tabs.isNotEmpty) setState(() => _active = last.clamp(0, _tabs.length - 1));
  }

  void _persist() {
    widget.prefs.setStringList('open', _tabs.map((t) => t.repo.path).toList());
    widget.prefs.setInt('active', _active);
  }

  void _toast(String msg, {bool isError = false}) {
    final m = messengerKey.currentState;
    if (m == null) return;
    final scheme = Theme.of(context).colorScheme;
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        content: Text(
          msg,
          maxLines: 8,
          overflow: TextOverflow.ellipsis,
          style: isError ? TextStyle(color: scheme.onErrorContainer) : null,
        ),
        behavior: SnackBarBehavior.floating,
        width: 560,
        backgroundColor: isError ? scheme.errorContainer : null,
        duration: Duration(seconds: isError ? 8 : 3),
        showCloseIcon: true,
        closeIconColor: isError ? scheme.onErrorContainer : null,
      ),
    );
  }

  Future<void> _open(String dir, {bool quiet = false}) async {
    final root = await GitRepository.findRoot(dir);
    if (root == null) {
      if (!quiet) _toast('"$dir" is not inside a git repository', isError: true);
      return;
    }
    final existing = _tabs.indexWhere((t) => t.repo.path == root);
    if (existing >= 0) {
      setState(() => _active = existing);
      _touchRecent(root);
      _persist();
      return;
    }
    final c = RepoController(GitRepository(root))..onMessage = _toast;
    // Remember each repository's log view (branches shown, walk options).
    final saved = widget.prefs.getString('view:$root');
    if (saved != null) {
      try {
        c.viewFromJson(jsonDecode(saved) as Map<String, dynamic>);
      } catch (_) {}
    }
    c.onViewChanged = () => widget.prefs.setString('view:$root', jsonEncode(c.viewToJson()));
    setState(() {
      _tabs.add(c);
      _active = _tabs.length - 1;
    });
    _touchRecent(root);
    _persist();
    await c.init();
  }

  /// Moves [root] to the top of the recently viewed list (opening a repo or switching to its tab).
  void _touchRecent(String root) {
    final recent = [root, ..._recent.where((r) => r != root)].take(15).toList();
    widget.prefs.setStringList('recent', recent);
  }

  /// Recently viewed repositories, most recent first, for the + menu and the tab line's right-click menu.
  /// The active tab's repo is left out; repos that are already open switch to their tab.
  List<MenuAction> _recentMenu() {
    final current = _active >= 0 ? _tabs[_active].repo.path : null;
    final items = <MenuAction>[
      for (final r in _recent.where((r) => r != current))
        MenuAction(
          p.basename(r),
          detail: p.normalize(r),
          icon: _tabs.any((t) => t.repo.path == r) ? Icons.tab_outlined : Icons.history,
          // A folder that has since been moved or deleted is shown but can't be opened.
          onTap: Directory(r).existsSync() ? () => _open(r) : null,
        ),
    ];
    return items.isEmpty ? [const MenuAction('No recently viewed repositories')] : items;
  }

  List<MenuAction> _newRepoMenu() => [
    MenuAction('Open repository…', icon: Icons.folder_open, onTap: _pickFolder),
    MenuAction('Create repository…', icon: Icons.create_new_folder_outlined, onTap: _create),
    MenuAction('Clone repository…', icon: Icons.cloud_download_outlined, onTap: _clone),
  ];

  void _close(int i) {
    setState(() {
      _tabs.removeAt(i).dispose();
      if (_active >= _tabs.length) _active = _tabs.length - 1;
    });
    _persist();
  }

  /// Opens a tab for each dropped folder; a dropped file opens the repo it lives in.
  Future<void> _openDropped(DropDoneDetails d) async {
    setState(() => _dragging = false);
    for (final f in d.files) {
      await _open(FileSystemEntity.isDirectorySync(f.path) ? f.path : p.dirname(f.path));
    }
  }

  Future<void> _editSettings() async {
    final rows = await showSettingsDialog(context, sidebarMaxRows: _sidebarMaxRows);
    if (rows == null) return;
    setState(() => _sidebarMaxRows = rows);
    widget.prefs.setInt('sidebarMaxRows', rows);
  }

  Future<void> _pickFolder() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Open repository');
    if (dir != null) await _open(dir);
  }

  Future<void> _create() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Create repository here');
    if (dir == null || !mounted) return;
    final existing = await GitRepository.findRoot(dir);
    if (!mounted) return;
    if (existing != null && p.equals(existing, dir)) {
      if (await confirm(context, 'Already a repository', '"$dir" is already a git repository. Open it instead?', action: 'Open')) {
        await _open(dir);
      }
      return;
    }
    if (existing != null &&
        !await confirm(
          context,
          'Inside another repository',
          '"$dir" is inside the repository "$existing". Creating a nested repository is usually a mistake '
              '(consider a submodule instead). Create it anyway?',
          action: 'Create anyway',
          danger: true,
        )) {
      return;
    }
    final hasFiles = Directory(dir).listSync().isNotEmpty;
    final defaultBranch = await GitRepository.defaultBranchName();
    if (!mounted) return;
    final r = await askText(
      context,
      title: 'Create repository',
      hint: dir,
      label: 'Initial branch',
      initial: defaultBranch,
      checkLabel: hasFiles ? 'Review and commit the files already here (suggests a .gitignore)' : 'Create an initial commit (adds README.md)',
      checkInitial: true,
      action: 'Create',
    );
    if (r == null || !mounted) return;
    try {
      // An empty folder gets a README commit straight away; existing files go through review.
      final repo = await GitRepository.init(dir, branch: r.$1, initialCommit: r.$3 && !hasFiles);
      if (r.$3 && hasFiles && mounted) {
        final committed = await FirstCommitDialog.show(context, repo);
        _toast(committed ? 'Created repository and made the first commit' : 'Created repository (no commit yet)');
      } else {
        _toast('Created repository in $dir');
      }
    } on GitException catch (e) {
      // The repo may exist even if the initial commit failed (e.g. no user.name set).
      _toast(e.message, isError: true);
    }
    await _open(dir);
  }

  Future<void> _clone() async {
    final r = await askText(
      context,
      title: 'Clone repository',
      label: 'Repository URL',
      secondLabel: 'Parent folder (defaults to your home folder)',
      action: 'Clone',
    );
    if (r == null || !mounted) return;
    final url = r.$1;
    final parent = r.$2.isEmpty ? (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.current.path) : r.$2;
    var name = p.basename(url.replaceAll(RegExp(r'/+$'), ''));
    if (name.endsWith('.git')) name = name.substring(0, name.length - 4);
    final dest = p.join(parent, name);
    final code = await runWithProgress(context, 'Clone $name', (l) => GitRepository.clone(url, dest, l));
    if (code == 0) await _open(dest);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: _openDropped,
        child: Stack(
          children: [
            _body(scheme),
            if (_dragging) Positioned.fill(child: IgnorePointer(child: _dropHint(scheme))),
          ],
        ),
      ),
    );
  }

  /// Shown over the window while a folder is dragged onto it.
  Widget _dropHint(ColorScheme scheme) {
    return Container(
      margin: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        border: Border.all(color: scheme.primary, width: 2),
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Text(
        'Drop a folder to open its repository',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: scheme.onPrimaryContainer),
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    return Column(
      children: [
        GestureDetector(
          // Right-click on the tab line (outside a repo tab) lists recently viewed repositories.
          onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, [..._recentMenu(), const MenuAction.divider(), ..._newRepoMenu()]),
          child: Container(
            height: 40,
            color: scheme.surfaceContainer,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Icon(Icons.account_tree_rounded, size: 20, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      _tab(-1, 'Start', Icons.home_outlined),
                      for (var i = 0; i < _tabs.length; i++) _tab(i, _tabs[i].repo.name, Icons.folder_outlined),
                      Builder(
                        builder: (context) => IconButton(
                          tooltip: 'Open, create or clone a repository, or reopen a recent one',
                          icon: const Icon(Icons.add, size: 18),
                          onPressed: () {
                            // Drop the menu down from the button's bottom-left corner.
                            final box = context.findRenderObject() as RenderBox;
                            showActionMenu(context, box.localToGlobal(Offset(0, box.size.height)), [
                              ..._newRepoMenu(),
                              const MenuAction.divider(),
                              ..._recentMenu(),
                            ]);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Theme: ${widget.themeMode.name}',
                  icon: Icon(switch (widget.themeMode) {
                    ThemeMode.system => Icons.brightness_auto,
                    ThemeMode.dark => Icons.dark_mode,
                    ThemeMode.light => Icons.light_mode,
                  }, size: 18),
                  onPressed: widget.onCycleTheme,
                ),
                IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined, size: 18), onPressed: _editSettings),
                const SizedBox(width: 6),
              ],
            ),
          ),
        ),
        const Divider(),
        Expanded(
          child: _active < 0
              ? _StartPage(
                  recent: _recent,
                  onOpen: _open,
                  onPick: _pickFolder,
                  onClone: _clone,
                  onCreate: _create,
                  onForget: (r) {
                    widget.prefs.setStringList('recent', _recent.where((x) => x != r).toList());
                    setState(() {});
                  },
                )
              : IndexedStack(
                  index: _active,
                  children: [for (final t in _tabs) RepoPage(key: ObjectKey(t), c: t, sidebarMaxRows: _sidebarMaxRows)],
                ),
        ),
      ],
    );
  }

  Widget _tab(int i, String label, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    final active = i == _active;
    return Padding(
      padding: const EdgeInsets.only(top: 5, right: 2),
      child: GestureDetector(
        // Middle-click closes a tab, like in a browser.
        onTertiaryTapUp: i < 0 ? null : (_) => _close(i),
        onSecondaryTapUp: i < 0
            ? null
            : (d) => showActionMenu(context, d.globalPosition, [
                // git reports the root with forward slashes; normalize for Explorer.
                MenuAction('Open repository folder', icon: Icons.folder_open, onTap: () => RepoActions.launch(p.normalize(_tabs[i].repo.path))),
                const MenuAction.divider(),
                ..._recentMenu(),
              ]),
        child: Material(
          color: active ? scheme.surface : Colors.transparent,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
          child: InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
            onTap: () {
              setState(() => _active = i);
              if (i >= 0) {
                _tabs[i].refresh();
                _touchRecent(_tabs[i].repo.path);
              }
              _persist();
            },
            child: Padding(
              padding: EdgeInsets.only(left: 12, right: i < 0 ? 12 : 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: active ? scheme.primary : scheme.outline),
                  const SizedBox(width: 6),
                  Text(label, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : null)),
                  if (i >= 0)
                    IconButton(
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      iconSize: 14,
                      icon: const Icon(Icons.close),
                      onPressed: () => _close(i),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StartPage extends StatelessWidget {
  final List<String> recent;
  final void Function(String) onOpen;
  final VoidCallback onPick;
  final VoidCallback onClone;
  final VoidCallback onCreate;
  final void Function(String) onForget;
  const _StartPage({
    required this.recent,
    required this.onOpen,
    required this.onPick,
    required this.onClone,
    required this.onCreate,
    required this.onForget,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(32),
          children: [
            Row(
              children: [
                Icon(Icons.account_tree_rounded, size: 40, color: scheme.primary),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Sprig', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
                    Text('A friendly git log for every day', style: TextStyle(color: scheme.outline)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(child: _bigButton(context, Icons.folder_open, 'Open', 'A folder in a git work tree, or drop one here', onPick)),
                const SizedBox(width: 12),
                Expanded(child: _bigButton(context, Icons.create_new_folder_outlined, 'Create', 'Start a new repository in a folder', onCreate)),
                const SizedBox(width: 12),
                Expanded(child: _bigButton(context, Icons.cloud_download_outlined, 'Clone', 'Copy a remote repository', onClone)),
              ],
            ),
            const SizedBox(height: 28),
            if (recent.isNotEmpty) ...[
              Text(
                'RECENT',
                style: TextStyle(fontSize: 11.5, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
              ),
              const SizedBox(height: 6),
              Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                color: scheme.surfaceContainerLow,
                child: Column(
                  children: [
                    for (final r in recent)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(p.basename(r), style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(r, overflow: TextOverflow.ellipsis),
                        onTap: () => onOpen(r),
                        trailing: IconButton(tooltip: 'Remove from list', icon: const Icon(Icons.close, size: 16), onPressed: () => onForget(r)),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _bigButton(BuildContext context, IconData icon, String title, String sub, VoidCallback onTap) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Icon(icon, size: 28, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                    Text(sub, style: TextStyle(color: scheme.outline, fontSize: 12.5)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
