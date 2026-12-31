import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../git/repository.dart';
import '../repo_controller.dart';
import '../tickets/local_store.dart';
import '../tickets/models.dart';
import 'package:path/path.dart' as p;

import 'blame_view.dart';
import 'dialogs.dart';
import 'launch.dart';
import 'reflog_dialog.dart';
import 'release_dialog.dart';
import 'remotes_dialog.dart';
import 'tag_notes_dialog.dart';
import 'menus.dart';
import 'ticket_chip.dart';
import 'ticket_editor.dart';
import 'tracker_settings_dialog.dart';

/// User-facing git actions: each asks for confirmation/input where needed and
/// then runs through the controller so errors are reported and the view refreshes.
class RepoActions {
  final BuildContext context;
  final RepoController c;
  RepoActions(this.context, this.c);

  void _copy(String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    c.onMessage?.call('Copied $what');
  }

  void copyHash(Commit commit) => _copy(commit.hash, 'hash ${commit.shortHash}');
  void copyMessage(Commit commit) => _copy(commit.fullMessage, 'message');

  Future<void> checkoutCommit(Commit commit) async {
    final refs = (c.refsByHash[commit.hash] ?? []).where((r) => r.kind == RefKind.localBranch).toList();
    if (refs.isNotEmpty) {
      await checkoutRef(refs.first);
      return;
    }
    final remote = (c.refsByHash[commit.hash] ?? []).where((r) => r.kind == RefKind.remoteBranch).firstOrNull;
    if (remote != null) {
      await checkoutRef(remote);
      return;
    }
    if (!await confirm(
      context,
      'Detached HEAD',
      'No local branch points at ${commit.shortHash}. Checking it out leaves you in "detached HEAD" state. Continue?',
      action: 'Checkout',
    )) {
      return;
    }
    await c.runOp('Checking out', () => c.repo.checkout(commit.hash));
  }

  /// Checks out [r]; false if that failed or was cancelled.
  Future<bool> checkoutRef(GitRef r) => switch (r.kind) {
    RefKind.remoteBranch => _checkoutRemote(r),
    RefKind.localBranch => c.runOp('Checking out ${r.name}', () => c.repo.checkout(r.name), success: 'Switched to ${r.name}'),
    _ => c.runOp('Checking out ${r.name}', () => c.repo.checkout(r.name)),
  };

  /// Opens the Build dialog for the branch [r], checking it out first, as a build uses the files on disk.
  Future<void> buildBranch(GitRef r) async {
    if (!r.isCurrent && !await checkoutRef(r)) return;
    if (!context.mounted) return;
    if (!c.hasRelease) {
      c.onMessage?.call('${r.name} has no release settings (.release.json)', isError: true);
      return;
    }
    await showReleaseDialog(context, c);
  }

  /// Checks out a remote branch as its local branch, bringing an existing local
  /// branch up to the remote, and asking first if that would drop local commits.
  Future<bool> _checkoutRemote(GitRef r) async {
    final local = GitRepository.localNameFor(r.name);
    final wasCurrent = c.state.currentBranch == local;
    final cmp = await c.repo.compareWithRemote(r.name);
    var reset = false;
    if (cmp != null && cmp.ahead > 0 && cmp.behind > 0) {
      if (!context.mounted) return false;
      final choice = await askDivergedCheckout(context, local, r.name, ahead: cmp.ahead, behind: cmp.behind);
      if (choice == null) return false;
      reset = choice;
    }
    late RemoteCheckout done;
    if (!await c.runOp('Checking out ${r.name}', () async => done = await c.repo.checkoutRemote(r.name, resetLocal: reset))) return false;
    final ahead = cmp == null || cmp.ahead == 0 ? '' : ' (${cmp.ahead} commit${cmp.ahead == 1 ? '' : 's'} ahead of ${r.name})';
    c.onMessage?.call(switch (done) {
      RemoteCheckout.created => 'Created $local tracking ${r.name}',
      RemoteCheckout.fastForwarded => '${wasCurrent ? 'Fast-forwarded' : 'Switched to and fast-forwarded'} $local to ${r.name}',
      RemoteCheckout.reset => 'Reset $local to ${r.name}',
      RemoteCheckout.switched =>
        wasCurrent ? '$local is already checked out${ahead.isEmpty ? ' and up to date with ${r.name}' : ahead}' : 'Switched to $local$ahead',
    });
    return true;
  }

  Future<void> createBranch(String at, String label) async {
    final r = await askText(
      context,
      title: 'Create branch',
      label: 'Branch name',
      hint: 'Starting at $label',
      checkLabel: 'Switch to the new branch',
      checkInitial: true,
      action: 'Create',
    );
    if (r == null) return;
    await c.runOp('Creating branch', () => c.repo.createBranch(r.$1, at, checkout: r.$3), success: 'Created branch ${r.$1}');
  }

  Future<void> createTag(String at, String label) async {
    final r = await askText(
      context,
      title: 'Create tag',
      label: 'Tag name',
      hint: 'Tagging $label',
      secondLabel: 'Message (optional — makes an annotated tag)',
      action: 'Create',
    );
    if (r == null) return;
    await c.runOp('Creating tag', () => c.repo.createTag(r.$1, at, message: r.$2), success: 'Created tag ${r.$1}');
  }

  /// Shows the message of the annotated tag [r]: the release notes, for a release tag.
  Future<void> showTagNotes(GitRef r) => TagNotesDialog.show(context, c, r);

  Future<void> deleteRef(GitRef r) async {
    switch (r.kind) {
      case RefKind.localBranch:
        if (!await confirm(context, 'Delete branch', 'Delete local branch "${r.name}"?', action: 'Delete', danger: true)) return;
        final ok = await c.runOp('Deleting branch', () => c.repo.deleteBranch(r.name));
        if (!ok && context.mounted) {
          if (await confirm(
            context,
            'Branch not merged',
            '"${r.name}" is not fully merged. Force delete it? Its commits may be lost.',
            action: 'Force delete',
            danger: true,
          )) {
            await c.runOp('Deleting branch', () => c.repo.deleteBranch(r.name, force: true));
          }
        }
      case RefKind.remoteBranch:
        if (!await confirm(
          context,
          'Delete remote branch',
          'Delete "${r.name}" on the server? This affects everyone.',
          action: 'Delete',
          danger: true,
        )) {
          return;
        }
        await c.runOp('Deleting remote branch', () => c.repo.deleteRemoteBranch(r.name));
      case RefKind.tag:
        if (!await confirm(context, 'Delete tag', 'Delete local tag "${r.name}"?', action: 'Delete', danger: true)) return;
        await c.runOp('Deleting tag', () => c.repo.deleteTag(r.name));
      default:
    }
  }

  Future<void> renameBranch(GitRef r) async {
    final res = await askText(context, title: 'Rename branch', label: 'New name', initial: r.name, action: 'Rename');
    if (res == null || res.$1 == r.name) return;
    await c.runOp('Renaming', () => c.repo.renameBranch(r.name, res.$1));
  }

  Future<void> merge(String ref) async {
    final cur = c.state.currentBranch ?? 'HEAD';
    if (!await confirm(context, 'Merge', 'Merge "$ref" into "$cur"?', action: 'Merge')) return;
    await c.runOp('Merging', () => c.repo.merge(ref), success: 'Merged $ref');
  }

  Future<void> rebase(String onto) async {
    final cur = c.state.currentBranch ?? 'HEAD';
    if (!await confirm(context, 'Rebase', 'Rebase "$cur" onto "$onto"? This rewrites the commits of "$cur".', action: 'Rebase')) return;
    await c.runOp('Rebasing', () => c.repo.rebase(onto), success: 'Rebased onto $onto');
  }

  Future<void> cherryPick(Commit commit) async {
    if (!await confirm(
      context,
      'Cherry-pick',
      'Apply ${commit.shortHash} "${commit.subject}" onto ${c.state.currentBranch ?? 'HEAD'}?',
      action: 'Cherry-pick',
    )) {
      return;
    }
    await c.runOp('Cherry-picking', () => c.repo.cherryPick(commit.hash), success: 'Cherry-picked ${commit.shortHash}');
  }

  Future<void> revert(Commit commit) async {
    if (!await confirm(context, 'Revert commit', 'Create a new commit that undoes ${commit.shortHash} "${commit.subject}"?', action: 'Revert')) {
      return;
    }
    await c.runOp('Reverting', () => c.repo.revert(commit.hash, isMerge: commit.isMerge), success: 'Reverted ${commit.shortHash}');
  }

  Future<void> reset(Commit commit) => resetTo(commit.hash);

  Future<void> resetTo(String hash) async {
    final short = hash.substring(0, 7);
    final mode = await askResetMode(context, short);
    if (mode == null) return;
    await c.runOp('Resetting', () => c.repo.reset(hash, mode), success: 'Reset ($mode) to $short');
  }

  Future<void> checkoutDetached(String hash) async {
    if (!await confirm(context, 'Detached HEAD', 'Check out ${hash.substring(0, 7)} without a branch ("detached HEAD")?', action: 'Checkout')) return;
    await c.runOp('Checking out', () => c.repo.checkout(hash));
  }

  // ------------------------------------------------------------ files at revisions

  /// Writes [path] as it was at [rev] to a temp file and opens it.
  Future<void> openRevision(String rev, String path) async {
    try {
      final bytes = await c.repo.showFile(rev, path);
      final short = rev.length > 7 && RegExp(r'^[0-9a-f]+$').hasMatch(rev) ? rev.substring(0, 7) : rev.replaceAll(RegExp(r'[^\w.-]'), '_');
      final dir = Directory(p.join(Directory.systemTemp.path, 'sprig', c.repo.name, short));
      await dir.create(recursive: true);
      // Keep the extension so the right application opens it.
      final base = p.basenameWithoutExtension(path);
      final file = File(p.join(dir.path, '$base@$short${p.extension(path)}'));
      await file.writeAsBytes(bytes);
      await launch(file.path);
    } on GitException catch (e) {
      c.onMessage?.call(e.message, isError: true);
    } catch (e) {
      c.onMessage?.call('Could not open: $e', isError: true);
    }
  }

  Future<void> saveRevision(String rev, String path) async {
    try {
      final bytes = await c.repo.showFile(rev, path);
      final loc = await getSaveLocation(suggestedName: p.basename(path), confirmButtonText: 'Save');
      if (loc == null) return;
      await File(loc.path).writeAsBytes(bytes);
      c.onMessage?.call('Saved ${p.basename(loc.path)}');
    } on GitException catch (e) {
      c.onMessage?.call(e.message, isError: true);
    }
  }

  Future<void> openWorkingFile(String path) => launch(p.join(c.repo.path, path));

  /// Shows the working-tree folder holding [path] (repo-relative) in the file
  /// manager, with the file selected on Windows and macOS. If the file is no
  /// longer on disk, opens the nearest folder above it that still exists.
  Future<void> openContainingFolder(String path) async {
    // git reports the repo root with forward slashes; Explorer's /select needs native ones.
    final full = p.normalize(p.join(c.repo.path, path));
    if (File(full).existsSync() && (Platform.isWindows || Platform.isMacOS)) {
      await Process.start(Platform.isWindows ? 'explorer' : 'open', [Platform.isWindows ? '/select,' : '-R', full], mode: ProcessStartMode.detached);
      return;
    }
    var dir = p.dirname(full);
    while (!Directory(dir).existsSync() && p.isWithin(c.repo.path, dir)) {
      dir = p.dirname(dir);
    }
    await launch(dir);
  }

  Future<void> blame(String? rev, String path) => BlameView.show(context, c, rev, path);

  Future<void> reflog() => ReflogDialog.show(context, c, this);

  // ------------------------------------------------------------ conflicts

  Future<void> resolveWith(FileChange f, {required bool ours}) async {
    final side = ours ? 'your version (ours)' : 'their version (theirs)';
    if (!await confirm(
      context,
      'Resolve conflict',
      'Resolve "${f.path}" by taking $side? Changes from the other side are discarded.',
      action: 'Resolve',
    )) {
      return;
    }
    await c.runOp('Resolving', () => c.repo.resolveWith(f.path, ours: ours), success: 'Resolved ${f.fileName}');
  }

  Future<void> markResolved(List<FileChange> files) async {
    final marked = <String>[];
    for (final f in files) {
      final text = await File(p.join(c.repo.path, f.path)).readAsString().catchError((_) => '');
      if (text.contains('<<<<<<< ') && text.contains('>>>>>>> ')) marked.add(f.fileName);
    }
    if (marked.isNotEmpty &&
        context.mounted &&
        !await confirm(
          context,
          'Conflict markers remain',
          '${marked.join(', ')} still contain <<<<<<< / >>>>>>> markers. Mark as resolved anyway?',
          action: 'Mark resolved',
          danger: true,
        )) {
      return;
    }
    await c.runOp('Marking resolved', () => c.repo.markResolved(files.map((f) => f.path).toList()), success: 'Marked as resolved');
  }

  Future<void> mergeTool(FileChange f) async {
    final tool = await c.repo.mergeTool();
    if (!context.mounted) return;
    if (tool == null) {
      c.onMessage?.call(
        'No merge tool found. Install Meld or KDiff3 (or TortoiseGitMerge on Windows), or set one with: git config --global merge.tool <name>. '
        'Opening the file in your editor instead.',
        isError: true,
      );
      await openWorkingFile(f.path);
      return;
    }
    await runWithProgress(context, 'Merge ${f.fileName} ($tool)', (l) => c.repo.runMergeTool(tool, f.path, l));
    await c.refresh();
  }

  Future<void> continueOperation() async {
    final op = c.state.operation;
    if (op == null) return;
    if (c.workingChanges.any((f) => f.kind == ChangeKind.conflicted)) {
      c.onMessage?.call('Resolve all conflicted files first', isError: true);
      return;
    }
    if (op == 'MERGING') return commit();
    await c.runOp('Continuing ${op.toLowerCase()}', () => c.repo.continueOperation(op), success: 'Continued');
  }

  /// Opens the commit dialog. With [amend] it starts out changing the last commit, which needs no local changes.
  Future<void> commit({bool amend = false}) async {
    await c.refresh();
    if (!context.mounted) return;
    if (amend && c.state.headHash.isEmpty) {
      c.onMessage?.call('No commit to amend yet', isError: true);
      return;
    }
    if (!amend && c.workingChanges.isEmpty) {
      c.onMessage?.call('Nothing to commit — working tree clean');
      return;
    }
    final r = await CommitDialog.show(context, c.repo, c.workingChanges, c.state.currentBranch, amend: amend);
    await c.refresh(selectHead: true);
    if (r != null) {
      c.onMessage?.call(r.amended ? 'Amended' : 'Committed');
      // The remote has the commit from before the amend, so it would refuse a normal push.
      if (r.push && context.mounted) await push(force: r.rewrotePushed ? PushForce.withLease : PushForce.none);
    }
  }

  Future<void> discard(List<FileChange> files) async {
    final what = files.length == 1 ? '"${files.first.path}"' : '${files.length} files';
    if (!await confirm(context, 'Discard changes', 'Discard all local changes to $what? This cannot be undone.', action: 'Discard', danger: true)) {
      return;
    }
    await c.runOp('Discarding', () => c.repo.discard(files), success: 'Discarded changes');
  }

  Future<void> fetch() async {
    // Adding a remote fetches it (unless unticked), so there's nothing more to do.
    if (c.remotes.isEmpty) {
      await addRemote(hint: 'This repository has no remotes yet. Add one to fetch from.');
      return;
    }
    await runWithProgress(context, 'Fetch', c.repo.fetch);
    await c.refresh();
  }

  Future<void> pull() async {
    if (c.refs.isEmpty) await c.refresh();
    if (!context.mounted) return;
    final b = c.currentBranchRef;
    if (b == null) return c.onMessage?.call('Not on a branch — check out a branch to pull', isError: true);
    if (b.upstream == null) return c.onMessage?.call('"${b.name}" has no upstream branch to pull from', isError: true);
    await runWithProgress(context, 'Pull ${b.upstream}', (l) => c.repo.pull(l));
    await c.refresh();
  }

  Future<void> push({PushForce force = PushForce.none}) async {
    if (c.refs.isEmpty) await c.refresh();
    if (!context.mounted) return;
    final b = c.currentBranchRef;
    if (b == null) return c.onMessage?.call('Not on a branch — nothing to push', isError: true);
    if (c.remotes.isEmpty && !await addRemote(hint: 'This repository has no remotes yet. Add one to push "${b.name}" to.')) return;
    if (!context.mounted) return;
    String? setUpstream;
    if (b.upstream == null) {
      final remote = c.remotes.contains('origin') ? 'origin' : c.remotes.first;
      if (!await confirm(context, 'Publish branch', '"${b.name}" has no upstream. Push it to "$remote/${b.name}" and track it?', action: 'Publish')) {
        return;
      }
      setUpstream = remote;
    }
    if (force != PushForce.none && context.mounted) {
      final lease = force == PushForce.withLease;
      final lost = b.behind == 0
          ? 'Commits on the remote that aren\'t in your branch will be lost.'
          : '${b.upstream} has ${b.behind} commit${b.behind == 1 ? '' : 's'} not in your branch, which will be lost there.';
      final safety = lease
          ? 'If someone has pushed since your last fetch, nothing is overwritten and the push fails (--force-with-lease).'
          : 'This also overwrites anything pushed since your last fetch, without telling you (--force). "With lease" is safer.';
      final title = lease ? 'Force push with lease' : 'Force push';
      if (!await confirm(context, title, 'Force-push "${b.name}"? $lost\n\n$safety', action: 'Force push', danger: true)) return;
    }
    if (!context.mounted) return;
    await runWithProgress(context, 'Push ${b.name}', (l) => c.repo.push(l, setUpstreamRemote: setUpstream, branch: b.name, force: force));
    await c.refresh();
  }

  Future<void> pushTag(GitRef tag) async {
    if (c.remotes.isEmpty && !await addRemote(hint: 'This repository has no remotes yet. Add one to push "${tag.name}" to.')) return;
    if (!context.mounted || c.remotes.isEmpty) return;
    final remote = c.remotes.contains('origin') ? 'origin' : c.remotes.first;
    await runWithProgress(context, 'Push tag ${tag.name}', (l) => c.repo.pushTag(tag.name, remote, l));
    await c.refresh();
  }

  /// Opens the list of remotes, where they can be added, edited, fetched and removed.
  Future<void> manageRemotes() => showDialog<void>(
    context: context,
    builder: (_) => RemotesDialog(
      load: c.repo.remoteList,
      onAdd: () async {
        await addRemote();
      },
      onEdit: editRemote,
      onFetch: (r) => fetchRemote(r.name),
      onRemove: removeRemote,
    ),
  );

  /// Asks for a new remote and adds it, fetching it if asked. Returns true if one was added.
  Future<bool> addRemote({String? hint}) async {
    final e = await showRemoteEditor(context, taken: c.remotes, hint: hint);
    if (e == null || !context.mounted) return false;
    if (!await c.runOp('Adding remote ${e.name}', () => c.repo.addRemote(e.name, e.url, pushUrl: e.pushUrl), success: 'Added remote ${e.name}')) {
      return false;
    }
    if (e.fetch && context.mounted) await fetchRemote(e.name);
    return true;
  }

  Future<void> editRemote(RemoteInfo r) async {
    final e = await showRemoteEditor(context, existing: r, taken: c.remotes);
    if (e == null || !context.mounted) return;
    if (e.name == r.name && e.url == r.url && e.pushUrl == r.pushUrl) return;
    await c.runOp(
      'Updating remote ${r.name}',
      () => c.repo.updateRemote(r.name, newName: e.name, url: e.url, pushUrl: e.pushUrl),
      success: e.name == r.name ? 'Updated remote ${r.name}' : 'Renamed remote ${r.name} to ${e.name}',
    );
  }

  /// Edits the remote called [name] (e.g. from the sidebar, which only knows names).
  Future<void> editRemoteNamed(String name) async {
    final r = (await c.repo.remoteList()).where((r) => r.name == name).firstOrNull;
    if (!context.mounted) return;
    if (r == null) return c.onMessage?.call('"$name" isn\'t a configured remote — only its branches are left', isError: true);
    await editRemote(r);
  }

  Future<void> fetchRemote(String name) async {
    await runWithProgress(context, 'Fetch $name', (l) => c.repo.fetchRemote(name, l));
    await c.refresh();
  }

  Future<void> removeRemote(RemoteInfo r) async {
    final branches = c.refs.where((x) => x.kind == RefKind.remoteBranch && x.name.startsWith('${r.name}/')).length;
    final tracking = c.refs
        .where((x) => x.kind == RefKind.localBranch && (x.upstream?.startsWith('${r.name}/') ?? false))
        .map((x) => x.name)
        .toList();
    String plural(int n, String w) => '$n $w${n == 1 ? '' : 'es'}';
    final msg = StringBuffer('Remove remote "${r.name}"? Nothing on the server changes.');
    if (branches > 0) msg.write('\n\nIts ${plural(branches, 'remote-tracking branch')} will be deleted from this repository.');
    if (tracking.isNotEmpty) msg.write('\n\n${tracking.join(', ')} will stop tracking it.');
    if (!await confirm(context, 'Remove remote', msg.toString(), action: 'Remove', danger: true)) return;
    await c.runOp('Removing remote ${r.name}', () => c.repo.removeRemote(r.name), success: 'Removed remote ${r.name}');
  }

  Future<void> stash() async {
    if (c.workingChanges.isEmpty) return c.onMessage?.call('No local changes to stash');
    final r = await askText(context, title: 'Stash changes', label: 'Message (optional)', initial: 'WIP', action: 'Stash');
    if (r == null) return;
    await c.runOp('Stashing', () => c.repo.stashPush(message: r.$1), success: 'Changes stashed');
  }

  Future<void> stashApply(StashEntry s, {bool pop = false}) =>
      c.runOp(pop ? 'Popping stash' : 'Applying stash', () => c.repo.stashApply(s, pop: pop), success: pop ? 'Stash popped' : 'Stash applied');

  Future<void> stashDrop(StashEntry s) async {
    if (!await confirm(context, 'Drop stash', 'Delete "${s.message}"? This cannot be undone.', action: 'Drop', danger: true)) return;
    await c.runOp('Dropping stash', () => c.repo.stashDrop(s));
  }

  // ------------------------------------------------------------ tickets

  /// The user as the tracker knows them, for "assign to me"; null for local tickets, where any name can be typed.
  ({String id, String name})? get _trackerUser => c.ticketStore.isLocal ? null : (id: c.ticketStore.userId, name: c.ticketStore.userName);

  Future<void> newTicket() async {
    final types = await c.ticketTypes();
    if (types == null || !context.mounted) return;
    final draft = await showTicketEditor(context, types: types, defaultAssignee: c.userName, me: _trackerUser);
    if (draft == null) return;
    final t = await c.createTicket(draft);
    if (t != null) c.onMessage?.call('Created ${t.id}');
  }

  Future<void> editTicket(Ticket t) async {
    // A tracker's list has tickets without their description; get it before editing.
    final full = await c.ticketWithDetails(t);
    if (full == null) return;
    final types = await c.ticketTypes();
    if (types == null || !context.mounted) return;
    final edited = await showTicketEditor(context, existing: full, types: types, me: _trackerUser);
    if (edited != null) await c.saveTicket(edited, previous: full);
  }

  /// Moves [t] to [s], if it can go there from where it is.
  Future<void> setTicketStatus(Ticket t, TicketStatus s) async {
    if (t.status == s) return;
    final moves = (await c.ticketTransitions(t)).where((m) => m.to == s).toList();
    if (moves.isEmpty) return;
    // A tracker may have several statuses of one kind; prefer the one named like ours.
    final move = moves.firstWhere((m) => m.name.toLowerCase() == s.label.toLowerCase(), orElse: () => moves.first);
    await c.transitionTicket(t, move);
  }

  /// Shows the statuses [t] can move to as a menu at [position].
  Future<void> pickTicketStatus(Ticket t, Offset position) async {
    final moves = await c.ticketTransitions(t);
    if (!context.mounted) return;
    if (moves.isEmpty) return c.onMessage?.call('${t.id} has no other status to move to from "${t.statusLabel}"');
    await showActionMenu(context, position, [
      for (final m in moves)
        MenuAction(m.name, icon: ticketStatusStyle(m.to).icon, iconColor: ticketStatusStyle(m.to).color, onTap: () => c.transitionTicket(t, m)),
    ]);
  }

  Future<void> addTicketComment(Ticket t, String text) async {
    if (text.trim().isEmpty) return;
    await c.addTicketComment(t, text.trim());
  }

  Future<void> deleteTicket(Ticket t) async {
    if (!await confirm(
      context,
      'Delete ticket',
      'Delete ${t.id} "${t.title}"?\n\nIts file ${t.path} is removed. Until you commit that, discarding the change brings the ticket back.',
      action: 'Delete',
      danger: true,
    )) {
      return;
    }
    await c.deleteTicket(t);
  }

  /// Opens the ticket's page in the tracker, in the browser.
  Future<void> openTicketPage(Ticket t) async {
    if (t.url != null) await launch(t.url!);
  }

  Future<void> trackerSettings() => showTrackerSettings(context, c);

  /// Checks out the branch named after [t], or creates one, and moves an open ticket to In progress.
  Future<void> startWork(Ticket t) async {
    final branches = c.branchesFor(t);
    final existing = branches.where((r) => r.kind == RefKind.localBranch).firstOrNull ?? branches.firstOrNull;
    if (existing != null) {
      if (existing.isCurrent) return c.onMessage?.call('Already on ${existing.name}');
      await checkoutRef(existing);
    } else {
      final r = await askText(
        context,
        title: 'Start work on ${t.id}',
        label: 'Branch name',
        initial: t.branchName,
        hint:
            'The branch starts at ${c.state.currentBranch ?? 'HEAD'}.'
            '${t.status == TicketStatus.open ? ' ${t.id} moves to In progress.' : ''}',
        checkLabel: 'Switch to the new branch',
        checkInitial: true,
        action: 'Start',
      );
      if (r == null) return;
      if (!await c.runOp('Creating branch', () => c.repo.createBranch(r.$1, 'HEAD', checkout: r.$3), success: 'Created branch ${r.$1}')) return;
    }
    if (t.status == TicketStatus.open) await setTicketStatus(t, TicketStatus.inProgress);
  }

  /// A commit message for uncommitted ticket [files], e.g. "tickets: add T-12; update T-3".
  static String ticketCommitMessage(List<FileChange> files) {
    final groups = <String, List<String>>{};
    for (final f in files) {
      final verb = switch (f.kind) {
        ChangeKind.added || ChangeKind.untracked => 'add',
        ChangeKind.deleted => 'remove',
        _ => 'update',
      };
      final id = RegExp(r'^([A-Za-z][A-Za-z0-9]*-\d+)').firstMatch(f.fileName)?[1]?.toUpperCase() ?? f.fileName;
      (groups[verb] ??= []).add(id);
    }
    return 'tickets: ${[
      for (final verb in ['add', 'update', 'remove'])
        if (groups[verb] != null) '$verb ${groups[verb]!.join(', ')}',
    ].join('; ')}';
  }

  /// Commits the changes to ticket files and nothing else.
  Future<void> commitTickets() async {
    await c.refresh();
    if (!context.mounted) return;
    final files = c.ticketChanges;
    if (files.isEmpty) return c.onMessage?.call('No uncommitted ticket changes');
    final n = '${files.length} ticket file${files.length == 1 ? '' : 's'}';
    final r = await askText(
      context,
      title: 'Commit tickets',
      label: 'Message',
      initial: ticketCommitMessage(files),
      hint: 'Commits $n in ${LocalTicketStore.folder}/. Other uncommitted changes are left as they are.',
      action: 'Commit',
    );
    if (r == null) return;
    await c.runOp('Committing tickets', () => c.repo.commit(r.$1, files), success: 'Committed $n');
  }

  Future<void> abortOperation() async {
    final op = c.state.operation;
    if (op == null) return;
    if (!await confirm(context, 'Abort', 'Abort the current ${op.toLowerCase()} and return to the previous state?', action: 'Abort', danger: true)) {
      return;
    }
    await c.runOp('Aborting', () => c.repo.abortOperation(op));
  }
}
