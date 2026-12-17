import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'git/models.dart';
import 'git/repository.dart';
import 'graph/lanes.dart';
import 'release/config.dart';

/// Pseudo hash used for the "uncommitted changes" row at the top of the log.
const workTreeId = '__worktree__';

enum LogScope { current, all, chosen }

enum SearchField {
  message('Message'),
  author('Author'),
  hash('Hash'),
  refs('Branches & tags'),
  paths('Changed paths');

  final String label;
  const SearchField(this.label);
}

class RepoController extends ChangeNotifier {
  final GitRepository repo;
  RepoController(this.repo);

  void Function(String message, {bool isError})? onMessage;

  // Repository data
  RepoState state = const RepoState(headHash: '');
  List<Commit> commits = [];
  List<GraphRow> rows = [];
  List<GitRef> refs = [];
  Map<String, List<GitRef>> refsByHash = {};
  List<StashEntry> stashes = [];
  List<String> remotes = [];
  List<FileChange> workingChanges = [];

  /// True when the repo has release settings (`.release.json`), which shows the Release button.
  bool hasRelease = false;

  /// Commits since the last release tag, merges left out; null without settings or a tag.
  int? unreleased;

  // View options (like TortoiseGit's log "View" / "Walk behavior" menus)
  LogScope scope = LogScope.all;
  Set<String> chosenRefs = {}; // full ref names for LogScope.chosen
  bool includeRemotes = true;
  bool includeTags = true;
  bool firstParent = false;
  bool noMerges = false;
  bool compressed = false; // --simplify-by-decoration
  bool showRemoteLabels = true;
  bool showTagLabels = true;
  void Function()? onViewChanged;
  int limit = 2000;
  String filter = '';

  // Search options
  Set<SearchField> searchFields = {...SearchField.values};
  bool searchRegex = false;
  bool searchCase = false;
  DateTime? dateFrom;
  DateTime? dateTo; // inclusive (whole day)
  Set<String> pathHits = {}; // commits touching a path matching [filter]
  bool pathSearching = false;
  String? filterError;
  Timer? _pathSearch;

  // File history ("Show log" of one path)
  String? pathFilter;
  bool followRenames = false;

  // Comparing the selection with a second commit (or the working tree)
  String? compareId;
  bool loading = false;
  bool hasMore = false;
  String? busy; // label of a running operation

  // Selection
  String? selectedId;
  List<FileChange> files = [];
  bool filesLoading = false;
  FileChange? selectedFile;
  FileDiff diff = FileDiff.empty;
  bool diffLoading = false;
  bool wholeFile = false;

  int _selToken = 0;
  int _diffToken = 0;
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _debounce;
  bool _disposed = false;

  Commit? get selectedCommit => selectedId == null || selectedId == workTreeId ? null : commits.where((c) => c.hash == selectedId).firstOrNull;

  bool get hasClientFilter => filter.isNotEmpty || dateFrom != null || dateTo != null;

  bool get showWorkTree => workingChanges.isNotEmpty && !hasClientFilter && pathFilter == null;

  bool get searchOptionsChanged =>
      searchFields.length != SearchField.values.length || searchRegex || searchCase || dateFrom != null || dateTo != null;

  bool get comparing => compareId != null && selectedId != null;

  /// (older, newer) revisions being compared; newer == null means the working tree.
  (String, String?) get compareRange {
    final a = selectedId!, b = compareId!;
    if (a == workTreeId) return (b, null);
    if (b == workTreeId) return (a, null);
    final ia = commits.indexWhere((c) => c.hash == a), ib = commits.indexWhere((c) => c.hash == b);
    return ia > ib ? (a, b) : (b, a); // later in the list = older
  }

  bool Function(String)? _textMatcher() {
    if (filter.isEmpty) return null;
    if (searchRegex) {
      try {
        final re = RegExp(filter, caseSensitive: searchCase);
        return re.hasMatch;
      } on FormatException {
        return (_) => false;
      }
    }
    if (searchCase) return (s) => s.contains(filter);
    final f = filter.toLowerCase();
    return (s) => s.toLowerCase().contains(f);
  }

  bool _matches(Commit c, bool Function(String)? m) {
    if (dateFrom != null && c.authorDate.isBefore(dateFrom!)) return false;
    if (dateTo != null && !c.authorDate.isBefore(dateTo!.add(const Duration(days: 1)))) return false;
    if (m == null) return true;
    final fields = searchFields;
    return (fields.contains(SearchField.message) && (m(c.subject) || m(c.body))) ||
        (fields.contains(SearchField.author) && (m(c.authorName) || m(c.authorEmail) || m(c.committerName))) ||
        (fields.contains(SearchField.hash) && c.hash.startsWith(filter.toLowerCase())) ||
        (fields.contains(SearchField.refs) && (refsByHash[c.hash]?.any((r) => m(r.name)) ?? false)) ||
        (fields.contains(SearchField.paths) && pathHits.contains(c.hash));
  }

  /// Rows the commit list should show, in order. `null` commit = working tree row.
  List<({Commit? commit, GraphRow? row})> get visible {
    if (!hasClientFilter) {
      final out = <({Commit? commit, GraphRow? row})>[];
      final offset = showWorkTree ? 1 : 0;
      if (showWorkTree) out.add((commit: null, row: rows.isNotEmpty ? rows[0] : null));
      for (var i = 0; i < commits.length; i++) {
        out.add((commit: commits[i], row: i + offset < rows.length ? rows[i + offset] : null));
      }
      return out;
    }
    final m = _textMatcher();
    return [
      for (final c in commits)
        if (_matches(c, m)) (commit: c, row: null),
    ];
  }

  GitRef? get currentBranchRef => refs.where((r) => r.isCurrent).firstOrNull;

  /// Whether [init] has run. A tab restored at startup waits until it is first shown.
  bool get started => _started;
  bool _started = false;

  /// Loads the repository and starts watching it; only the first call does anything.
  Future<void> init() async {
    if (_started) return;
    _started = true;
    await refresh(selectHead: true);
    _startWatching();
  }

  Future<void> _startWatching() async {
    try {
      final gitDir = (await repo.run(['rev-parse', '--absolute-git-dir'])).trim();
      // The tab may have been closed while it was still loading; don't leave a watcher behind.
      if (_disposed) return;
      _watch = Directory(gitDir).watch().listen((e) {
        final name = e.path.split(Platform.pathSeparator).last;
        if (name.endsWith('.lock')) return;
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 600), () {
          if (!_disposed && busy == null && !loading) refresh();
        });
      });
    } catch (_) {
      // Watching is best effort.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _watch?.cancel();
    _debounce?.cancel();
    _pathSearch?.cancel();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> refresh({bool selectHead = false}) async {
    if (loading) return;
    loading = true;
    _notify();
    try {
      final results = await Future.wait([
        repo.state(),
        repo.refs(),
        repo.stashes(),
        repo.status(),
        repo.log(
          revs: _revs(),
          limit: limit + 1,
          firstParent: firstParent,
          noMerges: noMerges,
          simplifyByDecoration: compressed,
          path: pathFilter,
          follow: followRenames,
        ),
        repo.remotes(),
      ]);
      state = results[0] as RepoState;
      refs = results[1] as List<GitRef>;
      stashes = results[2] as List<StashEntry>;
      workingChanges = results[3] as List<FileChange>;
      var log = results[4] as List<Commit>;
      remotes = results[5] as List<String>;
      hasRelease = ReleaseConfig.existsIn(repo.path);
      unreleased = hasRelease ? await _unreleasedCount() : null;
      hasMore = log.length > limit;
      if (hasMore) log = log.sublist(0, limit);
      commits = log;

      refsByHash = {};
      for (final r in refs) {
        (refsByHash[r.target] ??= []).add(r);
      }
      for (final l in refsByHash.values) {
        l.sort((a, b) {
          if (a.isCurrent != b.isCurrent) return a.isCurrent ? -1 : 1;
          return a.kind.index.compareTo(b.kind.index);
        });
      }

      final graphInput = [
        if (pathFilter == null && workingChanges.isNotEmpty && state.headHash.isNotEmpty)
          Commit(
            hash: workTreeId,
            parents: [state.headHash],
            authorName: '',
            authorEmail: '',
            authorDate: DateTime.now(),
            committerName: '',
            commitDate: DateTime.now(),
            subject: '',
            body: '',
          )
        else if (pathFilter == null && workingChanges.isNotEmpty)
          Commit(
            hash: workTreeId,
            parents: const [],
            authorName: '',
            authorEmail: '',
            authorDate: DateTime.now(),
            committerName: '',
            commitDate: DateTime.now(),
            subject: '',
            body: '',
          ),
        ...commits,
      ];
      rows = computeGraph(graphInput);

      // Keep the selection if possible.
      final stillThere = selectedId != null && ((selectedId == workTreeId && showWorkTree) || commits.any((c) => c.hash == selectedId));
      if (compareId != null && compareId != workTreeId && !commits.any((c) => c.hash == compareId)) compareId = null;
      if (selectHead || !stillThere) {
        compareId = null;
        if (showWorkTree) {
          await select(workTreeId);
        } else if (state.headHash.isNotEmpty && commits.any((c) => c.hash == state.headHash)) {
          await select(state.headHash);
        } else if (commits.isNotEmpty) {
          await select(commits.first.hash);
        } else {
          await select(null);
        }
      } else {
        await select(selectedId, keepFile: true, keepCompare: true);
      }
    } on GitException catch (e) {
      onMessage?.call(e.message, isError: true);
    } finally {
      loading = false;
      _notify();
    }
  }

  bool get allBranches => scope == LogScope.all;

  /// The graph only makes sense when every listed commit's parents are walked.
  bool get showGraph => !hasClientFilter && !noMerges;

  List<String> _revs() {
    switch (scope) {
      case LogScope.current:
        return const ['HEAD'];
      case LogScope.all:
        return ['--branches', if (includeRemotes) '--remotes', if (includeTags) '--tags', 'HEAD'];
      case LogScope.chosen:
        final existing = {for (final r in refs) r.fullName};
        // Before the first refresh refs is empty; trust the saved names then.
        final revs = refs.isEmpty ? chosenRefs.toList() : chosenRefs.where(existing.contains).toList();
        return revs.isEmpty ? const ['HEAD'] : revs;
    }
  }

  /// Short description for the toolbar button.
  String get scopeLabel => switch (scope) {
    LogScope.current => state.currentBranch ?? 'HEAD',
    LogScope.all => 'All branches',
    LogScope.chosen => chosenRefs.length == 1 ? _short(chosenRefs.first) : '${chosenRefs.length} branches',
  };

  static String _short(String full) => full.replaceFirst(RegExp(r'^refs/(heads|remotes|tags)/'), '');

  void updateView(void Function() change) {
    change();
    if (scope == LogScope.chosen && chosenRefs.isEmpty) scope = LogScope.current;
    onViewChanged?.call();
    refresh();
  }

  void setAllBranches(bool v) => updateView(() => scope = v ? LogScope.all : LogScope.current);

  /// Shows only the given refs in the log (TortoiseGit's "Show log of this branch").
  void showOnly(Iterable<String> fullRefNames) => updateView(() {
    chosenRefs = fullRefNames.toSet();
    scope = LogScope.chosen;
  });

  Map<String, Object> viewToJson() => {
    'scope': scope.name,
    'chosen': chosenRefs.toList(),
    'remotes': includeRemotes,
    'tags': includeTags,
    'firstParent': firstParent,
    'noMerges': noMerges,
    'compressed': compressed,
    'remoteLabels': showRemoteLabels,
    'tagLabels': showTagLabels,
  };

  void viewFromJson(Map<String, dynamic> j) {
    scope = LogScope.values.asNameMap()[j['scope']] ?? LogScope.all;
    chosenRefs = {...(j['chosen'] as List? ?? const []).cast<String>()};
    includeRemotes = j['remotes'] as bool? ?? true;
    includeTags = j['tags'] as bool? ?? true;
    firstParent = j['firstParent'] as bool? ?? false;
    noMerges = j['noMerges'] as bool? ?? false;
    compressed = j['compressed'] as bool? ?? false;
    showRemoteLabels = j['remoteLabels'] as bool? ?? true;
    showTagLabels = j['tagLabels'] as bool? ?? true;
    if (scope == LogScope.chosen && chosenRefs.isEmpty) scope = LogScope.current;
  }

  void setFilter(String v) {
    filter = v;
    _validateRegex();
    _schedulePathSearch();
    _notify();
  }

  void updateSearch(void Function() change) {
    change();
    _validateRegex();
    _schedulePathSearch();
    _notify();
  }

  void _validateRegex() {
    filterError = null;
    if (searchRegex && filter.isNotEmpty) {
      try {
        RegExp(filter);
      } on FormatException catch (e) {
        filterError = e.message;
      }
    }
  }

  /// Changed-path search needs git; it runs shortly after typing stops.
  void _schedulePathSearch() {
    _pathSearch?.cancel();
    pathHits = {};
    if (filter.isEmpty || !searchFields.contains(SearchField.paths)) {
      pathSearching = false;
      return;
    }
    pathSearching = true;
    final query = filter;
    _pathSearch = Timer(const Duration(milliseconds: 350), () async {
      final hits = await repo.hashesTouchingPath(_revs(), query);
      if (_disposed || query != filter) return;
      pathHits = hits;
      pathSearching = false;
      _notify();
    });
  }

  /// Shows only the history of [path] (null clears it), like TortoiseGit's "Show log" on a file.
  void showHistory(String? path, {bool follow = false}) {
    pathFilter = path;
    followRenames = follow;
    compareId = null;
    refresh();
  }

  /// Compares the current selection with [id] (a commit hash or [workTreeId]). Null stops comparing.
  Future<void> setCompare(String? id) async {
    compareId = id == selectedId ? null : id;
    await select(selectedId, keepFile: true, keepCompare: true);
  }

  /// Selects [hash] and compares it against the working tree.
  Future<void> compareWithWorkTree(String hash) async {
    selectedId = hash;
    await setCompare(workTreeId);
  }

  void loadMore() {
    limit += 2000;
    refresh();
  }

  Future<void> select(String? id, {bool keepFile = false, bool keepCompare = false}) async {
    final token = ++_selToken;
    final prevFile = selectedFile;
    selectedId = id;
    if (!keepCompare) compareId = null;
    if (!keepFile) {
      files = [];
      selectedFile = null;
      diff = FileDiff.empty;
    }
    filesLoading = true;
    _notify();
    try {
      List<FileChange> f;
      if (id == null) {
        f = [];
      } else if (comparing) {
        final (from, to) = compareRange;
        f = await repo.diffFiles(from, to);
      } else if (id == workTreeId) {
        f = workingChanges;
      } else {
        final c = commits.firstWhere((c) => c.hash == id);
        f = await repo.commitFiles(c);
      }
      if (token != _selToken) return;
      files = f;
      filesLoading = false;
      FileChange? next;
      if (keepFile && prevFile != null) next = f.where((x) => x.path == prevFile.path).firstOrNull;
      final pf = pathFilter;
      if (pf != null) next ??= f.where((x) => x.path == pf || x.oldPath == pf || x.path.startsWith('$pf/')).firstOrNull;
      next ??= f.firstOrNull;
      await selectFile(next);
    } on GitException catch (e) {
      if (token != _selToken) return;
      filesLoading = false;
      onMessage?.call(e.message, isError: true);
      _notify();
    }
  }

  Future<void> selectFile(FileChange? f) async {
    final token = ++_diffToken;
    selectedFile = f;
    if (f == null) {
      diff = FileDiff.empty;
      diffLoading = false;
      _notify();
      return;
    }
    diffLoading = true;
    _notify();
    try {
      final ctx = wholeFile ? 100000 : 3;
      final FileDiff d;
      if (comparing) {
        final (from, to) = compareRange;
        d = await repo.diffFile(from, to, f, context: ctx);
      } else if (selectedId == workTreeId) {
        d = await repo.workingFileDiff(f, context: ctx);
      } else {
        d = await repo.commitFileDiff(selectedCommit!, f, context: ctx);
      }
      if (token != _diffToken) return;
      diff = d;
    } on GitException catch (e) {
      if (token != _diffToken) return;
      diff = FileDiff([DiffLine(DiffLineKind.meta, e.message)]);
    } finally {
      if (token == _diffToken) {
        diffLoading = false;
        _notify();
      }
    }
  }

  void toggleWholeFile() {
    wholeFile = !wholeFile;
    selectFile(selectedFile);
  }

  /// Runs a quick mutating git command, reporting errors and refreshing after.
  Future<int?> _unreleasedCount() async {
    final tag = (await repo.run(['describe', '--tags', '--abbrev=0', '--match', '*[0-9]*.[0-9]*.[0-9]*'], allowFail: true)).trim();
    if (tag.isEmpty || tag.contains(' ')) return null;
    return int.tryParse((await repo.run(['rev-list', '--count', '--no-merges', '$tag..HEAD'], allowFail: true)).trim());
  }

  Future<bool> runOp(String label, Future<void> Function() fn, {String? success}) async {
    busy = label;
    _notify();
    try {
      await fn();
      if (success != null) onMessage?.call(success);
      return true;
    } on GitException catch (e) {
      onMessage?.call(e.message, isError: true);
      return false;
    } catch (e) {
      onMessage?.call('$e', isError: true);
      return false;
    } finally {
      busy = null;
      await refresh();
    }
  }

  /// Asks the commit list to scroll a commit into view.
  final reveal = ValueNotifier<String?>(null);

  /// Selects [hash] and scrolls to it. Returns false if it isn't in the loaded history.
  bool jumpTo(String hash) {
    if (!commits.any((c) => c.hash == hash)) {
      onMessage?.call(
        allBranches ? 'Commit not in the loaded history — try "Load more"' : 'Commit not in the branches shown — switch the view to "All branches"',
        isError: true,
      );
      return false;
    }
    if (filter.isNotEmpty) filter = '';
    dateFrom = dateTo = null;
    select(hash);
    reveal.value = null;
    reveal.value = hash;
    return true;
  }
}
