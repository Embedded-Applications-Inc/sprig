import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'menus.dart';
import 'theme.dart';

/// Lists where HEAD (or a branch) has pointed recently — the safety net for
/// finding commits "lost" to a reset, rebase or deleted branch.
class ReflogDialog extends StatefulWidget {
  final RepoController c;
  final RepoActions actions;
  const ReflogDialog({super.key, required this.c, required this.actions});

  static Future<void> show(BuildContext context, RepoController c, RepoActions actions) => showDialog(
    context: context,
    builder: (_) => ReflogDialog(c: c, actions: actions),
  );

  @override
  State<ReflogDialog> createState() => _ReflogDialogState();
}

class _ReflogDialogState extends State<ReflogDialog> {
  String _ref = 'HEAD';
  List<ReflogEntry> _entries = [];
  bool _loading = true;
  int? _selected;

  RepoController get c => widget.c;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final e = await c.repo.reflog(_ref);
    if (!mounted) return;
    setState(() {
      _entries = e;
      _loading = false;
      _selected = null;
    });
  }

  /// Runs [fn] after closing the dialog, so follow-up dialogs and the refresh happen in the main view.
  void _then(void Function() fn) {
    Navigator.pop(context);
    fn();
  }

  List<MenuAction> _menu(ReflogEntry e) {
    final short = e.hash.substring(0, 7);
    final inLog = c.commits.any((x) => x.hash == e.hash);
    return [
      MenuAction('Show in log', icon: Icons.open_in_new, onTap: inLog ? () => _then(() => c.jumpTo(e.hash)) : null),
      MenuAction('Create branch here…', icon: Icons.call_split, onTap: () => _then(() => widget.actions.createBranch(e.hash, short))),
      MenuAction('Checkout (detached)…', icon: Icons.login, onTap: () => _then(() => widget.actions.checkoutDetached(e.hash))),
      MenuAction(
        'Reset ${c.state.currentBranch ?? 'HEAD'} to here…',
        icon: Icons.restore,
        danger: true,
        onTap: () => _then(() => widget.actions.resetTo(e.hash)),
      ),
      const MenuAction.divider(),
      MenuAction(
        'Copy hash',
        icon: Icons.tag,
        onTap: () {
          Clipboard.setData(ClipboardData(text: e.hash));
          c.onMessage?.call('Copied $short');
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final locals = c.refs.where((r) => r.kind == RefKind.localBranch).map((r) => r.name).toList();
    final sel = _selected == null ? null : _entries[_selected!];
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
      title: Row(
        children: [
          const Icon(Icons.restore_page_outlined),
          const SizedBox(width: 10),
          const Text('Reflog'),
          const SizedBox(width: 16),
          DropdownButton<String>(
            value: _ref,
            underline: const SizedBox.shrink(),
            items: [
              const DropdownMenuItem(value: 'HEAD', child: Text('HEAD')),
              for (final b in locals) DropdownMenuItem(value: b, child: Text(b)),
            ],
            onChanged: (v) {
              _ref = v!;
              _load();
            },
          ),
          const Spacer(),
          if (_loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ),
      content: SizedBox(
        width: 960,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Every position $_ref has been at recently, newest first. Use it to get back commits after a bad reset, '
              'rebase or deleted branch: right-click an entry and create a branch there.',
              style: TextStyle(fontSize: 12.5, color: scheme.outline),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _entries.isEmpty && !_loading
                  ? Center(
                      child: Text('No reflog entries', style: TextStyle(color: scheme.outline)),
                    )
                  : ListView.builder(
                      itemCount: _entries.length,
                      itemExtent: 30,
                      itemBuilder: (context, i) {
                        final e = _entries[i];
                        final colon = e.action.indexOf(':');
                        final verb = colon > 0 ? e.action.substring(0, colon) : e.action;
                        final rest = colon > 0 ? e.action.substring(colon + 1).trim() : '';
                        final inLog = c.commits.any((x) => x.hash == e.hash);
                        return Material(
                          color: _selected == i ? scheme.primaryContainer.withValues(alpha: 0.6) : Colors.transparent,
                          child: InkWell(
                            onTap: () => setState(() => _selected = i),
                            onDoubleTap: inLog ? () => _then(() => c.jumpTo(e.hash)) : null,
                            onSecondaryTapUp: (d) {
                              setState(() => _selected = i);
                              showActionMenu(context, d.globalPosition, _menu(e));
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 110,
                                    child: Text(e.selector, style: monoStyle.copyWith(fontSize: 12, color: scheme.outline)),
                                  ),
                                  SizedBox(
                                    width: 80,
                                    child: Text(e.hash.substring(0, 7), style: monoStyle.copyWith(fontSize: 12, color: scheme.primary)),
                                  ),
                                  Container(
                                    width: 130,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      verb,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      rest.isEmpty ? e.subject : rest,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12.5),
                                    ),
                                  ),
                                  if (!inLog)
                                    Tooltip(
                                      message: 'Not in the current log — possibly unreachable. Create a branch to keep it.',
                                      child: Icon(Icons.visibility_off_outlined, size: 15, color: scheme.outline),
                                    ),
                                  const SizedBox(width: 8),
                                  SizedBox(
                                    width: 90,
                                    child: Tooltip(
                                      message: absoluteTime(e.date),
                                      child: Text(
                                        relativeTime(e.date),
                                        textAlign: TextAlign.right,
                                        style: TextStyle(fontSize: 12, color: scheme.outline),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (sel != null) ...[
          TextButton.icon(
            onPressed: () => _then(() => widget.actions.createBranch(sel.hash, sel.hash.substring(0, 7))),
            icon: const Icon(Icons.call_split, size: 18),
            label: const Text('Create branch here…'),
          ),
          TextButton.icon(
            onPressed: c.commits.any((x) => x.hash == sel.hash) ? () => _then(() => c.jumpTo(sel.hash)) : null,
            icon: const Icon(Icons.open_in_new, size: 18),
            label: const Text('Show in log'),
          ),
        ],
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}
