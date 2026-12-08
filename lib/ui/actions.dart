import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'dialogs.dart';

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
    if (refs.isNotEmpty) return checkoutRef(refs.first);
    final remote = (c.refsByHash[commit.hash] ?? []).where((r) => r.kind == RefKind.remoteBranch).firstOrNull;
    if (remote != null) return checkoutRef(remote);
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

  Future<void> checkoutRef(GitRef r) async {
    if (r.kind == RefKind.remoteBranch) {
      await c.runOp(
        'Checking out ${r.name}',
        () => c.repo.checkoutRemote(r.name),
        success: 'Switched to ${r.name.substring(r.name.indexOf('/') + 1)}',
      );
    } else if (r.kind == RefKind.localBranch) {
      await c.runOp('Checking out ${r.name}', () => c.repo.checkout(r.name), success: 'Switched to ${r.name}');
    } else {
      await c.runOp('Checking out ${r.name}', () => c.repo.checkout(r.name));
    }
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

  Future<void> reset(Commit commit) async {
    final mode = await askResetMode(context, commit.shortHash);
    if (mode == null) return;
    await c.runOp('Resetting', () => c.repo.reset(commit.hash, mode), success: 'Reset ($mode) to ${commit.shortHash}');
  }

  Future<void> commit() async {
    await c.refresh();
    if (!context.mounted) return;
    if (c.workingChanges.isEmpty) {
      c.onMessage?.call('Nothing to commit — working tree clean');
      return;
    }
    final r = await CommitDialog.show(context, c.repo, c.workingChanges, c.state.currentBranch);
    await c.refresh(selectHead: true);
    if (r != null && r.$1) {
      c.onMessage?.call('Committed');
      if (r.$2 && context.mounted) await push();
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
    if (c.remotes.isEmpty) return c.onMessage?.call('This repository has no remotes', isError: true);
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

  Future<void> push({bool force = false}) async {
    if (c.refs.isEmpty) await c.refresh();
    if (!context.mounted) return;
    final b = c.currentBranchRef;
    if (b == null) return c.onMessage?.call('Not on a branch — nothing to push', isError: true);
    if (c.remotes.isEmpty) return c.onMessage?.call('This repository has no remotes', isError: true);
    String? setUpstream;
    if (b.upstream == null) {
      final remote = c.remotes.contains('origin') ? 'origin' : c.remotes.first;
      if (!await confirm(context, 'Publish branch', '"${b.name}" has no upstream. Push it to "$remote/${b.name}" and track it?', action: 'Publish')) {
        return;
      }
      setUpstream = remote;
    }
    if (force &&
        context.mounted &&
        !await confirm(
          context,
          'Force push',
          'Force-push "${b.name}"? Remote commits not in your branch will be lost (uses --force-with-lease).',
          action: 'Force push',
          danger: true,
        )) {
      return;
    }
    if (!context.mounted) return;
    await runWithProgress(context, 'Push ${b.name}', (l) => c.repo.push(l, setUpstreamRemote: setUpstream, branch: b.name, force: force));
    await c.refresh();
  }

  Future<void> pushTag(GitRef tag) async {
    if (c.remotes.isEmpty) return c.onMessage?.call('This repository has no remotes', isError: true);
    final remote = c.remotes.contains('origin') ? 'origin' : c.remotes.first;
    await runWithProgress(context, 'Push tag ${tag.name}', (l) => c.repo.pushTag(tag.name, remote, l));
    await c.refresh();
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

  Future<void> abortOperation() async {
    final op = c.state.operation;
    if (op == null) return;
    if (!await confirm(context, 'Abort', 'Abort the current ${op.toLowerCase()} and return to the previous state?', action: 'Abort', danger: true)) {
      return;
    }
    await c.runOp('Aborting', () => c.repo.abortOperation(op));
  }
}
