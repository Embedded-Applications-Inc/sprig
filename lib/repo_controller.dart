import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'git/models.dart';
import 'git/repository.dart';
import 'graph/lanes.dart';

/// Pseudo hash used for the "uncommitted changes" row at the top of the log.
const workTreeId = '__worktree__';

enum LogScope { current, all, chosen }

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

  bool get showWorkTree => workingChanges.isNotEmpty && filter.isEmpty;

  /// Rows the commit list should show, in order. `null` commit = working tree row.
  List<({Commit? commit, GraphRow? row})> get visible {
    if (filter.isEmpty) {
      final out = <({Commit? commit, GraphRow? row})>[];
      final offset = showWorkTree ? 1 : 0;
      if (showWorkTree) out.add((commit: null, row: rows.isNotEmpty ? rows[0] : null));
      for (var i = 0; i < commits.length; i++) {
        out.add((commit: commits[i], row: i + offset < rows.length ? rows[i + offset] : null));
      }
      return out;
    }
    final f = filter.toLowerCase();
    return [
      for (final c in commits)
        if (c.subject.toLowerCase().contains(f) ||
            c.body.toLowerCase().contains(f) ||
            c.authorName.toLowerCase().contains(f) ||
            c.authorEmail.toLowerCase().contains(f) ||
            c.hash.startsWith(f) ||
            (refsByHash[c.hash]?.any((r) => r.name.toLowerCase().contains(f)) ?? false))
          (commit: c, row: null),
    ];
  }

  GitRef? get currentBranchRef => refs.where((r) => r.isCurrent).firstOrNull;

  Future<void> init() async {
    await refresh(selectHead: true);
    _startWatching();
  }

  Future<void> _startWatching() async {
    try {
      final gitDir = (await repo.run(['rev-parse', '--absolute-git-dir'])).trim();
      _watch = Directory(gitDir).watch().listen((e) {
        final name = e.path.split(Platform.pathSeparator).last;
        if (name.endsWith('.lock')) return;
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 600), () {
          if (busy == null && !loading) refresh();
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
        repo.log(revs: _revs(), limit: limit + 1, firstParent: firstParent, noMerges: noMerges, simplifyByDecoration: compressed),
        repo.remotes(),
      ]);
      state = results[0] as RepoState;
      refs = results[1] as List<GitRef>;
      stashes = results[2] as List<StashEntry>;
      workingChanges = results[3] as List<FileChange>;
      var log = results[4] as List<Commit>;
      remotes = results[5] as List<String>;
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
        if (workingChanges.isNotEmpty && state.headHash.isNotEmpty)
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
        else if (workingChanges.isNotEmpty)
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
      final stillThere = selectedId != null && ((selectedId == workTreeId && workingChanges.isNotEmpty) || commits.any((c) => c.hash == selectedId));
      if (selectHead || !stillThere) {
        if (workingChanges.isNotEmpty) {
          await select(workTreeId);
        } else if (state.headHash.isNotEmpty) {
          await select(state.headHash);
        } else if (commits.isNotEmpty) {
          await select(commits.first.hash);
        } else {
          await select(null);
        }
      } else {
        await select(selectedId, keepFile: true);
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
  bool get showGraph => filter.isEmpty && !noMerges;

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
    _notify();
  }

  void loadMore() {
    limit += 2000;
    refresh();
  }

  Future<void> select(String? id, {bool keepFile = false}) async {
    final token = ++_selToken;
    final prevFile = selectedFile;
    selectedId = id;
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
      final d = selectedId == workTreeId ? await repo.workingFileDiff(f, context: ctx) : await repo.commitFileDiff(selectedCommit!, f, context: ctx);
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
    select(hash);
    reveal.value = null;
    reveal.value = hash;
    return true;
  }
}
