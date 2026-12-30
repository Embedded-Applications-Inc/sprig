import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/ui/commit_list.dart';

void main() {
  const main = GitRef(name: 'main', fullName: 'refs/heads/main', kind: RefKind.localBranch, target: 'a', upstream: 'origin/main');

  Future<void> show(WidgetTester tester, RefBadge badge) => tester.pumpWidget(MaterialApp(home: Center(child: badge)));

  testWidgets('the tooltip of a branch in sync explains the cloud icon', (tester) async {
    await show(tester, RefBadge(ref: main, syncedWith: 'origin/main', onMenu: (_) {}));
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    expect(find.byTooltip('refs/heads/main\nIn sync with origin/main, as of the last fetch'), findsOneWidget);
  });

  testWidgets('a branch that is not in sync has neither', (tester) async {
    await show(tester, RefBadge(ref: main, onMenu: (_) {}));
    expect(find.byIcon(Icons.cloud_done_outlined), findsNothing);
    expect(find.byTooltip('refs/heads/main'), findsOneWidget);
  });
}
