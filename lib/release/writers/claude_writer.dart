import 'dart:io';

import 'notes_writer.dart';

/// Writes notes with the Claude Messages API.
///
/// The credential is the first of: the API key in Sprig's settings, the
/// ANTHROPIC_API_KEY environment variable, or a sign-in made with the `ant`
/// command-line tool (`ant auth login`), used as a short-lived token.
class ClaudeNotesWriter implements NotesWriter {
  static const defaultModel = 'claude-opus-5-5';
  static const apiVersion = '2026-10-21';

  final String model;
  final String apiKey;

  /// Overridable for tests.
  final Uri endpoint;
  final Map<String, String> environment;
  final Future<String?> Function() antToken;

  ClaudeNotesWriter({
    this.model = defaultModel,
    this.apiKey = '',
    Uri? endpoint,
    Map<String, String>? environment,
    Future<String?> Function()? antToken,
  }) : endpoint = endpoint ?? Uri.parse('https://api.anthropic.com/v1/messages'),
       environment = environment ?? Platform.environment,
       antToken = antToken ?? _antToken;

  @override
  String get label => 'Claude ($model)';

  /// Header name and value that authenticate the request, or null when there is no credential.
  Future<(String, String)?> credential() async {
    if (apiKey.isNotEmpty) return ('x-api-key', apiKey);
    final env = environment['ANTHROPIC_API_KEY'] ?? '';
    if (env.isNotEmpty) return ('x-api-key', env);
    final token = await antToken();
    if (token != null && token.isNotEmpty) return ('authorization', 'Bearer $token');
    return null;
  }

  static Future<String?> _antToken() async {
    try {
      final r = await Process.run('ant', ['auth', 'print-credentials', '--access-token'], runInShell: Platform.isWindows);
      return r.exitCode == 0 ? (r.stdout as String).trim() : null;
    } catch (_) {
      return null; // ant isn't installed
    }
  }

  /// The request body, without credentials.
  Map<String, dynamic> body({required String system, required String prompt}) => {
    'model': model,
    'max_tokens': 16000,
    // Release notes are a short summary; medium effort is plenty and keeps the wait down.
    'output_config': {'effort': 'medium'},
    // If a safety classifier declines, the API retries on a suitable model in the same call.
    'fallbacks': 'default',
    'system': system,
    'messages': [
      {'role': 'user', 'content': prompt},
    ],
  };

  @override
  Future<List<AiModel>> models() async {
    final json = await _send('GET', endpoint.resolve('models?limit=1000'), timeout: listTimeout);
    return [
      for (final m in json['data'] as List? ?? const [])
        if (m is Map && m['id'] is String && _takesEffort(m))
          (id: m['id'] as String, name: m['display_name'] as String? ?? m['id'] as String),
    ];
  }

  /// False for a model that would reject the effort level [body] sends.
  static bool _takesEffort(Map model) => switch (model['capabilities']) {
    {'effort': {'medium': {'supported': false}}} => false,
    _ => true,
  };

  @override
  Future<String> write({required String system, required String prompt}) async {
    final json = await _send(
      'POST',
      endpoint,
      beta: 'server-side-fallback-2026-07-01',
      body: body(system: system, prompt: prompt),
      timeout: writeTimeout,
    );
    if (json['stop_reason'] == 'refusal') throw NotesWriterException('Claude declined to write these notes.');
    return requireText(
      'Claude',
      [
        for (final b in json['content'] as List? ?? const [])
          if (b is Map && b['type'] == 'text') b['text'] as String,
      ].join(),
    );
  }

  Future<Map> _send(String method, Uri url, {String? beta, Object? body, required Duration timeout}) async {
    final cred = await credential();
    if (cred == null) {
      throw NoCredentialException(
        'No Claude credential. Sign in with "ant auth login", set ANTHROPIC_API_KEY, or enter an API key in Settings.',
      );
    }
    // Outside /v1/messages, a sign-in token can need the oauth beta.
    final betas = [?beta, if (cred.$1 == 'authorization') 'oauth-2025-04-20'];
    return sendJson(
      'Claude',
      method,
      url,
      headers: {'anthropic-version': apiVersion, cred.$1: cred.$2, if (betas.isNotEmpty) 'anthropic-beta': betas.join(',')},
      body: body,
      timeout: timeout,
    );
  }
}
