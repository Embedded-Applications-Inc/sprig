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

/// A model a provider offers: the [id] sent to its API and the [name] shown to people.
typedef AiModel = ({String id, String name});

/// Something that turns a prompt into release notes text.
abstract class NotesWriter {
  /// Shown in the UI, "Claude Opus 5.5" or similar.
  String get label;

  /// The models this credential can write notes with, newest first. Costs nothing,
  /// so it doubles as the test of an API key.
  /// Throws [NotesWriterException] with a message fit to show.
  Future<List<AiModel>> models();

  /// Signs in through the browser, for when there is no API key. Returns once the
  /// person has approved. Throws [NotesWriterException] with a message fit to show.
  Future<void> signIn();

  /// Returns Markdown. Throws [NotesWriterException] with a message fit to show.
  Future<String> write({required String system, required String prompt});
}

class NotesWriterException implements Exception {
  final String message;
  NotesWriterException(this.message);
  @override
  String toString() => message;
}

/// There is no key or sign-in to use, as opposed to one that was rejected.
class NoCredentialException extends NotesWriterException {
  NoCredentialException(super.message);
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
  final Future<void> Function() antLogin;

  ClaudeNotesWriter({
    this.model = defaultModel,
    this.apiKey = '',
    Uri? endpoint,
    Map<String, String>? environment,
    Future<String?> Function()? antToken,
    this.antLogin = runAntLogin,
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

  @override
  Future<void> signIn() => antLogin();

  /// Runs `ant auth login`, which opens the browser, waits for approval and stores the sign-in.
  /// Tests replace [command].
  static Future<void> runAntLogin({String command = 'ant'}) async {
    final Process login;
    try {
      // Not through a shell, so that a missing ant is an error here and Apache Ant's ant.bat isn't picked up.
      login = await Process.start(command, ['auth', 'login']);
    } on ProcessException {
      throw NotesWriterException(
        'Signing in needs Anthropic\'s "ant" command-line tool, which Sprig couldn\'t find. '
        'Install it and restart Sprig, or enter an API key.',
      );
    }
    // stdin stays open: ant also offers to read a code from it, and gives up if it is closed.
    final errors = login.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    unawaited(login.stdout.drain<void>());
    // ant itself gives up after 5 minutes without approval.
    final code = await login.exitCode.timeout(
      const Duration(minutes: 6),
      onTimeout: () {
        login.kill();
        return -1;
      },
    );
    if (code == 0) return;
    final reason = (await errors).trim().split('\n').last.trim();
    throw NotesWriterException('The sign-in did not finish${reason.isEmpty ? '. Try again.' : ': $reason'}');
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
    final json = await _send('GET', endpoint.resolve('models?limit=1000'), timeout: const Duration(seconds: 20));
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
      timeout: const Duration(minutes: 5),
    );
    if (json['stop_reason'] == 'refusal') throw NotesWriterException('Claude declined to write these notes.');
    final out = [
      for (final b in json['content'] as List? ?? const [])
        if (b is Map && b['type'] == 'text') b['text'] as String,
    ].join().trim();
    if (out.isEmpty) throw NotesWriterException('Claude sent back no text');
    return out;
  }

  /// Sends an authenticated request and returns the JSON object in the reply.
  /// Every failure becomes a [NotesWriterException].
  Future<Map> _send(String method, Uri url, {String? beta, Object? body, required Duration timeout}) async {
    final cred = await credential();
    if (cred == null) {
      throw NoCredentialException(
        'No Claude credential. Sign in with "ant auth login", set ANTHROPIC_API_KEY, or enter an API key in Settings.',
      );
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    Future<(int, String)> exchange() async {
      final req = await client.openUrl(method, url);
      req.headers
        ..set('anthropic-version', apiVersion)
        ..set(cred.$1, cred.$2);
      // Outside /v1/messages, a sign-in token can need the oauth beta.
      final betas = [?beta, if (cred.$1 == 'authorization') 'oauth-2025-04-20'];
      if (betas.isNotEmpty) req.headers.set('anthropic-beta', betas.join(','));
      if (body != null) {
        req.headers.set('content-type', 'application/json');
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close();
      return (res.statusCode, await res.transform(const Utf8Decoder(allowMalformed: true)).join());
    }

    try {
      final (status, text) = await exchange().timeout(timeout);
      final json = _tryDecode(text);
      if (status != 200) {
        final err = json is Map && json['error'] is Map ? (json['error'] as Map)['message'] : null;
        throw NotesWriterException('Claude returned $status${err == null ? '' : ': $err'}');
      }
      if (json is! Map) throw NotesWriterException('Claude sent a reply Sprig could not read');
      return json;
    } on TimeoutException {
      throw NotesWriterException('Claude took too long to answer. Try again.');
    } on SocketException catch (e) {
      throw NotesWriterException("Couldn't reach Claude: ${e.message}");
    } on HttpException catch (e) {
      throw NotesWriterException("Couldn't reach Claude: ${e.message}");
    } on TlsException catch (e) {
      throw NotesWriterException("Couldn't reach Claude: ${e.message}");
    } on FormatException {
      // HttpHeaders refuses the credential, e.g. a key pasted with a curly quote.
      throw NotesWriterException("The API key has characters a key can't contain. Copy it again.");
    } finally {
      client.close(force: true);
    }
  }

  static Object? _tryDecode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }
}
