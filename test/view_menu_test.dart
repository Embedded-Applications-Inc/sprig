import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';
import 'package:sprig/ui/theme.dart';
import 'package:sprig/ui/view_menu.dart';

class _FakeController extends RepoController {
  final List<String> calls = [];
  _FakeController() : super(GitRepository(Directory.systemTemp.path)) {
    refs = const [
      GitRef(name: 'main', fullName: 'refs/heads/main', kind: RefKind.localBranch, target: 'a', isCurrent: true),
      GitRef(name: 'feature', fullName: 'refs/heads/feature', kind: RefKind.localBranch, target: 'b'),
      GitRef(name: 'origin/main', fullName: 'refs/remotes/origin/main', kind: RefKind.remoteBranch, target: 'a'),
    ];
    state = const RepoState(currentBranch: 'main', headHash: 'a');
  }

  @override
  Future<void> refresh({bool selectHead = false}) async => calls.add('refresh');
}

void main() {
  testWidgets('view menu switches scope and picks branches', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = _FakeController();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: ListenableBuilder(
              listenable: c,
              builder: (_, _) => BranchViewButton(c: c),
            ),
          ),
        ),
      ),
    );
    expect(find.text('All branches'), findsOneWidget);

    await tester.tap(find.text('All branches'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Current branch'));
    await tester.pumpAndSettle();
    expect(c.scope, LogScope.current);
    expect(c.calls, ['refresh']);

    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First parent only'));
    await tester.pumpAndSettle();
    expect(c.firstParent, isTrue);

    await tester.tap(find.text('Choose branches…'));
    await tester.pumpAndSettle();
    expect(find.text('Show branches'), findsOneWidget);
    await tester.tap(find.text('feature'));
    await tester.pump();
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(c.scope, LogScope.chosen);
    expect(c.chosenRefs, {'refs/heads/main', 'refs/heads/feature'});
    expect(c.scopeLabel, '2 branches');
  });
}
