import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../files/file_browser.dart';
import '../files/file_contents.dart';
import '../files/markdown_file.dart';
import '../repo_controller.dart';
import 'actions.dart';
import 'diff_view.dart';
import 'launch.dart';
import 'markdown_view.dart';
import 'menus.dart';
import 'theme.dart';

/// The main area while the files are shown: the selected file as it is on disk.
class FileView extends StatelessWidget {
  final RepoController c;
  const FileView({super.key, required this.c});

  FileBrowser get _browser => c.browser;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([_browser, c.diffSettings]), builder: _build);

  Widget _build(BuildContext context, Widget? _) {
    final path = _browser.selected;
    if (path == null) return _message(context, 'Select a file');
    final settings = c.diffSettings;
    final canFormat = _browser.canFormat;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 38,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    path,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
                Builder(
                  builder: (button) => IconButton(
                    tooltip: 'File actions: history, blame, open…',
                    icon: const Icon(Icons.more_vert, size: 18),
                    onPressed: () {
                      final box = button.findRenderObject() as RenderBox;
                      showActionMenu(context, box.localToGlobal(box.size.bottomLeft(Offset.zero)), workingFileMenu(RepoActions(context, c), c, path));
                    },
                  ),
                ),
                if (canFormat)
                  IconButton(
                    tooltip: _browser.formatted ? 'Show the source' : 'Show formatted',
                    isSelected: !_browser.formatted,
                    icon: const Icon(Icons.code, size: 18),
                    onPressed: _browser.toggleFormatted,
                  ),
                IconButton(
                  tooltip: settings.syntax ? 'Turn syntax colors off' : 'Turn syntax colors on',
                  isSelected: settings.syntax,
                  icon: const Icon(Icons.palette_outlined, size: 18),
                  selectedIcon: const Icon(Icons.palette, size: 18),
                  onPressed: canFormat && _browser.formatted ? null : () => settings.syntax = !settings.syntax,
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        Expanded(child: _contents(context, path)),
      ],
    );
  }

  Widget _contents(BuildContext context, String path) {
    final contents = _browser.contents;
    if (contents == null) return const SizedBox();
    void open() => RepoActions(context, c).openWorkingFile(path);
    return switch (contents.kind) {
      FileKind.text when contents.text.lines.isEmpty => _message(context, 'Empty file'),
      FileKind.text when _browser.formatted && _browser.canFormat => MarkdownView(
        key: ValueKey(path),
        [for (final l in contents.text.lines) l.text].join('\n'),
        imageFile: (link) {
          final image = linkedPath(path, link);
          return image != null && _browser.tree.paths.contains(image) ? File(p.join(c.repo.path, image)) : null;
        },
        onLink: (link) => _follow(path, link),
      ),
      FileKind.text => DiffView(
        key: ValueKey(path),
        diff: contents.text,
        syntax: c.diffSettings.syntax ? _browser.syntax : null,
        singleFile: true,
      ),
      FileKind.binary => _message(context, 'Binary file', onOpen: open),
      FileKind.tooLarge => _message(context, 'Too large to show here (over ${FileContents.maxBytes ~/ (1024 * 1024)} MB)', onOpen: open),
      FileKind.longLines => _message(context, 'Its lines are too long to show here', onOpen: open),
      FileKind.missing => _message(context, 'Deleted from disk'),
      FileKind.link => _message(context, 'Symbolic link to ${contents.detail}'),
      FileKind.repository => _message(context, 'A submodule, or another repository inside this one'),
      FileKind.unreadable => _message(context, 'Could not read the file: ${contents.detail}'),
    };
  }

  /// Follows [link] in the file at [from]: to another file here, or in the browser.
  void _follow(String from, String link) {
    final path = linkedPath(from, link);
    if (path != null && _browser.tree.paths.contains(path)) {
      _browser.reveal(path);
    } else if (isWebLink(link)) {
      launch(link);
    } else {
      c.onMessage?.call('No such file here: ${path ?? link}', isError: true);
    }
  }

  Widget _message(BuildContext context, String text, {VoidCallback? onOpen}) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: TextStyle(color: Theme.of(context).colorScheme.outline)),
        if (onOpen != null) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: onOpen, icon: const Icon(Icons.open_in_new, size: 16), label: const Text('Open')),
        ],
      ],
    ),
  );
}
