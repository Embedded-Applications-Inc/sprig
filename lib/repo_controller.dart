import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'diff_settings.dart';
import 'files/file_browser.dart';
import 'git/credentials.dart';
import 'git/models.dart';
import 'git/repository.dart';
import 'graph/lanes.dart';
import 'release/config.dart';
import 'secrets.dart';
import 'syntax.dart';
import 'tickets/config.dart';
import 'tickets/filter.dart';
import 'tickets/github.dart';
import 'tickets/jira.dart';
import 'tickets/local_store.dart';
import 'tickets/models.dart';
import 'tickets/store.dart';

/// Pseudo hash used for the "uncommitted changes" row at the top of the log.
const workTreeId = '__worktree__';

enum LogScope { current, all, chosen }

/// What a repository's page shows: its log, its tickets, or its files.
enum RepoMode { git, tickets, files }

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
  RepoController(this.repo) : ticketStore = LocalTicketStore(repo.path);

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

  // Tickets
  /// How diffs are shown; the app gives every tab the same one.
  DiffSettings diffSettings = DiffSettings();

  /// The sign-ins for trackers such as Jira on this computer; null means there are none.
  TicketAccounts? accounts;

  /// The other repositories Sprig knows (open tabs and recent ones), whose tracker settings can be copied.
  List<String> Function()? otherRepos;

  /// Which tracker the repository uses, from `.tickets.json`; local files without one.
  TicketsConfig ticketsConfig = const TicketsConfig();
  TicketStore ticketStore;

  /// GitHub's API; tests point it at their own server.
  String gitHubApi = GitHubClient.defaultApi;
  List<Ticket> tickets = [];

  /// Tickets by id. Where two share an id (see [duplicateTicketIds]) this has the first.
  Map<String, Ticket> ticketsById = {};

  /// Ids that more than one local ticket has, which a merge of two branches can leave behind.
  Set<String> duplicateTicketIds = {};

  RepoMode mode = RepoMode.git;

  /// The files for [RepoMode.files]. They are listed only while they are shown.
  late final browser = FileBrowser(repo);

  /// What the Tickets view lists. Read it through [TicketFilter.validFor]: its sprint may be gone.
  TicketFilter ticketFilter = const TicketFilter();

  /// The selected ticket's [Ticket.key].
  String? selectedTicketKey;

  /// True while a tracker's tickets are being fetched.
  bool ticketsLoading = false;

  /// Why the tracker's tickets couldn't be fetched, and whether the tracker settings are where to
  /// put it right (a sign-in that is missing or refused, a project that isn't there).
  String? ticketsError;
  bool ticketsNeedSettings = false;
  DateTime? _ticketsLoadedAt;
  int _ticketsToken = 0;

  /// `git config user.name`: the default assignee and the author of comments.
  String userName = '';
  bool _userNameLoaded = false;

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

  /// The colors of the code in [diff], null when its language isn't known. The view starts it.
  SyntaxColorer? syntax;

  void _setDiff(FileDiff d, [SyntaxColorer? colorer]) {
    diff = d;
    // The view stops listening to the old one when it is rebuilt.
    syntax?.dispose();
    syntax = colorer;
  }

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
    _diffToken++;
    syntax?.dispose();
    browser.dispose();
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
        if (mode == RepoMode.files) browser.load(),
      ]);
      state = results[0] as RepoState;
      refs = results[1] as List<GitRef>;
      stashes = results[2] as List<StashEntry>;
      workingChanges = results[3] as List<FileChange>;
      var log = results[4] as List<Commit>;
      remotes = results[5] as List<String>;
      hasRelease = ReleaseConfig.existsIn(repo.path);
      await _loadTickets();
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
    mode = RepoMode.git;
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
      _setDiff(FileDiff.empty);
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
      _setDiff(FileDiff.empty);
      diffLoading = false;
      _notify();
      return;
    }
    diffLoading = true;
    _notify();
    try {
      final Future<FileDiff> Function(int context) load;
      if (comparing) {
        final (from, to) = compareRange;
        load = (n) => repo.diffFile(from, to, f, context: n);
      } else if (selectedId == workTreeId) {
        load = (n) => repo.workingFileDiff(f, context: n);
      } else {
        final commit = selectedCommit!;
        load = (n) => repo.commitFileDiff(commit, f, context: n);
      }
      final whole = wholeFile;
      final d = await load(whole ? 100000 : 3);
      if (token != _diffToken) return;
      final language = d.isBinary ? null : syntaxLanguageOf(f.path);
      _setDiff(d, language == null ? null : SyntaxColorer(language, () async => whole ? d : await load(SyntaxColorer.context)));
    } on GitException catch (e) {
      if (token != _diffToken) return;
      _setDiff(FileDiff([DiffLine(DiffLineKind.meta, e.message)]));
    } finally {
      if (token == _diffToken) {
        diffLoading = false;
        _notify();
      }
    }
  }

  /// Whether the diff fills the page in place of the log.
  bool diffFull = false;

  void setDiffFull(bool v) {
    if (v == diffFull) return;
    diffFull = v;
    _notify();
  }

  /// The place of the selected file among the changed [files], or -1.
  int get selectedFileIndex => files.indexWhere((f) => f.path == selectedFile?.path);

  /// Whether there is a changed file [by] places after the selected one (before it if negative).
  bool canStepFile(int by) {
    final i = selectedFileIndex;
    return i >= 0 && i + by >= 0 && i + by < files.length;
  }

  void stepFile(int by) {
    if (canStepFile(by)) selectFile(files[selectedFileIndex + by]);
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
    mode = RepoMode.git;
    select(hash);
    reveal.value = null;
    reveal.value = hash;
    return true;
  }

  // ---------------------------------------------------------------- tickets

  Ticket? get selectedTicket => tickets.where((t) => t.key == selectedTicketKey).firstOrNull;

  int get openTicketCount => tickets.where((t) => t.isOpen).length;

  /// The name tickets assigned to the user carry: from git for local tickets, from the tracker otherwise.
  String get ticketUser => ticketStore.isLocal ? userName : ticketStore.userName;

  /// Uncommitted changes to local ticket files.
  List<FileChange> get ticketChanges => ticketStore.isLocal ? workingChanges.where((f) => LocalTicketStore.holds(f.path)).toList() : const [];

  /// Picks the store `.tickets.json` asks for, starting over when the file changed.
  void _configureTicketStore() {
    final cfg = TicketsConfig.read(repo.path);
    if (cfg.signature == ticketsConfig.signature) return;
    ticketsConfig = cfg;
    _ticketsToken++;
    tickets = [];
    ticketsById = {};
    duplicateTicketIds = {};
    selectedTicketKey = null;
    ticketsLoading = false;
    ticketsError = null;
    ticketsNeedSettings = false;
    _ticketsLoadedAt = null;
    if (cfg.isJira && cfg.site.isNotEmpty && cfg.project.isNotEmpty) {
      ticketStore = JiraTicketStore(
        JiraClient(cfg.site, () async {
          final a = await accounts?.jira(cfg.site);
          return a == null ? null : JiraCredentials(a.email, a.token);
        }),
        cfg.project,
        jql: cfg.jql,
      );
      return;
    }
    if (cfg.isGitHub && cfg.repo.isNotEmpty) {
      ticketStore = GitHubTicketStore(gitHubClient(cfg.repo), cfg.repo);
      return;
    }
    ticketStore = LocalTicketStore(repo.path);
    if (cfg.isGitHub) {
      ticketsError = '${TicketsConfig.fileName} names GitHub but not the repository, as "repo": "owner/name".';
      ticketsNeedSettings = true;
    } else if (cfg.isJira) {
      ticketsError = '${TicketsConfig.fileName} names Jira but not the site and project.';
      ticketsNeedSettings = true;
    } else if (cfg.provider != TicketsConfig.local) {
      ticketsError = 'This version of Sprig doesn\'t know the "${cfg.provider}" tracker in ${TicketsConfig.fileName}. Showing local tickets.';
    }
  }

  /// A client for [name]'s issues, signed in with the token pasted into Sprig
  /// if there is one, else with the sign-in git uses to push there.
  GitHubClient gitHubClient(String name) => GitHubClient(() async {
    final own = await accounts?.gitHubToken();
    if (own != null) return GitHubSignIn(own);
    final git = await GitCredentials(repo.path).find(GitHubClient.host, path: '$name.git');
    return git == null ? null : GitHubSignIn(git.password, fromGit: true);
  }, api: gitHubApi);

  /// The GitHub repository this one's remotes point at, or null. For a fork
  /// that has the original as "upstream", that is where the issues are.
  Future<String?> gitHubRepoFromRemotes() async {
    final remotes = await repo.remoteList();
    int rank(String name) => switch (name) {
      'upstream' => 0,
      'origin' => 1,
      _ => 2,
    };
    final byRank = [...remotes]..sort((a, b) => rank(a.name).compareTo(rank(b.name)));
    return byRank.map((r) => parseGitHubRepo(r.url)).nonNulls.firstOrNull;
  }

  void _setTickets(List<Ticket> list) {
    tickets = list;
    ticketsById = {};
    for (final t in tickets) {
      ticketsById.putIfAbsent(t.id, () => t);
    }
    duplicateTicketIds = ticketStore.isLocal ? LocalTicketStore.duplicateIds(tickets) : {};
  }

  /// Part of [refresh]: local tickets are read every time, a tracker's only
  /// now and then and without holding up the log.
  Future<void> _loadTickets() async {
    if (!_userNameLoaded) {
      _userNameLoaded = true;
      userName = (await repo.run(['config', 'user.name'], allowFail: true)).trim();
    }
    _configureTicketStore();
    final store = ticketStore;
    if (store is LocalTicketStore) {
      store.userName = userName;
      try {
        _setTickets(await store.load());
      } on FileSystemException catch (e) {
        onMessage?.call('Could not read the tickets: ${e.message}', isError: true);
      }
    } else if (_ticketsLoadedAt == null || DateTime.now().difference(_ticketsLoadedAt!) > const Duration(minutes: 5)) {
      unawaited(reloadTickets());
    }
  }

  /// Fetches the tracker's tickets again (for local tickets, a [refresh] does that).
  Future<void> reloadTickets() async {
    final store = ticketStore;
    if (store.isLocal) return refresh();
    final token = ++_ticketsToken;
    ticketsLoading = true;
    _notify();
    try {
      final list = await store.load();
      if (token != _ticketsToken) return;
      // Keep the descriptions and comments already fetched; the selected one is fetched again below.
      final had = {
        for (final t in tickets)
          if (t.detailed) t.id: t,
      };
      _setTickets([for (final t in list) had[t.id] == null || t.detailed ? t : t.withDetailsFrom(had[t.id]!)]);
      ticketsError = null;
      ticketsNeedSettings = false;
      final selected = selectedTicket;
      if (selected != null && mode == RepoMode.tickets) unawaited(_fetchDetails(selected));
    } on TicketStoreException catch (e) {
      if (token != _ticketsToken) return;
      ticketsError = e.message;
      ticketsNeedSettings = e.needsSettings;
    } finally {
      if (token == _ticketsToken) {
        // Also after a failure, so a tracker that is down isn't asked again on every refresh.
        _ticketsLoadedAt = DateTime.now();
        ticketsLoading = false;
        _notify();
      }
    }
  }

  /// [refresh] that also asks a tracker again, however recently it was asked.
  Future<void> refreshTickets() async {
    await refresh();
    if (!ticketStore.isLocal && !ticketsLoading) await reloadTickets();
  }

  void setTicketFilter(TicketFilter f) {
    ticketFilter = f;
    _notify();
  }

  /// The tickets the list shows, in its order.
  List<Ticket> get shownTickets => ticketFilter.validFor(TicketFilter.sprintsOf(tickets)).apply(tickets, me: ticketUser);

  /// Saves [config] as the repository's `.tickets.json` and switches to it.
  Future<void> setTicketsConfig(TicketsConfig config) async {
    try {
      await config.write(repo.path);
    } on FileSystemException catch (e) {
      onMessage?.call('Could not write ${TicketsConfig.fileName}: ${e.osError?.message ?? e.message}', isError: true);
    }
    final store = ticketStore;
    if (store is GitHubTicketStore) store.forgetSignIn();
    await refresh();
    // The same tracker with a new sign-in: ask it again.
    if (!ticketStore.isLocal && !ticketsLoading) await reloadTickets();
  }

  /// Puts [t] in the list in place of the ticket with its key, or first if it is new.
  void _putTicket(Ticket t) {
    final list = [...tickets];
    final i = list.indexWhere((x) => x.key == t.key);
    if (i < 0) {
      list.insert(0, t);
    } else {
      list[i] = t;
    }
    _setTickets(list);
  }

  /// Fetches a tracker ticket's description and comments.
  Future<void> _fetchDetails(Ticket t) async {
    final store = ticketStore;
    if (store.isLocal) return;
    try {
      final full = await store.fetch(t);
      if (store != ticketStore || _disposed) return;
      _putTicket(full);
      _notify();
    } on TicketStoreException catch (e) {
      onMessage?.call(e.message, isError: true);
    }
  }

  void setMode(RepoMode m) {
    mode = m;
    _notify();
    if (m == RepoMode.files) unawaited(browser.load());
    if (m != RepoMode.tickets || ticketStore.isLocal) return;
    final selected = selectedTicket;
    if (!ticketsLoading && (_ticketsLoadedAt == null || DateTime.now().difference(_ticketsLoadedAt!) > const Duration(minutes: 1))) {
      unawaited(reloadTickets());
    } else if (selected != null) {
      unawaited(_fetchDetails(selected));
    }
  }

  void selectTicket(Ticket? t) {
    selectedTicketKey = t?.key;
    _notify();
    if (t != null) unawaited(_fetchDetails(t));
  }

  /// Shows ticket [id] in the tickets view.
  void openTicket(String id) {
    final t = ticketsById[id];
    if (t == null) return;
    mode = RepoMode.tickets;
    selectTicket(t);
  }

  /// The known tickets whose ids appear in [text] (a commit message or branch name), in order.
  List<Ticket> ticketsIn(String text) {
    if (tickets.isEmpty) return const [];
    final out = <Ticket>[];
    for (final m in ticketStore.idPattern.allMatches(text)) {
      final t = ticketsById[ticketStore.normalizeId(m[0]!)];
      if (t != null && !out.contains(t)) out.add(t);
    }
    return out;
  }

  /// Runs [fn] against the ticket store and reports an error; null if it failed.
  Future<T?> _ticketCall<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on FileSystemException catch (e) {
      onMessage?.call('Could not write the ticket: ${e.osError?.message ?? e.message}', isError: true);
    } on TicketStoreException catch (e) {
      onMessage?.call(e.message, isError: true);
      if (e.needsSettings) {
        ticketsError = e.message;
        ticketsNeedSettings = true;
        _notify();
      }
    }
    return null;
  }

  /// Runs a change to a ticket. Local ticket files are then read again along
  /// with the working tree status; a tracker's reply (the ticket as it now is)
  /// replaces the one in the list. Returns null if it failed.
  Future<T?> _ticketOp<T>(Future<T> Function() fn) async {
    final store = ticketStore;
    final result = await _ticketCall(fn);
    if (store != ticketStore) return result;
    if (store.isLocal) {
      await _loadTickets();
      _notify();
      // The ticket files are working tree changes like any other.
      await refresh();
    } else {
      if (result is Ticket) _putTicket(result);
      _notify();
    }
    return result;
  }

  /// The highest ticket number any branch or stash in this clone has used,
  /// deleted tickets included, so that a new local ticket doesn't reuse one.
  Future<int> _highestTicketNumber() async {
    final out = await repo.run(['log', '--all', '--diff-filter=A', '--name-only', '--format=', '--', LocalTicketStore.folder], allowFail: true);
    return LocalTicketStore.highestNumber(const LineSplitter().convert(out));
  }

  /// The types a new ticket can have, or null if the tracker couldn't say.
  Future<List<String>?> ticketTypes() => _ticketCall(ticketStore.types);

  Future<Ticket?> createTicket(Ticket draft) async {
    final above = ticketStore.isLocal ? await _highestTicketNumber() : 0;
    final t = await _ticketOp(() => ticketStore.create(draft, above: above));
    if (t != null) {
      selectedTicketKey = t.key;
      _notify();
    }
    return t;
  }

  /// Saves an edited ticket; [previous] is the ticket before the edit.
  Future<bool> saveTicket(Ticket t, {Ticket? previous}) async => await _ticketOp(() => ticketStore.save(t, previous: previous)) != null;

  Future<bool> addTicketComment(Ticket t, String text) async => await _ticketOp(() => ticketStore.addComment(t, text, author: ticketUser)) != null;

  /// The statuses [t] can move to; empty if the tracker couldn't say.
  Future<List<TicketTransition>> ticketTransitions(Ticket t) async => await _ticketCall(() => ticketStore.transitions(t)) ?? const [];

  Future<bool> transitionTicket(Ticket t, TicketTransition to) async => await _ticketOp(() => ticketStore.transition(t, to)) != null;

  /// A ticket with its description and comments, fetched if the list has it without. Null if that failed.
  Future<Ticket?> ticketWithDetails(Ticket t) async => t.detailed ? t : await _ticketOp(() => ticketStore.fetch(t));

  Future<void> deleteTicket(Ticket t) async {
    await _ticketOp(() async {
      await ticketStore.delete(t);
      return true;
    });
  }

  /// Gives local ticket [t] the next free id, to settle two tickets that share one.
  Future<Ticket?> renumberTicket(Ticket t) async {
    final store = ticketStore;
    if (store is! LocalTicketStore) return null;
    final above = await _highestTicketNumber();
    final moved = await _ticketOp(() => store.renumber(t, above: above));
    if (moved != null) {
      selectedTicketKey = moved.key;
      _notify();
    }
    return moved;
  }

  /// Commits on any branch whose message mentions [t], newest first. Commits
  /// that only change ticket files ("tickets: add T-1, T-2") are housekeeping and left out.
  Future<List<Commit>> commitsFor(Ticket t) async {
    final found = await repo.log(revs: const ['--all'], grep: t.id, limit: 200, exclude: const [LocalTicketStore.folder]);
    return [
      for (final c in found)
        if (ticketStore.idPattern.allMatches(c.fullMessage).any((m) => ticketStore.normalizeId(m[0]!) == t.id)) c,
    ];
  }

  /// Local and remote branches named after [t], e.g. `feature/T-12-fix`.
  List<GitRef> branchesFor(Ticket t) => [
    for (final r in refs)
      if ((r.kind == RefKind.localBranch || r.kind == RefKind.remoteBranch) &&
          ticketStore.idPattern.allMatches(r.name).any((m) => ticketStore.normalizeId(m[0]!) == t.id))
        r,
  ];
}
