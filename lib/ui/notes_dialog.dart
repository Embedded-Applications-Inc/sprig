import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../notes/markdown_blocks.dart';
import '../notes/notes_file.dart';
import '../repo_controller.dart';
import 'dialogs.dart';
import 'markdown_view.dart';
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

/// Shows and edits the repository's TODO.md, or a file elsewhere that was chosen for it. Clicking a heading, list item or paragraph edits its Markdown in place;
/// only that piece is laid out again on a key press, so long files stay quick. Every finished edit is saved.
class NotesDialog extends StatefulWidget {
  final RepoController c;
  final SharedPreferences prefs;
  const NotesDialog({super.key, required this.c, required this.prefs});

  static Future<void> show(BuildContext context, RepoController c) async {
    final prefs = await SharedPreferences.getInstance();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => NotesDialog(c: c, prefs: prefs),
    );
  }

  @override
  State<NotesDialog> createState() => _NotesDialogState();
}

class _NotesDialogState extends State<NotesDialog> {
  late NotesFile _file;

  /// The notes of a folder above the repository, offered while it has none of its own.
  String? _above;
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
    _openFile();
    widget.c.addListener(_reloadIfIdle);
  }

  @override
  void dispose() {
    widget.c.removeListener(_reloadIfIdle);
    _edit?.dispose();
    _source?.dispose();
    super.dispose();
  }

  /// Where this computer keeps which file was chosen for the repository; its own TODO.md if there is none.
  String get _chosenKey => 'notesFile:${widget.c.repo.path}';
  String? get _chosen => widget.prefs.getString(_chosenKey);

  void _openFile() {
    final chosen = _chosen;
    _file = chosen == null ? NotesFile.of(widget.c.repo.path) : NotesFile(chosen);
    _undo.clear();
    _setText('');
    _load();
    _above = chosen == null && !_file.exists ? NotesFile.findAbove(widget.c.repo.path) : null;
  }

  /// Shows the notes in the file [path] from now on, or the repository's own if null.
  void _use(String? path) {
    _finishEdit();
    _finishSource();
    // The banner asks what to do with changes that couldn't be saved.
    if (_unsaved != null) return;
    if (path == null || p.equals(path, NotesFile.of(widget.c.repo.path).path)) {
      widget.prefs.remove(_chosenKey);
    } else {
      widget.prefs.setString(_chosenKey, path);
    }
    setState(_openFile);
  }

  Future<void> _chooseFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Markdown', extensions: ['md', 'markdown']),
        XTypeGroup(label: 'All files'),
      ],
      initialDirectory: p.dirname(_above ?? _file.path),
      confirmButtonText: 'Use for notes',
    );
    if (file != null && mounted) _use(file.path);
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
      padding: EdgeInsets.fromLTRB(6 + b.indent * 7, 2, 6, 3),
      child: MarkdownText(b.alone, onCheck: () => _on(b, (b) => _change(toggleCheck(_text, b)))),
    ),
  );

  Widget _emptyHint(ColorScheme scheme) {
    final above = _above;
    final String hint;
    if (_file.exists) {
      hint = '${_file.name} is empty.';
    } else if (_chosen != null) {
      hint = 'There is no file at ${_file.path}. Adding an item creates it.';
    } else {
      hint = 'This repository has no ${_file.name} yet. Adding an item creates it.';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(hint, style: TextStyle(color: scheme.outline)),
          if (above != null) ...[
            const SizedBox(height: 14),
            Text('A folder above it has notes:\n$above'),
            const SizedBox(height: 8),
            FilledButton.tonal(onPressed: () => _use(above), child: const Text('Use this file')),
          ],
        ],
      ),
    );
  }

  Widget _title(ColorScheme scheme) {
    final asSource = _source != null;
    return Row(
      children: [
        const Icon(Icons.sticky_note_2_outlined),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_file.name, overflow: TextOverflow.ellipsis),
              if (_chosen != null)
                Tooltip(
                  message: _file.path,
                  child: Text(
                    'in ${p.dirname(_file.path)}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: scheme.outline),
                  ),
                ),
            ],
          ),
        ),
        IconButton(tooltip: 'Undo the last change', onPressed: _undo.isEmpty || asSource ? null : _undoLast, icon: const Icon(Icons.undo)),
        IconButton(
          tooltip: asSource ? 'Show formatted' : 'Edit the whole file as text',
          isSelected: asSource,
          onPressed: _unreadable != null ? null : (asSource ? _finishSource : _editSource),
          icon: const Icon(Icons.code),
        ),
        PopupMenuButton<VoidCallback>(
          tooltip: 'Which file to use',
          icon: const Icon(Icons.folder_open),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(value: _chooseFile, child: const Text('Choose file…')),
            PopupMenuItem(value: () => _use(null), enabled: _chosen != null, child: const Text('Use this repository\'s own TODO.md')),
          ],
        ),
      ],
    );
  }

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
            if (_blocks.isEmpty && e == null) _emptyHint(scheme),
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
    return PopScope(
      // Escape and a click outside the window finish the edit too.
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _close();
      },
      child: AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
        title: _title(scheme),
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
