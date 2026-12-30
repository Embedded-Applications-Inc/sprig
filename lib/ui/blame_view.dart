import 'package:material_ui/material_ui.dart';

import '../git/models.dart';
import '../git/repository.dart';
import '../repo_controller.dart';
import 'commit_list.dart';
import 'menus.dart';
import 'theme.dart';

const _lineH = 20.0;
const _gutterW = 300.0;

/// Shows who last changed each line of a file, like TortoiseGitBlame.
/// Click a line to highlight its commit; double-click to show it in the log.
class BlameView extends StatefulWidget {
  final RepoController c;
  final String? rev; // null = working tree
  final String path;
  const BlameView({super.key, required this.c, required this.rev, required this.path});

  static Future<void> show(BuildContext context, RepoController c, String? rev, String path) => showDialog(
    context: context,
    builder: (_) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: BlameView(c: c, rev: rev, path: path),
    ),
  );

  @override
  State<BlameView> createState() => _BlameViewState();
}

class _BlameViewState extends State<BlameView> {
  late String? _rev = widget.rev;
  late String _path = widget.path;
  final _history = <(String?, String)>[]; // for "Back"
  List<BlameLine> _lines = [];
  bool _loading = true;
  String? _error;
  String? _focus; // highlighted commit hash
  final _scroll = ScrollController();
  DateTime _oldest = DateTime.now(), _newest = DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final lines = await widget.c.repo.blame(_rev, _path);
      if (!mounted) return;
      final dates = lines.where((l) => !l.commit.isUncommitted).map((l) => l.commit.date).toList()..sort();
      setState(() {
        _lines = lines;
        _oldest = dates.isEmpty ? DateTime.now() : dates.first;
        _newest = dates.isEmpty ? DateTime.now() : dates.last;
        _loading = false;
      });
    } on GitException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  void _goTo(String? rev, String path) {
    _history.add((_rev, _path));
    _rev = rev;
    _path = path;
    _focus = null;
    _load();
  }

  /// Newer commits get a stronger tint in the gutter.
  double _age(BlameCommit c) {
    if (c.isUncommitted) return 1;
    final span = _newest.difference(_oldest).inSeconds;
    if (span <= 0) return 1;
    return c.date.difference(_oldest).inSeconds / span;
  }

  void _showInLog(String hash) {
    Navigator.pop(context);
    widget.c.jumpTo(hash);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final focusCommit = _focus == null ? null : _lines.firstWhere((l) => l.commit.hash == _focus).commit;
    return SizedBox(
      width: 1400,
      height: 900,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            color: scheme.surfaceContainer,
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                if (_history.isNotEmpty)
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () {
                      final (r, pth) = _history.removeLast();
                      _rev = r;
                      _path = pth;
                      _focus = null;
                      _load();
                    },
                  ),
                const Icon(Icons.person_search_outlined, size: 20),
                const SizedBox(width: 8),
                const Text('Blame', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    _path,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(_rev == null ? 'working tree' : _rev!.substring(0, _rev!.length.clamp(0, 10)), style: monoStyle.copyWith(fontSize: 12)),
                ),
                const Spacer(),
                if (_loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: _error != null
                ? Center(
                    child: Text(_error!, style: TextStyle(color: scheme.error)),
                  )
                : SelectionArea(
                    child: Scrollbar(
                      controller: _scroll,
                      child: ListView.builder(
                        controller: _scroll,
                        itemExtent: _lineH,
                        itemCount: _lines.length,
                        itemBuilder: (context, i) => _row(context, i),
                      ),
                    ),
                  ),
          ),
          // Footer: details of the highlighted commit
          if (focusCommit != null) ...[
            const Divider(),
            Container(
              color: scheme.surfaceContainerLow,
              padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
              child: Row(
                children: [
                  Avatar(name: focusCommit.author, email: focusCommit.authorEmail, size: 26),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          focusCommit.summary,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${focusCommit.hash.substring(0, 10)} · ${focusCommit.author} · ${absoluteTime(focusCommit.date)}',
                          style: TextStyle(fontSize: 12, color: scheme.outline),
                        ),
                      ],
                    ),
                  ),
                  if (focusCommit.previous != null)
                    TextButton.icon(
                      onPressed: () => _goTo(focusCommit.previous, focusCommit.previousPath ?? _path),
                      icon: const Icon(Icons.history, size: 18),
                      label: const Text('Blame before this change'),
                    ),
                  if (!focusCommit.isUncommitted)
                    FilledButton.tonalIcon(
                      onPressed: () => _showInLog(focusCommit.hash),
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: const Text('Show in log'),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, int i) {
    final scheme = Theme.of(context).colorScheme;
    final l = _lines[i];
    final first = i == 0 || _lines[i - 1].commit.hash != l.commit.hash;
    final focused = _focus == l.commit.hash;
    final age = _age(l.commit);
    final tint = l.commit.isUncommitted ? const Color(0xFFF2994A) : Color.lerp(scheme.outlineVariant, scheme.primary, age)!;
    final dim = TextStyle(fontSize: 12, color: scheme.outline);

    final gutter = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _focus = focused ? null : l.commit.hash),
      onDoubleTap: l.commit.isUncommitted ? null : () => _showInLog(l.commit.hash),
      onSecondaryTapUp: (d) => showActionMenu(context, d.globalPosition, [
        if (!l.commit.isUncommitted) MenuAction('Show in log', icon: Icons.open_in_new, onTap: () => _showInLog(l.commit.hash)),
        if (l.commit.previous != null)
          MenuAction('Blame before this change', icon: Icons.history, onTap: () => _goTo(l.commit.previous, l.commit.previousPath ?? _path)),
        if (!l.commit.isUncommitted)
          MenuAction('Blame at this commit', icon: Icons.person_search_outlined, onTap: () => _goTo(l.commit.hash, l.commit.filename)),
      ]),
      child: Container(
        width: _gutterW,
        decoration: BoxDecoration(
          color: focused ? scheme.primaryContainer.withValues(alpha: 0.6) : null,
          border: Border(
            left: BorderSide(color: tint.withValues(alpha: 0.35 + 0.65 * age), width: 4),
            top: first && i > 0 ? BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)) : BorderSide.none,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: first
            ? Tooltip(
                message: '${l.commit.summary}\n${l.commit.author} · ${absoluteTime(l.commit.date)}',
                waitDuration: const Duration(milliseconds: 500),
                child: Row(
                  children: [
                    Text(
                      l.commit.isUncommitted ? 'uncommitted' : l.commit.hash.substring(0, 7),
                      style: monoStyle.copyWith(fontSize: 11.5, color: l.commit.isUncommitted ? tint : scheme.primary),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(l.commit.author, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                    ),
                    Text(l.commit.isUncommitted ? '' : relativeTime(l.commit.date), style: dim),
                  ],
                ),
              )
            : null,
      ),
    );

    return Container(
      color: focused ? scheme.primaryContainer.withValues(alpha: 0.25) : null,
      child: Row(
        children: [
          gutter,
          SizedBox(
            width: 52,
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                '${l.lineNo}',
                textAlign: TextAlign.right,
                style: monoStyle.copyWith(fontSize: 11.5, color: scheme.outline),
              ),
            ),
          ),
          Expanded(
            child: Text(l.text.replaceAll('\t', '    '), softWrap: false, overflow: TextOverflow.clip, style: monoStyle),
          ),
        ],
      ),
    );
  }
}
