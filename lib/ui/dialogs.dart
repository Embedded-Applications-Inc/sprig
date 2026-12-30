import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../git/repository.dart';
import 'theme.dart';

Future<bool> confirm(BuildContext context, String title, String message, {String action = 'OK', bool danger = false}) async {
  final scheme = Theme.of(context).colorScheme;
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: Text(message)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Asks how to check out [remote] when the local branch [local] has diverged from it.
///
/// Returns true to reset [local] to [remote] (dropping its [ahead] commits),
/// false to switch to [local] unchanged, or null on cancel.
Future<bool?> askDivergedCheckout(BuildContext context, String local, String remote, {required int ahead, required int behind}) {
  final scheme = Theme.of(context).colorScheme;
  String commits(int n) => '$n commit${n == 1 ? '' : 's'}';
  return showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('$local has diverged from $remote'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Text(
          'The local branch $local has ${commits(ahead)} that $remote doesn\'t, and $remote has ${commits(behind)} that $local doesn\'t.\n\n'
          'Switch to $local as it is, or reset it to $remote? Resetting drops the local ${commits(ahead)} '
          '(you can get them back from the reflog).',
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text('Switch to $local')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
          onPressed: () => Navigator.pop(c, true),
          child: Text('Reset to $remote'),
        ),
      ],
    ),
  );
}

/// Simple one- or two-field input dialog. Returns null on cancel.
Future<(String, String, bool)?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String? secondLabel,
  String? checkLabel,
  bool checkInitial = false,
  String action = 'OK',
  String? hint,
}) {
  final a = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  final b = TextEditingController();
  var check = checkInitial;
  return showDialog<(String, String, bool)>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) {
        void submit() {
          if (a.text.trim().isEmpty) return;
          Navigator.pop(c, (a.text.trim(), b.text.trim(), check));
        }

        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hint != null) ...[Text(hint, style: TextStyle(color: Theme.of(c).colorScheme.outline)), const SizedBox(height: 12)],
                TextField(
                  controller: a,
                  autofocus: true,
                  decoration: InputDecoration(labelText: label),
                  onSubmitted: (_) => submit(),
                ),
                if (secondLabel != null) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: b,
                    decoration: InputDecoration(labelText: secondLabel),
                    maxLines: 3,
                    minLines: 1,
                  ),
                ],
                if (checkLabel != null)
                  CheckboxListTile(
                    value: check,
                    onChanged: (v) => setState(() => check = v ?? false),
                    title: Text(checkLabel),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: submit, child: Text(action)),
          ],
        );
      },
    ),
  );
}

Future<String?> askResetMode(BuildContext context, String target) {
  var mode = 'mixed';
  return showDialog<String>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) {
        Widget opt(String v, String title, String sub) =>
            RadioListTile<String>(value: v, title: Text(title), subtitle: Text(sub), contentPadding: EdgeInsets.zero);
        return AlertDialog(
          title: Text('Reset current branch to $target'),
          content: SizedBox(
            width: 460,
            child: RadioGroup<String>(
              groupValue: mode,
              onChanged: (v) => setState(() => mode = v!),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  opt('soft', 'Soft', 'Keep index and working tree; changes appear staged'),
                  opt('mixed', 'Mixed', 'Keep working tree, reset index'),
                  opt('hard', 'Hard', 'Discard ALL local changes — cannot be undone'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              style: mode == 'hard'
                  ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error, foregroundColor: Theme.of(c).colorScheme.onError)
                  : null,
              onPressed: () => Navigator.pop(c, mode),
              child: const Text('Reset'),
            ),
          ],
        );
      },
    ),
  );
}

/// Runs a streaming git operation and shows its output. Returns the exit code.
Future<int> runWithProgress(BuildContext context, String title, Future<int> Function(void Function(String) onLine) op) async {
  final result = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (c) => _ProgressDialog(title: title, op: op),
  );
  return result ?? -1;
}

class _ProgressDialog extends StatefulWidget {
  final String title;
  final Future<int> Function(void Function(String) onLine) op;
  const _ProgressDialog({required this.title, required this.op});

  @override
  State<_ProgressDialog> createState() => _ProgressDialogState();
}

class _ProgressDialogState extends State<_ProgressDialog> {
  final _lines = <String>[];
  final _scroll = ScrollController();
  int? _code;

  @override
  void initState() {
    super.initState();
    widget
        .op(_add)
        .then((code) {
          if (!mounted) return;
          setState(() => _code = code);
          // Auto-close on success after a short moment, like TortoiseGit's option.
          if (code == 0) {
            Timer(const Duration(milliseconds: 900), _close);
          }
        })
        .catchError((Object e) {
          _add('$e');
          if (mounted) setState(() => _code = -1);
        });
  }

  /// Closes the dialog once. It stays mounted while it fades out, so when Close is pressed just before the timer
  /// fires, a second pop would remove the page underneath and leave the window black.
  void _close() {
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.pop(context, _code);
  }

  void _add(String l) {
    if (!mounted) return;
    setState(() {
      // Collapse repeated progress lines ("Receiving objects: 12%") into one.
      final key = l.split(':').first;
      if (_lines.isNotEmpty && _lines.last.split(':').first == key && RegExp(r'\d+%').hasMatch(l)) {
        _lines[_lines.length - 1] = l;
      } else {
        _lines.add(l);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final done = _code != null;
    final ok = _code == 0;
    return AlertDialog(
      title: Row(
        children: [
          if (!done)
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          else
            Icon(ok ? Icons.check_circle : Icons.error, color: ok ? const Color(0xFF34C17B) : scheme.error),
          const SizedBox(width: 12),
          Text(done ? (ok ? '${widget.title} — done' : '${widget.title} — failed') : widget.title),
        ],
      ),
      content: Container(
        width: 620,
        height: 260,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(8)),
        child: SelectionArea(
          child: ListView.builder(
            controller: _scroll,
            itemCount: _lines.length,
            itemBuilder: (_, i) => Text(_lines[i], style: monoStyle.copyWith(fontSize: 12)),
          ),
        ),
      ),
      actions: [if (done) FilledButton(onPressed: _close, child: const Text('Close'))],
    );
  }
}

/// What the commit dialog did. [rewrotePushed]: it amended a commit that the upstream branch already has.
typedef CommitResult = ({bool push, bool amended, bool rewrotePushed});

/// Commit dialog: pick files, write a message, optionally amend.
class CommitDialog extends StatefulWidget {
  final GitRepository repo;
  final List<FileChange> files;
  final String? branch;

  /// Starts out amending the last commit, with no files picked so that at first only its message changes.
  final bool amend;
  const CommitDialog({super.key, required this.repo, required this.files, this.branch, this.amend = false});

  /// Returns null if no commit was made; `push` is true if the user picked Commit & Push.
  static Future<CommitResult?> show(BuildContext context, GitRepository repo, List<FileChange> files, String? branch, {bool amend = false}) =>
      showDialog<CommitResult>(
        context: context,
        builder: (_) => CommitDialog(repo: repo, files: files, branch: branch, amend: amend),
      );

  @override
  State<CommitDialog> createState() => _CommitDialogState();
}

class _CommitDialogState extends State<CommitDialog> {
  final _msg = TextEditingController();
  late final Set<String> _checked = {
    if (!widget.amend)
      for (final f in widget.files) f.path,
  };
  bool _amend = false;
  bool _pushed = false; // the commit being amended is on the upstream branch
  bool _busy = false;
  String? _error;
  String _savedMsg = '';

  bool get _canCommit => !_busy && _msg.text.trim().isNotEmpty && (_checked.isNotEmpty || _amend);

  @override
  void initState() {
    super.initState();
    if (widget.amend) _toggleAmend(true);
  }

  Future<void> _toggleAmend(bool v) async {
    setState(() => _amend = v);
    if (v) {
      _savedMsg = _msg.text;
      final (last, pushed) = await (widget.repo.lastCommitMessage(), widget.repo.headIsPushed()).wait;
      if (!mounted || !_amend) return;
      _pushed = pushed;
      if (_msg.text.trim().isEmpty || _msg.text == _savedMsg) _msg.text = last;
    } else {
      _msg.text = _savedMsg;
    }
    setState(() {});
  }

  Future<void> _commit(bool push) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final files = widget.files.where((f) => _checked.contains(f.path)).toList();
      final rewrotePushed = _amend && await widget.repo.headIsPushed();
      await widget.repo.commit(_msg.text.trim(), files, amend: _amend);
      if (mounted) Navigator.pop<CommitResult>(context, (push: push, amended: _amend, rewrotePushed: rewrotePushed));
    } on GitException catch (e) {
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final all = _checked.length == widget.files.length;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
          if (_canCommit) _commit(false);
        },
      },
      child: AlertDialog(
        title: Row(
          children: [
            const Text('Commit'),
            const SizedBox(width: 10),
            if (widget.branch != null)
              Chip(avatar: const Icon(Icons.call_split, size: 16), label: Text(widget.branch!), visualDensity: VisualDensity.compact),
          ],
        ),
        content: SizedBox(
          width: 720,
          height: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _msg,
                autofocus: true,
                maxLines: 6,
                minLines: 4,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: 'Commit message — first line is the summary  (Ctrl+Enter to commit)'),
                style: monoStyle.copyWith(fontSize: 13.5),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Checkbox(
                    tristate: true,
                    value: _checked.isEmpty ? false : (all ? true : null),
                    onChanged: widget.files.isEmpty
                        ? null
                        : (_) => setState(() {
                            if (all) {
                              _checked.clear();
                            } else {
                              _checked.addAll(widget.files.map((f) => f.path));
                            }
                          }),
                  ),
                  Text('${_checked.length} of ${widget.files.length} files selected', style: TextStyle(color: scheme.outline)),
                  const Spacer(),
                  FilterChip(label: const Text('Amend last commit'), selected: _amend, onSelected: _busy ? null : _toggleAmend),
                ],
              ),
              if (_amend && _pushed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'The last commit has already been pushed. Amending it replaces it, so the next push has to be a force push.',
                    style: TextStyle(color: scheme.error, fontSize: 12.5),
                  ),
                ),
              const Divider(),
              Expanded(
                child: ListView.builder(
                  itemCount: widget.files.length,
                  itemBuilder: (_, i) {
                    final f = widget.files[i];
                    final st = changeStyle(f.kind);
                    return InkWell(
                      onTap: () => setState(() => _checked.contains(f.path) ? _checked.remove(f.path) : _checked.add(f.path)),
                      child: SizedBox(
                        height: 30,
                        child: Row(
                          children: [
                            Checkbox(
                              value: _checked.contains(f.path),
                              onChanged: (v) => setState(() => v! ? _checked.add(f.path) : _checked.remove(f.path)),
                              visualDensity: VisualDensity.compact,
                            ),
                            StatusBadge(st),
                            const SizedBox(width: 8),
                            Expanded(child: FileNameText(f)),
                            DiffStat(added: f.added, deleted: f.deleted),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (_error != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(6)),
                  child: Text(_error!, style: TextStyle(color: scheme.onErrorContainer)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          OutlinedButton(onPressed: _canCommit ? () => _commit(true) : null, child: Text(_amend ? 'Amend & Push' : 'Commit & Push')),
          FilledButton.icon(
            onPressed: _canCommit ? () => _commit(false) : null,
            icon: _busy ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check, size: 18),
            label: Text(_amend ? 'Amend' : 'Commit'),
          ),
        ],
      ),
    );
  }
}

class StatusBadge extends StatelessWidget {
  final ChangeStyle style;
  const StatusBadge(this.style, {super.key});
  @override
  Widget build(BuildContext context) => Tooltip(
    message: style.label,
    child: Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: style.color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(4)),
      child: Text(
        style.letter,
        style: TextStyle(color: style.color, fontWeight: FontWeight.w700, fontSize: 11),
      ),
    ),
  );
}

class DiffStat extends StatelessWidget {
  final int? added;
  final int? deleted;
  const DiffStat({super.key, this.added, this.deleted});
  @override
  Widget build(BuildContext context) {
    if (added == null && deleted == null) return const SizedBox.shrink();
    const g = Color(0xFF34C17B), r = Color(0xFFFF6B6B);
    final a = added ?? 0, d = deleted ?? 0;
    final total = a + d;
    // Five little blocks like GitHub's diffstat.
    final greens = total == 0 ? 0 : ((a / total) * 5).round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '+$a',
          style: const TextStyle(color: g, fontSize: 11.5, fontFeatures: [FontFeature.tabularFigures()]),
        ),
        const SizedBox(width: 4),
        Text(
          '−$d',
          style: const TextStyle(color: r, fontSize: 11.5, fontFeatures: [FontFeature.tabularFigures()]),
        ),
        const SizedBox(width: 6),
        for (var i = 0; i < 5; i++)
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.only(right: 1.5),
            decoration: BoxDecoration(
              color: total == 0 ? Colors.grey.withValues(alpha: 0.3) : (i < greens ? g : r),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        const SizedBox(width: 6),
      ],
    );
  }
}

/// "name.ext  dir/sub" on one line, ellipsized as a whole.
class FileNameText extends StatelessWidget {
  final FileChange file;
  const FileNameText(this.file, {super.key});
  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      children: [
        TextSpan(text: file.fileName, style: const TextStyle(fontSize: 13)),
        if (file.directory.isNotEmpty)
          TextSpan(
            text: '   ${file.directory}',
            style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.outline),
          ),
      ],
    ),
    overflow: TextOverflow.ellipsis,
    softWrap: false,
  );
}
