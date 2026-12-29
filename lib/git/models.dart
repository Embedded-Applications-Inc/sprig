/// Plain data types shared by the git layer and the UI.
library;

enum RefKind { head, localBranch, remoteBranch, tag, stash }

class GitRef {
  final String name; // short name, e.g. "main", "origin/main", "v1.0"
  final String fullName; // e.g. "refs/heads/main"
  final RefKind kind;
  final String target; // commit hash the ref points to (peeled for tags)
  final bool isCurrent; // HEAD points at this local branch
  final String? upstream; // e.g. "origin/main" for local branches
  final int ahead;
  final int behind;
  final bool annotated; // a tag with a message of its own, such as release notes

  const GitRef({
    required this.name,
    required this.fullName,
    required this.kind,
    required this.target,
    this.isCurrent = false,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.annotated = false,
  });
}

/// The remote branch in [refs] that local branch [r] is in sync with: its upstream, or the branch of
/// the same name on origin, at the same commit. Null when there is none.
GitRef? syncedRemote(GitRef r, Iterable<GitRef> refs) {
  if (r.kind != RefKind.localBranch) return null;
  final name = r.upstream ?? 'origin/${r.name}';
  return refs.where((x) => x.kind == RefKind.remoteBranch && x.name == name && x.target == r.target).firstOrNull;
}

/// The line of a branch's tooltip that explains its cloud icon, or null for a ref without one.
/// Whether a push may replace commits on the remote.
enum PushForce {
  none,

  /// Only if the remote is still where it was at the last fetch (`--force-with-lease`).
  withLease,

  /// Whatever is there (`--force`).
  always,
}

/// Git knows where a remote branch is only from the last fetch, so the text says so.
String? cloudNote(GitRef r, {String? syncedWith}) {
  if (syncedWith != null) return 'In sync with $syncedWith, as of the last fetch';
  return r.kind == RefKind.remoteBranch ? 'Remote branch, as of the last fetch' : null;
}

/// Orders tag names by version, oldest first: v1.9, v1.10-rc1, v1.10. Runs of digits compare
/// as numbers and a pre-release comes before its release; other names compare as text.
int compareTagNames(String a, String b) {
  final prerelease = RegExp(r'^[-._]?(alpha|beta|rc|pre|dev)', caseSensitive: false);
  final chunk = RegExp(r'\d+|\D+');
  final x = chunk.allMatches(a).map((m) => m[0]!).toList();
  final y = chunk.allMatches(b).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = BigInt.tryParse(x[i]), n = BigInt.tryParse(y[i]);
    final d = m != null && n != null ? m.compareTo(n) : x[i].compareTo(y[i]);
    if (d != 0) return d;
  }
  if (x.length > y.length) return prerelease.hasMatch(x[y.length]) ? -1 : 1;
  if (x.length < y.length) return prerelease.hasMatch(y[x.length]) ? 1 : -1;
  return a.compareTo(b);
}

class Commit {
  final String hash;
  final List<String> parents;
  final String authorName;
  final String authorEmail;
  final DateTime authorDate;
  final String committerName;
  final DateTime commitDate;
  final String subject;
  final String body;

  const Commit({
    required this.hash,
    required this.parents,
    required this.authorName,
    required this.authorEmail,
    required this.authorDate,
    required this.committerName,
    required this.commitDate,
    required this.subject,
    required this.body,
  });

  Commit withParents(List<String> p) => Commit(
    hash: hash,
    parents: p,
    authorName: authorName,
    authorEmail: authorEmail,
    authorDate: authorDate,
    committerName: committerName,
    commitDate: commitDate,
    subject: subject,
    body: body,
  );

  String get shortHash => hash.length > 8 ? hash.substring(0, 8) : hash;
  bool get isMerge => parents.length > 1;
  String get fullMessage => body.isEmpty ? subject : '$subject\n\n$body';
}

/// Status letter as reported by git diff --name-status / status --porcelain.
enum ChangeKind { added, modified, deleted, renamed, copied, typeChanged, untracked, conflicted, unknown }

ChangeKind changeKindFromLetter(String l) {
  switch (l.isEmpty ? '' : l[0]) {
    case 'A':
      return ChangeKind.added;
    case 'M':
      return ChangeKind.modified;
    case 'D':
      return ChangeKind.deleted;
    case 'R':
      return ChangeKind.renamed;
    case 'C':
      return ChangeKind.copied;
    case 'T':
      return ChangeKind.typeChanged;
    case '?':
      return ChangeKind.untracked;
    case 'U':
      return ChangeKind.conflicted;
    default:
      return ChangeKind.unknown;
  }
}

class FileChange {
  final String path;
  final String? oldPath; // set for renames/copies
  final ChangeKind kind;
  final int? added; // null for binary
  final int? deleted;
  final bool staged; // working tree only
  final bool unstaged; // working tree only

  const FileChange({required this.path, required this.kind, this.oldPath, this.added, this.deleted, this.staged = false, this.unstaged = false});

  FileChange withStats(int? a, int? d) =>
      FileChange(path: path, oldPath: oldPath, kind: kind, added: a, deleted: d, staged: staged, unstaged: unstaged);

  String get fileName {
    final i = path.lastIndexOf('/');
    return i < 0 ? path : path.substring(i + 1);
  }

  String get directory {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }
}

enum DiffLineKind { context, added, removed, hunkHeader, meta }

class DiffLine {
  final DiffLineKind kind;
  final String text;
  final int? oldNo;
  final int? newNo;
  const DiffLine(this.kind, this.text, {this.oldNo, this.newNo});
}

class FileDiff {
  final List<DiffLine> lines;
  final bool isBinary;
  final int added;
  final int removed;
  const FileDiff(this.lines, {this.isBinary = false, this.added = 0, this.removed = 0});
  static const empty = FileDiff([]);
}

class StashEntry {
  final int index;
  final String hash;
  final String message;
  const StashEntry(this.index, this.hash, this.message);
  String get ref => 'stash@{$index}';
}

class RepoState {
  final String? currentBranch; // null when detached
  final String headHash;
  final String? operation; // "MERGING", "REBASING", ... or null
  const RepoState({this.currentBranch, required this.headHash, this.operation});
}

class BlameCommit {
  final String hash;
  final String author;
  final String authorEmail;
  final DateTime date;
  final String summary;
  final String? previous; // parent commit to blame "before this change"
  final String? previousPath;
  final String filename;
  const BlameCommit({
    required this.hash,
    required this.author,
    required this.authorEmail,
    required this.date,
    required this.summary,
    required this.filename,
    this.previous,
    this.previousPath,
  });
  bool get isUncommitted => hash.startsWith('0000000');
}

class BlameLine {
  final BlameCommit commit;
  final int lineNo;
  final String text;
  const BlameLine(this.commit, this.lineNo, this.text);
}

class ReflogEntry {
  final String hash;
  final String selector; // HEAD@{3}
  final String action; // "checkout: moving from a to b"
  final DateTime date;
  final String subject;
  const ReflogEntry({required this.hash, required this.selector, required this.action, required this.date, required this.subject});
}

/// The message of an annotated tag, and who tagged it when.
class TagNotes {
  final String text;
  final String tagger;
  final DateTime? date; // null for a tag made without a tagger
  const TagNotes({required this.text, required this.tagger, this.date});
}

/// A configured remote and its URLs as written in the config (before any
/// `insteadOf` rewriting). [pushUrl] is null when pushes go to [url].
class RemoteInfo {
  final String name;
  final String url;
  final String? pushUrl;
  const RemoteInfo({required this.name, required this.url, this.pushUrl});
}
