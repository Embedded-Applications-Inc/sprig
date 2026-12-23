import 'dart:io';

import 'notes_writer.dart';

/// Writes notes with OpenAI's Responses API, the models behind ChatGPT.
///
/// The key is the one in Sprig's settings, else the OPENAI_API_KEY environment variable.
class OpenAiNotesWriter implements NotesWriter {
  static const defaultModel = 'gpt-6.2-sol';

  final String model;
  final String apiKey;

  /// Overridable for tests.
  final Uri base;
  final Map<String, String> environment;

  OpenAiNotesWriter({this.model = defaultModel, this.apiKey = '', Uri? base, Map<String, String>? environment})
    : base = base ?? Uri.parse('https://api.openai.com/v1/'),
      environment = environment ?? Platform.environment;

  @override
  String get label => 'ChatGPT ($model)';

  Map<String, String> get _headers => {
    'authorization': 'Bearer ${requireKey('OpenAI', apiKey, environment, const ['OPENAI_API_KEY'])}',
  };

  /// OpenAI lists every model it has and doesn't say what each is for, so the
  /// ones that don't write text are told by their names.
  static final _writesText = RegExp(r'^(gpt-|chatgpt-|o\d)');
  static final _otherUse = RegExp('image|audio|realtime|live|transcri|tts|whisper|translate|search|instruct');

  @override
  Future<List<AiModel>> models() async {
    final json = await sendJson('OpenAI', 'GET', base.resolve('models'), headers: _headers, timeout: listTimeout);
    return [
      for (final m in json['data'] as List? ?? const [])
        if (m case {'id': final String id} when _writesText.hasMatch(id) && !_otherUse.hasMatch(id)) (id: id, name: id),
    ];
  }

  @override
  Future<String> write({required String system, required String prompt}) async {
    final json = await sendJson(
      'OpenAI',
      'POST',
      base.resolve('responses'),
      headers: _headers,
      // OpenAI keeps responses unless told not to.
      body: {'model': model, 'instructions': system, 'input': prompt, 'store': false},
      timeout: writeTimeout,
    );
    final parts = [
      for (final item in json['output'] as List? ?? const [])
        if (item case {'type': 'message', 'content': final List content}) ...content.whereType<Map>(),
    ];
    if (parts.any((p) => p['type'] == 'refusal')) throw NotesWriterException('ChatGPT declined to write these notes.');
    return requireText(
      'ChatGPT',
      [
        for (final p in parts)
          if (p case {'type': 'output_text', 'text': final String text}) text,
      ].join(),
    );
  }
}
