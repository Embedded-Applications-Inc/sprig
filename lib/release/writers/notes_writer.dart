import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A model a provider offers: the [id] sent to its API and the [name] shown to people.
typedef AiModel = ({String id, String name});

/// Something that turns a prompt into release notes text.
abstract class NotesWriter {
  /// Shown in the UI, "Claude (claude-opus-5-5)" or similar.
  String get label;

  /// The models that can write notes. Costs nothing, so it doubles as the test
  /// of an API key or server address.
  /// Throws [NotesWriterException] with a message fit to show.
  Future<List<AiModel>> models();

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

/// How long listing models may take, and how long writing notes may.
const listTimeout = Duration(seconds: 20);
const writeTimeout = Duration(minutes: 5);

/// The key typed in Settings, else the first of [variables] that is set.
/// Throws [NoCredentialException] when there is none; [who] names the provider.
String requireKey(String who, String typed, Map<String, String> environment, List<String> variables) {
  if (typed.isNotEmpty) return typed;
  for (final v in variables) {
    final key = environment[v] ?? '';
    if (key.isNotEmpty) return key;
  }
  throw NoCredentialException('No $who API key. Enter one in Settings, or set ${variables.join(' or ')}.');
}

/// [text] without surrounding space. Throws when a provider sent nothing back.
String requireText(String who, String text) {
  if (text.trim().isEmpty) throw NotesWriterException('$who sent back no text');
  return text.trim();
}

/// Sends a request, with [body] as JSON if there is one, and returns the JSON object in the reply.
/// Every failure becomes a [NotesWriterException] that names [who].
Future<Map> sendJson(
  String who,
  String method,
  Uri url, {
  Map<String, String> headers = const {},
  Object? body,
  required Duration timeout,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  Future<(int, String)> exchange() async {
    final req = await client.openUrl(method, url);
    headers.forEach(req.headers.set);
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
      final reason = switch (json) {
        {'error': {'message': final String message}} => ': $message',
        {'error': final String message} => ': $message',
        _ => '',
      };
      throw NotesWriterException('$who returned $status$reason');
    }
    if (json is! Map) throw NotesWriterException('$who sent a reply Sprig could not read');
    return json;
  } on TimeoutException {
    throw NotesWriterException('$who took too long to answer. Try again.');
  } on SocketException catch (e) {
    throw NotesWriterException("Couldn't reach $who: ${e.message}");
  } on HttpException catch (e) {
    throw NotesWriterException("Couldn't reach $who: ${e.message}");
  } on TlsException catch (e) {
    throw NotesWriterException("Couldn't reach $who: ${e.message}");
  } on FormatException {
    // HttpHeaders refuses the credential, e.g. a key pasted with a curly quote.
    throw NotesWriterException("The API key has characters a key can't contain. Copy it again.");
  } finally {
    client.close(force: true);
  }
}

Object? _tryDecode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}
