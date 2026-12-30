import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'collections.dart';
import 'diff_settings.dart';
import 'git/repository.dart';
import 'repo_controller.dart';
import 'secrets.dart';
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
  bool _restoring = true; // last session's tabs aren't back yet
  late int _sidebarMaxRows = widget.prefs.getInt('sidebarMaxRows') ?? defaultSidebarMaxRows;

  /// Saved collections, in the order they were made.
  late final List<RepoCollection> _collections = RepoCollection.decode(widget.prefs.getString('collections'));

  /// Open repo path → id of the collection whose group the tab is in.
  final _groupOf = <String, String>{};

  /// Ids of groups whose tabs are hidden behind their chip.
  late final Set<String> _collapsed = {...?widget.prefs.getStringList('collapsedGroups')};

  List<String> get _recent => widget.prefs.getStringList('recent') ?? [];

  /// Sign-ins for ticket trackers, shared by every tab.
  late final TicketAccounts _accounts = TicketAccounts(widget.prefs, SecretStore.forPlatform(widget.prefs));

  late final DiffSettings _diffSettings = DiffSettings(widget.prefs);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    try {
      final saved = jsonDecode(widget.prefs.getString('openGroups') ?? '{}') as Map<String, dynamic>;
      for (final e in saved.entries) {
        if (_collection(e.value as String) != null) _groupOf[e.key] = e.value as String;
      }
    } catch (_) {}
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
    if (state == AppLifecycleState.resumed && _active >= 0 && _tabs[_active].started) _tabs[_active].refresh();
  }

  /// Brings back last session's tabs (or opens the folders given on the command line) all at once.
  /// Only the active tab loads now; the others load when they are first shown.
  Future<void> _restore() async {
    final fromArgs = widget.initialPaths.isNotEmpty;
    final paths = fromArgs ? widget.initialPaths : (widget.prefs.getStringList('open') ?? []);
    final roots = await _openMany(paths, quiet: !fromArgs);
    if (!mounted) return;
    final last = widget.prefs.getInt('active') ?? 0;
    setState(() {
      _restoring = false;
      if (_tabs.isEmpty) return;
      // Folders from the command line: show the last one given, as if each had been opened in turn.
      final lastArg = roots.lastWhere((r) => r != null, orElse: () => null);
      _show(fromArgs ? _tabs.indexWhere((t) => t.repo.path == lastArg) : last.clamp(0, _tabs.length - 1));
    });
    if (_active >= 0) _touchRecent(_tabs[_active].repo.path);
    _persist();
  }

  /// Adds tabs for [dirs] in one go, in [group] if given, without loading them or changing the
  /// active tab. Returns each folder's repository root (null when it isn't in one). A repo that is
  /// already open keeps its tab (moving into [group]).
  Future<List<String?>> _openMany(List<String> dirs, {bool quiet = false, String? group}) async {
    final roots = await Future.wait(dirs.map(GitRepository.findRoot));
    if (!mounted) return roots;
    final added = <RepoController>[];
    for (var i = 0; i < dirs.length; i++) {
      final root = roots[i];
      if (root == null) {
        if (!quiet) _toast('"${dirs[i]}" is not inside a git repository', isError: true);
      } else if (!_tabs.any((t) => t.repo.path == root) && !added.any((t) => t.repo.path == root)) {
        added.add(_newTab(root));
      }
    }
    setState(() {
      _tabs.addAll(added);
      if (group != null) {
        for (final root in roots.nonNulls) {
          _groupOf[root] = group;
        }
      }
    });
    return roots;
  }

  RepoController _newTab(String root) {
    final c = RepoController(GitRepository(root))
      ..diffSettings = _diffSettings
      ..onMessage = _toast
      ..accounts = _accounts
      ..otherRepos = () => {for (final t in _tabs) t.repo.path, ..._recent}.where((r) => r != root).toList();
    // Remember each repository's log view (branches shown, walk options).
    final saved = widget.prefs.getString('view:$root');
    if (saved != null) {
      try {
        c.viewFromJson(jsonDecode(saved) as Map<String, dynamic>);
      } catch (_) {}
    }
    c.onViewChanged = () => widget.prefs.setString('view:$root', jsonEncode(c.viewToJson()));
    return c;
  }

  void _persist() {
    if (_restoring) return;
    final open = {for (final t in _tabs) t.repo.path};
    _groupOf.removeWhere((path, id) => !open.contains(path) || _collection(id) == null);
    _collapsed.removeWhere((id) => !_groupOf.containsValue(id));
    widget.prefs.setStringList('open', _tabs.map((t) => t.repo.path).toList());
    widget.prefs.setInt('active', _active);
    widget.prefs.setString('openGroups', jsonEncode(_groupOf));
    widget.prefs.setStringList('collapsedGroups', _collapsed.toList());
  }

  void _saveCollections() => widget.prefs.setString('collections', RepoCollection.encode(_collections));

  RepoCollection? _collection(String id) => _collections.where((c) => c.id == id).firstOrNull;

  /// The collection whose group [t] is in, if any.
  RepoCollection? _groupOfTab(RepoController t) {
    final id = _groupOf[t.repo.path];
    return id == null ? null : _collection(id);
  }

  /// Makes tab [i] active (call inside setState). A tab in a collapsed group opens its group.
  void _show(int i) {
    _active = i;
    final g = i >= 0 ? _groupOf[_tabs[i].repo.path] : null;
    if (g != null) _collapsed.remove(g);
  }

  bool _hidden(int i) {
    final g = _groupOfTab(_tabs[i])?.id;
    return g != null && _collapsed.contains(g);
  }

  /// The tab nearest to [from] on the bar that isn't hidden in a collapsed group, or -1 (start page).
  int _nearestVisible(int from) {
    final order = [for (final (_, tabs) in _runs()) ...tabs];
    final pos = order.indexOf(from);
    for (var d = 1; d < order.length; d++) {
      for (final j in [pos + d, pos - d]) {
        if (j >= 0 && j < order.length && !_hidden(order[j])) return order[j];
      }
    }
    return -1;
  }

  List<(String?, List<int>)> _runs() => tabBarRuns([for (final t in _tabs) _groupOfTab(t)?.id]);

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

  /// Opens (or switches to) the tab for the repository holding [dir] and returns its root.
  /// With [group], the tab joins that collection's group, moving there if it was already open.
  Future<String?> _open(String dir, {bool quiet = false, String? group}) async {
    final root = await GitRepository.findRoot(dir);
    if (!mounted) return null;
    if (root == null) {
      if (!quiet) _toast('"$dir" is not inside a git repository', isError: true);
      return null;
    }
    final existing = _tabs.indexWhere((t) => t.repo.path == root);
    if (existing >= 0) {
      setState(() {
        if (group != null) _groupOf[root] = group;
        _show(existing);
      });
      _touchRecent(root);
      _persist();
      return root;
    }
    final c = _newTab(root);
    setState(() {
      _tabs.add(c);
      if (group != null) _groupOf[root] = group;
      _show(_tabs.length - 1);
    });
    _touchRecent(root);
    _persist();
    await c.init();
    return root;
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

  void _close(int i) => _closeTabs([_tabs[i]]);

  /// Closes [gone]. The active tab stays active if it is still open; otherwise the tab that took
  /// its place on the bar becomes active.
  void _closeTabs(Iterable<RepoController> gone) {
    final closing = gone.toSet();
    if (closing.isEmpty) return;
    final current = _active >= 0 ? _tabs[_active] : null;
    setState(() {
      final before = current == null ? 0 : _tabs.take(_active).where(closing.contains).length;
      _tabs.removeWhere(closing.contains);
      for (final t in closing) {
        t.dispose();
      }
      if (current == null) return;
      if (!closing.contains(current)) {
        _active = _tabs.indexOf(current);
      } else {
        _active = (_active - before).clamp(-1, _tabs.length - 1);
        if (_active >= 0 && _hidden(_active)) _active = _nearestVisible(_active);
      }
    });
    _persist();
  }

  List<RepoController> _tabsIn(String id) => [
    for (final t in _tabs)
      if (_groupOf[t.repo.path] == id) t,
  ];

  /// Opens every repository in [col] as one group, all at once, and switches to its first tab.
  /// Only that tab loads now; the others load when they are first shown.
  Future<void> _openCollection(RepoCollection col) async {
    if (col.paths.isEmpty) {
      _toast('"${col.name}" is empty. Right-click a tab to add it to the collection.');
      return;
    }
    final missing = [
      for (final path in col.paths)
        if (!Directory(path).existsSync()) path,
    ];
    final roots = await _openMany([
      for (final path in col.paths)
        if (!missing.contains(path)) path,
    ], group: col.id);
    if (!mounted) return;
    final first = roots.nonNulls.firstOrNull;
    if (first != null) {
      setState(() => _show(_tabs.indexWhere((t) => t.repo.path == first)));
      _touchRecent(first);
      _persist();
    }
    if (missing.isNotEmpty) {
      _toast(
        '${missing.length == 1 ? 'A repository' : '${missing.length} repositories'} in "${col.name}" could not be found:\n'
        '${missing.map(p.normalize).join('\n')}',
        isError: true,
      );
    }
  }

  void _toggleGroup(String id) {
    setState(() {
      if (_collapsed.remove(id)) return;
      _collapsed.add(id);
      if (_active >= 0 && _hidden(_active)) _active = _nearestVisible(_active);
    });
    _persist();
  }

  /// Puts tab [t] in [col]'s group and saves it in the collection. A tab in another group moves
  /// out of that collection.
  void _addToCollection(RepoController t, RepoCollection col) {
    final path = t.repo.path;
    final old = _groupOfTab(t);
    setState(() {
      if (old != null && old != col) old.paths.remove(path);
      if (!col.paths.contains(path)) col.paths.add(path);
      _groupOf[path] = col.id;
      _collapsed.remove(col.id);
    });
    _saveCollections();
    _persist();
  }

  void _removeFromCollection(RepoController t) {
    final col = _groupOfTab(t);
    if (col == null) return;
    setState(() {
      col.paths.remove(t.repo.path);
      _groupOf.remove(t.repo.path);
    });
    _saveCollections();
    _persist();
  }

  /// Asks for a name and makes a collection holding [tabs].
  Future<void> _newCollection(List<RepoController> tabs) async {
    final r = await askText(
      context,
      title: 'New collection',
      label: 'Name',
      hint: tabs.isEmpty ? null : 'Holds ${tabs.map((t) => t.repo.name).join(', ')}',
      action: 'Create',
    );
    if (r == null || !mounted) return;
    final col = RepoCollection(id: DateTime.now().microsecondsSinceEpoch.toString(), name: r.$1, color: _collections.length % collectionColors.length);
    setState(() => _collections.add(col));
    for (final t in tabs) {
      if (_tabs.contains(t)) _addToCollection(t, col);
    }
    _saveCollections();
  }

  Future<void> _renameCollection(RepoCollection col) async {
    final r = await askText(context, title: 'Rename collection', label: 'Name', initial: col.name, action: 'Rename');
    if (r == null || !mounted) return;
    setState(() => col.name = r.$1);
    _saveCollections();
  }

  void _pickColor(RepoCollection col, Offset at) {
    final b = Theme.of(context).brightness;
    showActionMenu(context, at, [
      for (var i = 0; i < collectionColors.length; i++)
        MenuAction(
          collectionColors[i].$1,
          icon: i == col.color ? Icons.check_circle : Icons.circle,
          iconColor: collectionInk(i, b),
          onTap: () {
            setState(() => col.color = i);
            _saveCollections();
          },
        ),
    ]);
  }

  /// Removes [id]'s group from the bar; its tabs stay open on their own.
  void _ungroup(String id) {
    setState(() {
      _groupOf.removeWhere((_, g) => g == id);
      _collapsed.remove(id);
    });
    _persist();
  }

  Future<void> _deleteCollection(RepoCollection col) async {
    final ok = await confirm(
      context,
      'Delete collection',
      'Delete "${col.name}"? Its repositories stay on disk, and any open tabs stay open.',
      action: 'Delete',
      danger: true,
    );
    if (!ok || !mounted) return;
    _ungroup(col.id);
    setState(() => _collections.remove(col));
    _saveCollections();
  }

  /// Collections for the + menu and the tab line's right-click menu.
  List<MenuAction> _collectionsMenu() {
    final b = Theme.of(context).brightness;
    final loose = [
      for (final t in _tabs)
        if (_groupOfTab(t) == null) t,
    ];
    return [
      for (final col in _collections)
        MenuAction(
          col.name,
          icon: Icons.folder_copy_outlined,
          iconColor: collectionInk(col.color, b),
          detail: _count(col.paths.length),
          onTap: () => _openCollection(col),
        ),
      MenuAction('New collection from open tabs…', icon: Icons.create_new_folder_outlined, onTap: loose.isEmpty ? null : () => _newCollection(loose)),
    ];
  }

  static String _count(int n) => n == 1 ? '1 repository' : '$n repositories';

  /// Right-click menu of a group's chip.
  List<MenuAction> _groupMenu(RepoCollection col, Offset at) {
    final collapsed = _collapsed.contains(col.id);
    final active = _active >= 0 ? _tabs[_active] : null;
    final closed = col.paths.where((path) => !_tabs.any((t) => t.repo.path == path)).length;
    return [
      MenuAction(collapsed ? 'Show tabs' : 'Hide tabs', icon: collapsed ? Icons.unfold_more : Icons.unfold_less, onTap: () => _toggleGroup(col.id)),
      if (closed > 0)
        MenuAction('Reopen ${closed == 1 ? 'closed repository' : '$closed closed repositories'}', icon: Icons.tab_outlined, onTap: () => _openCollection(col)),
      if (active != null && _groupOfTab(active) != col)
        MenuAction(
          _groupOfTab(active) == null ? 'Add ${active.repo.name}' : 'Move ${active.repo.name} here',
          icon: Icons.add,
          onTap: () => _addToCollection(active, col),
        ),
      const MenuAction.divider(),
      MenuAction('Rename…', icon: Icons.edit_outlined, onTap: () => _renameCollection(col)),
      MenuAction('Change color…', icon: Icons.palette_outlined, onTap: () => _pickColor(col, at)),
      const MenuAction.divider(),
      MenuAction('Close group', icon: Icons.close, onTap: () => _closeTabs(_tabsIn(col.id))),
      MenuAction('Ungroup tabs', icon: Icons.layers_clear_outlined, onTap: () => _ungroup(col.id)),
      MenuAction('Delete collection…', icon: Icons.delete_outline, danger: true, onTap: () => _deleteCollection(col)),
    ];
  }

  /// Collection entries of a repo tab's right-click menu.
  List<MenuAction> _tabCollectionMenu(RepoController t, Offset at) {
    final col = _groupOfTab(t);
    return [
      MenuAction(col == null ? 'Add to collection…' : 'Move to another collection…', icon: Icons.folder_copy_outlined, onTap: () => _pickCollectionFor(t, at)),
      if (col != null) MenuAction('Remove from ${col.name}', icon: Icons.remove_circle_outline, onTap: () => _removeFromCollection(t)),
    ];
  }

  void _pickCollectionFor(RepoController t, Offset at) {
    final b = Theme.of(context).brightness;
    final others = _collections.where((c) => c != _groupOfTab(t)).toList();
    showActionMenu(context, at, [
      for (final col in others)
        MenuAction(
          col.name,
          icon: Icons.folder_copy_outlined,
          iconColor: collectionInk(col.color, b),
          detail: _count(col.paths.length),
          onTap: () => _addToCollection(t, col),
        ),
      if (others.isNotEmpty) const MenuAction.divider(),
      MenuAction('New collection…', icon: Icons.add, onTap: () => _newCollection([t])),
    ]);
  }

  /// Opens a tab for each dropped folder; a dropped file opens the repo it lives in.
  Future<void> _openDropped(DropDoneDetails d) async {
    setState(() => _dragging = false);
    for (final f in d.files) {
      await _open(FileSystemEntity.isDirectorySync(f.path) ? f.path : p.dirname(f.path));
    }
  }

  Future<void> _editSettings() async {
    final rows = await showSettingsDialog(
      context,
      sidebarMaxRows: _sidebarMaxRows,
      prefs: widget.prefs,
      repo: _active >= 0 ? _tabs[_active] : null,
    );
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
    // A tab that was restored or opened with a collection loads the first time it is shown.
    if (_active >= 0 && !_tabs[_active].started) {
      final t = _tabs[_active];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_tabs.contains(t)) t.init();
      });
    }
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
          onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, [
            ..._recentMenu(),
            const MenuAction.divider(),
            ..._collectionsMenu(),
            const MenuAction.divider(),
            ..._newRepoMenu(),
          ]),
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
                      for (final (g, tabs) in _runs())
                        if (g == null) _tab(tabs.single, _tabs[tabs.single].repo.name, Icons.folder_outlined) else _group(_collection(g)!, tabs),
                      Builder(
                        builder: (context) => IconButton(
                          tooltip: 'Open, create or clone a repository, or open a collection or a recent repository',
                          icon: const Icon(Icons.add, size: 18),
                          onPressed: () {
                            // Drop the menu down from the button's bottom-left corner.
                            final box = context.findRenderObject() as RenderBox;
                            showActionMenu(context, box.localToGlobal(Offset(0, box.size.height)), [
                              ..._newRepoMenu(),
                              const MenuAction.divider(),
                              ..._collectionsMenu(),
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
          // Blank until last session's tabs are back, so the start page doesn't flash up first.
          child: _restoring
              ? const SizedBox.shrink()
              : _active < 0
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
                  collections: _collections,
                  onOpenCollection: _openCollection,
                  onDeleteCollection: _deleteCollection,
                )
              : IndexedStack(
                  index: _active,
                  children: [for (final t in _tabs) RepoPage(key: ObjectKey(t), c: t, sidebarMaxRows: _sidebarMaxRows)],
                ),
        ),
      ],
    );
  }

  /// A collection's chip followed by its tabs, which a colored line underlines. Clicking the chip
  /// hides or shows the tabs; middle-click closes the group; dropping a tab on it adds the tab.
  Widget _group(RepoCollection col, List<int> tabs) {
    final b = Theme.of(context).brightness;
    final ink = collectionInk(col.color, b);
    final collapsed = _collapsed.contains(col.id);
    return Row(
      key: ValueKey('group:${col.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 5, left: 4, right: 2),
          child: Center(
            child: GestureDetector(
              onTertiaryTapUp: (_) => _closeTabs(_tabsIn(col.id)),
              onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, _groupMenu(col, d.globalPosition)),
              child: DragTarget<RepoController>(
                // A tab already in this group has nowhere to go.
                onWillAcceptWithDetails: (d) => _groupOfTab(d.data) != col,
                onAcceptWithDetails: (d) => _dropOnCollection(d.data, col),
                builder: (context, hovering, _) => Tooltip(
                  message: '${collapsed ? 'Show' : 'Hide'} the tabs of ${col.name}',
                  waitDuration: const Duration(milliseconds: 600),
                  child: Material(
                    // Lights up while a tab is dragged over it.
                    color: hovering.isEmpty ? collectionFill(col.color, b) : ink.withValues(alpha: 0.32),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: hovering.isEmpty ? BorderSide.none : BorderSide(color: ink, width: 1.5),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _toggleGroup(col.id),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 9, right: 5, top: 3, bottom: 3),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.folder_copy_outlined, size: 15, color: ink),
                            const SizedBox(width: 6),
                            Text(
                              col.name,
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ink),
                            ),
                            const SizedBox(width: 6),
                            Text('${tabs.length}', style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
                            Icon(collapsed ? Icons.chevron_right : Icons.chevron_left, size: 16, color: ink),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!collapsed)
          DecoratedBox(
            // Drawn over the tabs, so it runs unbroken under the selected one too.
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: ink, width: 2)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final i in tabs) _tab(i, _tabs[i].repo.name, Icons.folder_outlined)]),
          ),
        const SizedBox(width: 6),
      ],
    );
  }

  /// A tab dropped on a collection's chip joins that collection (moving out of its old one).
  void _dropOnCollection(RepoController t, RepoCollection col) {
    final moved = _groupOfTab(t) != null;
    _addToCollection(t, col);
    _toast('${moved ? 'Moved' : 'Added'} ${t.repo.name} to ${col.name}');
  }

  /// What follows the pointer while a tab is dragged.
  Widget _dragFeedback(String label, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 6,
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: scheme.primary),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _tab(int i, String label, IconData icon) {
    final tab = _tabFace(i, label, icon);
    if (i < 0) return tab;
    // Repo tabs can be dragged onto a collection's chip.
    return Draggable<RepoController>(
      data: _tabs[i],
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _dragFeedback(label, icon),
      childWhenDragging: Opacity(opacity: 0.4, child: tab),
      child: tab,
    );
  }

  Widget _tabFace(int i, String label, IconData icon) {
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
                ..._tabCollectionMenu(_tabs[i], d.globalPosition),
                const MenuAction.divider(),
                ..._recentMenu(),
              ]),
        child: Stack(
          children: [
            Material(
              color: active ? scheme.surface : Colors.transparent,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
              child: InkWell(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                onTap: () {
                  setState(() => _show(i));
                  if (i >= 0) {
                    if (_tabs[i].started) _tabs[i].refresh();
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
            // The selected tab gets an accent bar along its top, so it stands out in a group too.
            if (active)
              Positioned(
                top: 0,
                left: 6,
                right: 6,
                height: 3,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
              ),
          ],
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
  final List<RepoCollection> collections;
  final void Function(RepoCollection) onOpenCollection;
  final void Function(RepoCollection) onDeleteCollection;
  const _StartPage({
    required this.recent,
    required this.onOpen,
    required this.onPick,
    required this.onClone,
    required this.onCreate,
    required this.onForget,
    required this.collections,
    required this.onOpenCollection,
    required this.onDeleteCollection,
  });

  Widget _heading(ColorScheme scheme, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
    ),
  );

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
            if (collections.isNotEmpty) ...[
              _heading(scheme, 'COLLECTIONS'),
              Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                color: scheme.surfaceContainerLow,
                child: Column(
                  children: [
                    for (final col in collections)
                      ListTile(
                        dense: true,
                        leading: Icon(Icons.folder_copy_outlined, color: collectionInk(col.color, Theme.of(context).brightness)),
                        title: Text(col.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(col.paths.isEmpty ? 'Empty' : col.paths.map(p.basename).join(', '), overflow: TextOverflow.ellipsis),
                        onTap: () => onOpenCollection(col),
                        trailing: IconButton(tooltip: 'Delete collection', icon: const Icon(Icons.close, size: 16), onPressed: () => onDeleteCollection(col)),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],
            if (recent.isNotEmpty) ...[
              _heading(scheme, 'RECENT'),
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
