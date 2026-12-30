import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/ui/dialogs.dart';

void main() {
  /// Shows a page with a button that runs [op] in the progress dialog, and presses it. The result goes to [onResult].
  Future<void> start(WidgetTester tester, Future<int> Function(void Function(String)) op, void Function(int) onResult) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () async => onResult(await runWithProgress(context, 'Fetch', op)), child: const Text('the page')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('the page'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('closes itself after a success', (tester) async {
    int? result;
    await start(tester, (_) async => 0, (r) => result = r);
    expect(find.text('Fetch — done'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Fetch — done'), findsNothing);
    expect(find.text('the page'), findsOneWidget);
    expect(result, 0);
  });

  // The dialog is still mounted while it fades out, so its timer must not close the page underneath (a black window).
  testWidgets('pressing Close just before it closes itself leaves the page', (tester) async {
    int? result;
    final op = Completer<int>();
    await start(tester, (_) => op.future, (r) => result = r);
    op.complete(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));
    await tester.tap(find.text('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(find.text('Fetch — done'), findsNothing);
    expect(find.text('the page'), findsOneWidget);
    expect(result, 0);
  });

  testWidgets('stays open after a failure', (tester) async {
    int? result;
    await start(tester, (_) async => 1, (r) => result = r);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Fetch — failed'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('the page'), findsOneWidget);
    expect(result, 1);
  });
}
