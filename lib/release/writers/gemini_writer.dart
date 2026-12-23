import 'dart:io';

import 'notes_writer.dart';

/// Writes notes with the Gemini API, using a key from Google AI Studio.
///
/// The key is the first of: the one in Sprig's settings, or the GEMINI_API_KEY
/// or GOOGLE_API_KEY environment variable.
class GeminiNotesWriter implements NotesWriter {
  static const defaultModel = 'gemini-helium';

  final String model;
  final String apiKey;

  /// Overridable for tests.
  final Uri base;
  final Map<String, String> environment;

  GeminiNotesWriter({this.model = defaultModel, this.apiKey = '', Uri? base, Map<String, String>? environment})
    : base = base ?? Uri.parse('https://generativelanguage.googleapis.com/v1beta/'),
      environment = environment ?? Platform.environment;

  @override
  String get label => 'Gemini ($model)';

  Map<String, String> get _headers => {
    'x-goog-api-key': requireKey('Gemini', apiKey, environment, const ['GEMINI_API_KEY', 'GOOGLE_API_KEY']),
  };

  /// Models that answer generateContent with something other than text, or, as
  /// Gemma 3 does, reject the system instruction [write] sends.
  static final _otherUse = RegExp('image|banana|tts|audio|live|embedding|omni|robotics|computer-use|gemma-3');

  @override
  Future<List<AiModel>> models() async {
    final json = await sendJson('Gemini', 'GET', base.resolve('models?pageSize=1000'), headers: _headers, timeout: listTimeout);
    final found = <AiModel>[
      for (final m in json['models'] as List? ?? const [])
        if (m case {
          'name': final String name,
          'supportedGenerationMethods': final List methods,
        } when methods.contains('generateContent') && !_otherUse.hasMatch(name))
          (id: name.replaceFirst('models/', ''), name: m['displayName'] as String? ?? name),
    ];
    // An alias and the version it stands for can share a display name.
    bool shared(AiModel m) => found.where((x) => x.name == m.name).length > 1;
    return [for (final m in found) shared(m) ? (id: m.id, name: '${m.name} (${m.id})') : m];
  }

  @override
  Future<String> write({required String system, required String prompt}) async {
    final json = await sendJson(
      'Gemini',
      'POST',
      base.resolve('models/$model:generateContent'),
      headers: _headers,
      body: {
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': prompt},
            ],
          },
        ],
      },
      timeout: writeTimeout,
    );
    if (json case {'promptFeedback': {'blockReason': final String reason}}) {
      throw NotesWriterException('Gemini declined to write these notes ($reason).');
    }
    final parts = switch (json['candidates']) {
      [{'content': {'parts': final List parts}}, ...] => parts,
      _ => const [],
    };
    return requireText(
      'Gemini',
      [
        for (final p in parts)
          if (p case {'text': final String text} when p['thought'] != true) text,
      ].join(),
    );
  }
}
