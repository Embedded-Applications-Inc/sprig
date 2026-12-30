import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprig/release/ai.dart';
import 'package:sprig/ui/settings_dialog.dart';
import 'package:sprig/ui/theme.dart';

/// Answers for the key "good", fails for any other, and has no other credential to use.
/// As Ollama, answers without a key.
class _FakeWriter implements NotesWriter {
  final String provider;
  final String key;
  final Future<void>? gate;
  _FakeWriter(this.provider, this.key, this.gate);

  @override
  String get label => 'Fake';

  @override
  Future<List<AiModel>> models() async {
    await gate;
    if (key.isEmpty && provider != 'ollama') throw NoCredentialException('No credential');
    if (provider == 'ollama') return const [(id: 'llama4:latest', name: 'llama4:latest'), (id: 'qwen4', name: 'qwen4')];
    if (key != 'good') throw NotesWriterException('Rejected "$key"');
    return const [(id: 'claude-opus-5-5', name: 'Claude Opus 5.5'), (id: 'claude-sonnet-5-6', name: 'Claude Sonnet 5.6')];
  }

  @override
  Future<String> write({required String system, required String prompt}) => throw UnimplementedError();
}

/// Settings → Release notes AI: testing the API key and choosing a model.
void main() {
  late SharedPreferences prefs;
  late List<String> tested;

  /// Replies wait for this when it is set.
  Completer<void>? gate;

  Future<void> open(WidgetTester tester, {Map<String, Object> saved = const {}}) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(saved);
    prefs = await SharedPreferences.getInstance();
    tested = [];
    gate = null;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showSettingsDialog(
              context,
              sidebarMaxRows: 15,
              prefs: prefs,
              writerFor: (s) {
                if (!s.enabled) return null;
                tested.add(s.access);
                return _FakeWriter(s.provider, s.access, gate?.future);
              },
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  const claude = {'aiProvider': 'claude', 'aiApiKey': 'good'};
  final keyField = find.widgetWithText(TextField, 'API key (optional)');
  final modelMenu = find.byType(DropdownButtonFormField<String>).last;

  Future<void> press(WidgetTester tester, String button) async {
    await tester.tap(find.text(button));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String provider) async {
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(provider).last);
    await tester.pumpAndSettle();
  }

  testWidgets('tests a key once typing pauses, then saves the model picked from its list', (tester) async {
    await open(tester);
    expect(tested, isEmpty, reason: 'nothing is sent while AI drafts are off');
    await choose(tester, 'Claude (Anthropic)');

    final prompt = find.text('Enter an API key to test it and list its models.');
    expect(prompt, findsOneWidget);
    final scheme = Theme.of(tester.element(prompt)).colorScheme;
    expect(tester.widget<EditableText>(prompt).style.color, isNot(scheme.error), reason: 'nothing has gone wrong yet');

    await tester.enterText(keyField, 'go');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(keyField, 'good');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tested, ['', 'good']);
    expect(find.text('The key works: 2 models available.'), findsOneWidget);
    expect(find.text('Default: Claude Opus 5.5'), findsOneWidget);

    await tester.tap(modelMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude Sonnet 5.6').last);
    await tester.pumpAndSettle();
    await press(tester, 'Save');
    expect(find.text('Settings'), findsNothing);
    final s = AiSettings.load(prefs);
    expect((s.provider, s.access, s.model), ('claude', 'good', 'claude-sonnet-5-6'));
  });

  testWidgets('Save tests a new key first, and only keeps a failing one when asked again', (tester) async {
    await open(tester, saved: claude);
    await tester.enterText(keyField, 'bad');
    await press(tester, 'Save');
    expect(find.text('Rejected "bad"'), findsOneWidget);
    expect(AiSettings.load(prefs).access, 'good');

    await press(tester, 'Save anyway');
    expect(find.text('Settings'), findsNothing);
    expect(AiSettings.load(prefs).access, 'bad');
  });

  testWidgets('a failing key that was already saved does not hold up other settings', (tester) async {
    await open(tester, saved: {...claude, 'aiApiKey': 'expired'});
    expect(find.text('Rejected "expired"'), findsOneWidget);
    await press(tester, 'Save');
    expect(find.text('Settings'), findsNothing);
  });

  testWidgets('ignores the reply about a key that has since been changed', (tester) async {
    await open(tester, saved: claude);
    final slow = gate = Completer<void>();
    await tester.tap(find.text('Test'));
    await tester.pump();
    expect(find.text('Testing…'), findsOneWidget);
    gate = null;
    await tester.enterText(keyField, 'bad');
    await tester.pump(const Duration(seconds: 1));
    slow.complete();
    await tester.pumpAndSettle();
    expect(find.text('Rejected "bad"'), findsOneWidget);
    expect(find.textContaining('works'), findsNothing);
  });

  testWidgets('keeps a saved model that the key no longer lists', (tester) async {
    await open(tester, saved: {...claude, 'aiModel': 'claude-old'});
    expect(find.text('claude-old (not in the list)'), findsOneWidget);
    await press(tester, 'Save');
    expect(AiSettings.load(prefs).model, 'claude-old');
  });

  testWidgets('each provider keeps its own key and model', (tester) async {
    await open(tester, saved: {...claude, 'aiModel': 'claude-sonnet-5-6'});
    await choose(tester, 'ChatGPT (OpenAI)');
    expect(find.text('Enter an API key to test it and list its models.'), findsOneWidget);
    await tester.enterText(keyField, 'good');
    await tester.pump(const Duration(seconds: 1));
    await choose(tester, 'Claude (Anthropic)');
    expect(find.text('Claude Sonnet 5.6'), findsOneWidget);
    await choose(tester, 'Gemini (Google)');
    expect(find.textContaining('free tier'), findsOneWidget);
    await tester.enterText(keyField, 'good');
    await tester.pump();
    await press(tester, 'Save');

    expect(AiSettings.load(prefs).provider, 'gemini');
    AiSettings of(String id) => AiSettings.load(prefs, provider: id);
    expect((of('claude').access, of('claude').model), ('good', 'claude-sonnet-5-6'));
    expect((of('openai').access, of('openai').model), ('good', ''));
    expect((of('gemini').access, of('gemini').model), ('good', ''));
  });

  testWidgets('Ollama asks for an address, and starts with the first installed model', (tester) async {
    await open(tester, saved: claude);
    await choose(tester, 'Ollama (your own server)');
    final address = find.widgetWithText(TextField, 'Server address (optional)');
    expect(tester.widget<TextField>(address).obscureText, isFalse);
    expect(tester.widget<TextField>(address).controller!.text, isEmpty, reason: 'the Claude key must not be sent to a server');
    expect(tested.last, '');
    expect(find.text('Connected: 2 models available.'), findsOneWidget);
    expect(find.text('llama4:latest'), findsOneWidget);
    await press(tester, 'Save');
    expect(AiSettings.load(prefs).effectiveModel, 'llama4:latest');
    expect(AiSettings.load(prefs, provider: 'claude').access, 'good');
  });

  testWidgets('turning AI drafts off keeps the keys', (tester) async {
    await open(tester, saved: claude);
    await choose(tester, 'None');
    await press(tester, 'Save');
    expect(AiSettings.load(prefs).writer(), isNull);
    expect(AiSettings.load(prefs, provider: 'claude').access, 'good');
  });
}
