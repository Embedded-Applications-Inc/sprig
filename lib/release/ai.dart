import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Which AI writes release notes drafts, kept in Sprig's settings on this machine.
class AiSettings {
  /// An id from [providers], or "none".
  final String provider;
  final String model;

  /// An API key typed into Sprig's settings; empty means look elsewhere
  /// (see [ClaudeNotesWriter]). Stored unencrypted in Sprig's settings file.
  final String apiKey;

  const AiSettings({this.provider = 'none', this.model = '', this.apiKey = ''});

  static const none = 'none';

  /// Providers Sprig can use, id → display name. Add a [NotesWriter] for each new one.
  static const providers = {'claude': 'Claude (Anthropic)'};

  static const defaultModels = {'claude': ClaudeNotesWriter.defaultModel};

  bool get enabled => providers.containsKey(provider);
  String get effectiveModel => model.trim().isNotEmpty ? model.trim() : (defaultModels[provider] ?? '');

  static AiSettings load(SharedPreferences prefs) => AiSettings(
    provider: prefs.getString('aiProvider') ?? none,
    model: prefs.getString('aiModel') ?? '',
    apiKey: prefs.getString('aiApiKey') ?? '',
  );

  Future<void> save(SharedPreferences prefs) async {
    await prefs.setString('aiProvider', provider);
    await prefs.setString('aiModel', model.trim());
    if (apiKey.trim().isEmpty) {
      await prefs.remove('aiApiKey');
    } else {
      await prefs.setString('aiApiKey', apiKey.trim());
    }
  }

  /// The writer for the chosen provider, or null when AI drafting is off.
  NotesWriter? writer() => switch (provider) {
    'claude' => ClaudeNotesWriter(model: effectiveModel, apiKey: apiKey.trim()),
    _ => null,
  };
}

/// Something that turns a prompt into release notes text.
abstract class NotesWriter {
  /// Shown in the UI, "Claude Opus 5.5" or similar.
  String get label;

  /// Returns Markdown. Throws [NotesWriterException] with a message fit to show.
  Future<String> write({required String system, required String prompt});
}

class NotesWriterException implements Exception {
  final String message;
  NotesWriterException(this.message);
  @override
  String toString() => message;
}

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
  Future<String> write({required String system, required String prompt}) async {
    final cred = await credential();
    if (cred == null) {
      throw NotesWriterException(
        'No Claude credential. Sign in with "ant auth login", set ANTHROPIC_API_KEY, or enter an API key in Settings.',
      );
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(endpoint);
      req.headers
        ..set('content-type', 'application/json')
        ..set('anthropic-version', apiVersion)
        ..set('anthropic-beta', 'server-side-fallback-2026-07-01')
        ..set(cred.$1, cred.$2);
      req.add(utf8.encode(jsonEncode(body(system: system, prompt: prompt))));
      final res = await req.close().timeout(const Duration(minutes: 5));
      final text = await res.transform(utf8.decoder).join();
      Object? json;
      try {
        json = jsonDecode(text);
      } on FormatException {
        json = null;
      }
      if (res.statusCode != 200) {
        final err = json is Map && json['error'] is Map ? (json['error'] as Map)['message'] : null;
        throw NotesWriterException('Claude returned ${res.statusCode}${err == null ? '' : ': $err'}');
      }
      if (json is! Map) throw NotesWriterException('Claude sent a reply Sprig could not read');
      if (json['stop_reason'] == 'refusal') throw NotesWriterException('Claude declined to write these notes.');
      final out = [
        for (final b in json['content'] as List? ?? const [])
          if (b is Map && b['type'] == 'text') b['text'] as String,
      ].join().trim();
      if (out.isEmpty) throw NotesWriterException('Claude sent back no text');
      return out;
    } on TimeoutException {
      throw NotesWriterException('Claude took too long to answer. Try again.');
    } on SocketException catch (e) {
      throw NotesWriterException("Couldn't reach Claude: ${e.message}");
    } on HttpException catch (e) {
      throw NotesWriterException("Couldn't reach Claude: ${e.message}");
    } finally {
      client.close(force: true);
    }
  }
}
