// The Mermaid package still takes the color scheme of Flutter's own Material library.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter show ColorScheme;
import 'package:material_ui/material_ui.dart';
import 'package:mermaid_core/mermaid_core.dart' show Mermaid;
import 'package:mermaid_flutter/mermaid_flutter.dart';

import 'theme.dart';

/// A Mermaid diagram, made smaller where it is wider than the page, with a button to see it larger. One that can't be
/// drawn is shown as its source, with the reason.
class DiagramView extends StatefulWidget {
  /// Longer ones aren't drawn. A diagram is laid out as a whole, which takes a second at about this length.
  static const maxLength = 10000;

  final String source;

  /// The source as a code block.
  final Widget code;
  const DiagramView({super.key, required this.source, required this.code});

  @override
  State<DiagramView> createState() => _DiagramViewState();
}

class _DiagramViewState extends State<DiagramView> {
  static final _themes = {
    for (final b in Brightness.values)
      b: MaterialMermaidTheme.fromColorScheme(
        flutter.ColorScheme.fromSeed(seedColor: seedColor, brightness: b),
      ).copyWith(fontFamily: 'Recursive'), // The package's own font, so that it looks the same on every computer.
  };

  /// What the diagram was last drawn for.
  Brightness? _brightness;
  RenderScene? _scene;
  String _problem = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The colors are part of the diagram. A change of theme fades in, and says so for every step of that.
    final brightness = Theme.of(context).brightness;
    if (brightness == _brightness) return;
    _brightness = brightness;
    _draw();
  }

  @override
  void didUpdateWidget(DiagramView old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source) _draw();
  }

  void _draw() {
    _scene = null;
    if (widget.source.length > DiagramView.maxLength) {
      _problem = 'it is too large';
      return;
    }
    try {
      _scene = Mermaid(measurer: const FlutterTextMeasurer(), theme: _themes[_brightness]).render(widget.source);
    } catch (e) {
      // Whatever goes wrong in a diagram, the text around it must still show.
      _problem = '$e'.split('\n').first;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scene = _scene;
    final scheme = Theme.of(context).colorScheme;
    if (scene == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          widget.code,
          const SizedBox(height: 4),
          Text(
            'Can\'t draw this diagram: $_problem',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: scheme.error),
          ),
        ],
      );
    }
    return Stack(
      children: [
        // At least as high as the button.
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(fit: BoxFit.scaleDown, child: _picture(scene)),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            tooltip: 'View larger',
            icon: Icon(Icons.zoom_out_map, size: 16, color: scheme.outline),
            onPressed: () => _viewLarger(scene),
          ),
        ),
      ],
    );
  }

  Widget _picture(RenderScene scene) => Semantics(
    image: true,
    label: 'Diagram',
    child: CustomPaint(painter: ScenePainter(scene), size: Size(scene.size.width, scene.size.height)),
  );

  void _viewLarger(RenderScene scene) => showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      backgroundColor: Theme.of(context).colorScheme.surface,
      child: Stack(
        children: [
          // Scroll to zoom, and drag to move.
          InteractiveViewer(
            maxScale: 10,
            child: SizedBox.expand(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: FittedBox(child: _picture(scene)),
              ),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
          ),
        ],
      ),
    ),
  );
}
