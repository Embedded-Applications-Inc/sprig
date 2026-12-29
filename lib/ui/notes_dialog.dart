import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../notes/markdown_blocks.dart';
import '../notes/notes_file.dart';
import '../repo_controller.dart';
import 'dialogs.dart';
import 'markdown_lite.dart';
import 'theme.dart';

/// The piece of the notes being edited: the text from [start] to [end], or with [isNew] one to insert at [start],
/// [before] separating it from what is there.
class _Edit {
  final int start, end;
  final bool isNew;
  final String before;
  final TextEditingController text;
  final FocusNode focus = FocusNode();

  _Edit.of(MarkdownBlock b) : start = b.start, end = b.end, isNew = false, before = '', text = _atEnd(b.source);
  _Edit.insert(int at, this.before, String marker) : start = at, end = at, isNew = true, text = _atEnd(marker);

  static TextEditingController _atEnd(String s) =>
      TextEditingController.fromValue(TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length)));

  void dispose() {
    text.dispose();
    focus.dispose();
  }
}

/// Shows and edits the repository's TODO.md. Clicking a heading, list item or paragraph edits its Markdown in place;
/// only that piece is laid out again on a key press, so long files stay quick. Every finished edit is saved.
class NotesDialog extends StatefulWidget {
  final RepoController c;
  const NotesDialog({super.key, required this.c});

  static Future<void> show(BuildContext context, RepoController c) => showDialog(
    context: context,
    builder: (_) => NotesDialog(c: c),
  );

  @override
  State<NotesDialog> createState() => _NotesDialogState();
}

class _NotesDialogState extends State<NotesDialog> {
  late final NotesFile _file = NotesFile(widget.c.repo.path);
  String _text = '';
  List<MarkdownBlock> _blocks = const [];

  /// The texts before each change made here, for Undo.
  final _undo = <String>[];
  _Edit? _edit;

  /// The whole file as plain text, while it is edited that way.
  TextEditingController? _source;

  /// Why the file can't be shown.
  String? _unreadable;

  /// Why the latest text isn't in the file; null when it is.
  String? _unsaved;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _load();
    widget.c.addListener(_reloadIfIdle);
  }

  @override
  void dispose() {
    widget.c.removeListener(_reloadIfIdle);
    _edit?.dispose();
    _source?.dispose();
    super.dispose();
  }

  void _load() {
    try {
      final text = _file.read();
      if (text != _text) _undo.clear();
      _setText(text);
      _unreadable = null;
    } on FormatException {
      _unreadable = '${_file.name} isn\'t UTF-8 text, so Sprig can\'t edit it.';
    } on FileSystemException catch (e) {
      _unreadable = 'Can\'t read ${_file.name}: ${e.osError?.message ?? e.message}';
    }
    _unsaved = null;
  }

  void _setText(String text) {
    _text = text;
    _blocks = splitBlocks(text);
  }

  /// The controller refreshes when the window gets the focus back, which is when another program may have changed the file.
  void _reloadIfIdle() {
    if (widget.c.loading || _edit != null || _source != null || _unsaved != null) return;
    setState(_load);
  }

  /// Makes [text] the notes and saves them.
  void _change(String text) {
    if (text == _text) return;
    _undo.add(_text);
    setState(() => _setText(text));
    _save();
  }

  void _save({bool overwrite = false}) {
    String? problem;
    try {
      _file.save(_text, overwrite: overwrite);
      _saved = true;
    } on NotesChangedException {
      problem = '${_file.name} was changed by another program, so your latest changes aren\'t saved.';
    } on FileSystemException catch (e) {
      problem = 'Can\'t save ${_file.name}: ${e.osError?.message ?? e.message}';
    }
    setState(() => _unsaved = problem);
  }

  void _open(_Edit e) {
    setState(() => _edit = e);
    e.focus.onKeyEvent = (_, event) => _onKey(e, event);
    // Leaving the field finishes the edit, but switching to another window and back doesn't.
    e.focus.addListener(() {
      final state = WidgetsBinding.instance.lifecycleState;
      if (!e.focus.hasFocus && _edit == e && (state == null || state == AppLifecycleState.resumed)) _finishEdit();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_edit == e) e.focus.requestFocus();
    });
  }

  void _closeEdit() {
    final e = _edit;
    if (e == null) return;
    setState(() => _edit = null);
    // The field is on screen until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => e.dispose());
  }

  /// Puts the edited piece into the notes. One left blank is removed, or not added.
  void _finishEdit() {
    final e = _edit;
    if (e == null) return;
    final source = e.text.text.replaceFirst(RegExp(r'\n+$'), '');
    _closeEdit();
    if (!isBlankBlock(source)) {
      _change(_text.replaceRange(e.start, e.end, '${e.before}$source${_text.isEmpty ? '\n' : ''}'));
    } else if (!e.isNew) {
      _change(removeBlock(_text, e.start, e.end));
    }
  }

  /// Runs [action] on the piece [b] after finishing the current edit, which may move it.
  void _on(MarkdownBlock b, void Function(MarkdownBlock b) action) {
    final e = _edit;
    final length = _text.length;
    _finishEdit();
    final start = e != null && b.start >= e.end ? b.start + _text.length - length : b.start;
    final now = _blocks.where((n) => n.start == start).firstOrNull;
    if (now != null) action(now);
  }

  KeyEventResult _onKey(_Edit e, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
    final keys = HardwareKeyboard.instance;
    // While an input method is composing, the keys are its own.
    if (e.text.value.isComposingRangeValid) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _closeEdit();
    } else if (enter && keys.isControlPressed) {
      _finishEdit();
    } else if (enter && !keys.isShiftPressed && itemLine.hasMatch(e.text.text.split('\n').first)) {
      // A held key must not add item after item.
      if (event is KeyDownEvent) _nextItem(e);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Enter in a list item: finishes it and starts the one below.
  void _nextItem(_Edit e) {
    final blank = isBlankBlock(e.text.text);
    final start = e.start + e.before.length;
    _finishEdit();
    if (blank) return;
    final at = _blocks.indexWhere((b) => b.start == start);
    if (at >= 0) _open(_Edit.insert(endOfItem(_blocks, at), '\n', nextItemMarker(_blocks[at].item!)));
  }

  /// Adds an item at the end, in the last list if the notes end with one.
  void _addItem() {
    _finishEdit();
    final last = _blocks.lastOrNull;
    final item = last?.item;
    _open(_Edit.insert(last?.end ?? 0, last == null ? '' : (item == null ? '\n\n' : '\n'), item == null ? '- [ ] ' : nextItemMarker(item)));
  }

  void _undoLast() {
    _closeEdit();
    if (_undo.isEmpty) return;
    setState(() => _setText(_undo.removeLast()));
    _save();
  }

  void _editSource() {
    _finishEdit();
    setState(() => _source = TextEditingController(text: _text));
  }

  void _finishSource() {
    final source = _source;
    if (source == null) return;
    setState(() => _source = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => source.dispose());
    _change(source.text);
  }

  Future<void> _close() async {
    _finishEdit();
    _finishSource();
    if (_unsaved != null) {
      final discard = await confirm(context, 'Close without saving?', '$_unsaved Closing discards them.', action: 'Discard', danger: true);
      if (!discard || !mounted) return;
    }
    Navigator.pop(context);
    if (_saved) widget.c.refresh();
  }

  Widget _editor(_Edit e) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: TextField(
      key: ObjectKey(e),
      controller: e.text,
      focusNode: e.focus,
      maxLines: null,
      style: monoStyle.copyWith(fontSize: 13),
      // The click may be on another piece, which finishes this one itself once it knows where that piece moves to.
      onTapOutside: (_) {},
    ),
  );

  Widget _view(MarkdownBlock b) => InkWell(
    borderRadius: BorderRadius.circular(6),
    onTap: () => _on(b, (b) => _open(_Edit.of(b))),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 0),
      child: MarkdownLite(b.source, onCheck: () => _on(b, (b) => _change(toggleCheck(_text, b)))),
    ),
  );

  Widget _formatted(ColorScheme scheme) {
    final e = _edit;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finishEdit,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(right: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_blocks.isEmpty && e == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 10),
                child: Text(
                  _file.exists ? '${_file.name} is empty.' : 'This repository has no ${_file.name} yet. Adding an item creates it.',
                  style: TextStyle(color: scheme.outline),
                ),
              ),
            if (_blocks.isEmpty && e != null) _editor(e),
            for (final b in _blocks) ...[
              if (e != null && !e.isNew && e.start == b.start) _editor(e) else _view(b),
              if (e != null && e.isNew && e.start == b.end) _editor(e),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(onPressed: _addItem, icon: const Icon(Icons.add, size: 18), label: const Text('Add item')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(ColorScheme scheme) {
    if (_unreadable != null) return SelectableText(_unreadable!, style: TextStyle(color: scheme.error));
    final source = _source;
    if (source == null) return Material(type: MaterialType.transparency, child: _formatted(scheme));
    return TextField(
      controller: source,
      autofocus: true,
      expands: true,
      maxLines: null,
      textAlignVertical: TextAlignVertical.top,
      style: monoStyle.copyWith(fontSize: 13),
    );
  }

  Widget _problemBanner(ColorScheme scheme) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
    decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
    child: Row(
      children: [
        Expanded(
          child: Text(_unsaved!, style: TextStyle(color: scheme.onErrorContainer)),
        ),
        TextButton(onPressed: () => setState(_load), child: const Text('Reload the file')),
        TextButton(onPressed: () => _save(overwrite: true), child: const Text('Save mine')),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final asSource = _source != null;
    return PopScope(
      // Escape and a click outside the window finish the edit too.
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _close();
      },
      child: AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
        title: Row(
          children: [
            const Icon(Icons.sticky_note_2_outlined),
            const SizedBox(width: 10),
            Expanded(child: Text(_file.name, overflow: TextOverflow.ellipsis)),
            IconButton(tooltip: 'Undo the last change', onPressed: _undo.isEmpty || asSource ? null : _undoLast, icon: const Icon(Icons.undo)),
            IconButton(
              tooltip: asSource ? 'Show formatted' : 'Edit the whole file as text',
              isSelected: asSource,
              onPressed: _unreadable != null ? null : (asSource ? _finishSource : _editSource),
              icon: const Icon(Icons.code),
            ),
          ],
        ),
        content: SizedBox(
          width: 720,
          height: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_unsaved != null) _problemBanner(scheme),
              Expanded(child: _content(scheme)),
            ],
          ),
        ),
        actions: [FilledButton(onPressed: _close, child: const Text('Close'))],
      ),
    );
  }
}
