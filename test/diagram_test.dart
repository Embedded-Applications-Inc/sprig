import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:sprig/ui/diagram_view.dart';
import 'package:sprig/ui/markdown_view.dart';
import 'package:sprig/ui/theme.dart';

void main() {
  Future<void> show(WidgetTester tester, String text, {Brightness brightness = Brightness.dark}) async {
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(brightness),
        home: Scaffold(body: SingleChildScrollView(child: MarkdownText(text))),
      ),
    );
    await tester.pumpAndSettle();
  }

  String block(String source, {String kind = 'mermaid'}) => 'before\n\n```$kind\n$source\n```\n\nafter';
  final picture = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ScenePainter);
  ScenePainter painter(WidgetTester tester) => tester.widget<CustomPaint>(picture).painter! as ScenePainter;

  testWidgets('a mermaid block is drawn, any other code is not', (tester) async {
    await show(tester, block('flowchart TD\n  A --> B'));
    expect(picture, findsOneWidget);
    expect(find.textContaining('flowchart'), findsNothing);
    expect(find.bySemanticsLabel('Diagram'), findsOneWidget);
    await show(tester, block('flowchart TD\n  A --> B', kind: 'text'));
    expect(picture, findsNothing);
    expect(find.textContaining('flowchart'), findsOneWidget);
  });

  testWidgets('a diagram in a list item is drawn too', (tester) async {
    await show(tester, '- step\n\n  ```mermaid\n  sequenceDiagram\n    A->>B: hello\n  ```\n');
    expect(picture, findsOneWidget);
  });

  testWidgets('a wide diagram is made to fit, and can be seen larger', (tester) async {
    await show(tester, block('flowchart LR\n${[for (var i = 0; i < 12; i++) '  N$i[Step number $i] --> N${i + 1}'].join('\n')}'));
    final box = tester.renderObject<RenderBox>(picture);
    expect(box.size.width, greaterThan(1200));
    expect(box.localToGlobal(Offset(box.size.width, 0)).dx, lessThanOrEqualTo(600));

    await tester.tap(find.byTooltip('View larger'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(picture, findsNWidgets(2));
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one that cannot be drawn is shown as code with the reason, and the text around it stays', (tester) async {
    for (final (source, reason) in [
      ('flowchart TD\n  A -->', 'line 2'),
      ('nonsense', 'Unrecognized'),
      ('flowchart TD\n${'  A --> B\n' * 1500}', 'too large'),
    ]) {
      expect(source.length > DiagramView.maxLength, reason == 'too large');
      await show(tester, block(source));
      expect(picture, findsNothing, reason: reason);
      expect(find.textContaining(source.split('\n').first), findsOneWidget, reason: reason);
      expect(find.textContaining(reason), findsOneWidget, reason: reason);
      expect(find.text('before'), findsOneWidget);
      expect(find.text('after'), findsOneWidget);
    }
  });

  testWidgets('it is drawn again for an edit and for another theme', (tester) async {
    await show(tester, block('flowchart TD\n  A --> B'));
    final first = painter(tester).scene;
    await show(tester, block('flowchart TD\n  A --> B'));
    expect(painter(tester).scene, same(first));
    await show(tester, block('flowchart TD\n  A --> C'));
    final edited = painter(tester).scene;
    expect(edited, isNot(same(first)));
    await show(tester, block('flowchart TD\n  A --> C'), brightness: Brightness.light);
    final light = painter(tester).scene;
    expect(light, isNot(same(edited)));
    // Another change of the theme, such as each step of its fading in, doesn't draw it again.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light).copyWith(dividerColor: Colors.red),
        home: Scaffold(
          body: SingleChildScrollView(child: MarkdownText(block('flowchart TD\n  A --> C'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(painter(tester).scene, same(light));
  });
}
