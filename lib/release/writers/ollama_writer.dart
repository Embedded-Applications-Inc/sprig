import 'dart:math';

import 'notes_writer.dart';

/// Writes notes with a model on an Ollama server, on this computer unless
/// Sprig's settings give another address.
class OllamaNotesWriter implements NotesWriter {
  static const defaultServer = 'http://127.0.0.1:11434';

  final String model;

  /// The address as typed: "http://box:11434", "box:11434" or "box". Empty means [defaultServer].
  final String server;

  OllamaNotesWriter({this.model = '', this.server = ''});

  @override
  String get label => 'Ollama ($model)';

  /// [server] as a URL that API paths can be resolved against.
  Uri get base {
    final typed = server.isEmpty ? defaultServer : server;
    final url = Uri.tryParse(typed.contains('://') ? typed : 'http://$typed');
    // Uri accepts a space in a host name, as %20.
    if (url == null || url.host.isEmpty || url.host.contains('%') || !const {'http', 'https'}.contains(url.scheme)) {
      throw NotesWriterException('"$typed" isn\'t a server address. It looks like $defaultServer.');
    }
    return Uri(scheme: url.scheme, host: url.host, port: url.hasPort || url.scheme == 'https' ? url.port : 11434, path: '/api/');
  }

  Future<Map> _send(String method, String path, {Object? body, required Duration timeout}) =>
      sendJson('Ollama at ${base.origin}', method, base.resolve(path), body: body, timeout: timeout);

  @override
  Future<List<AiModel>> models() async {
    final json = await _send('GET', 'tags', timeout: listTimeout);
    final ids = [
      for (final m in json['models'] as List? ?? const [])
        if (m case {'name': final String name}) name,
    ];
    final writes = await Future.wait(ids.map(_writesText));
    final found = [
      for (final (i, id) in ids.indexed)
        if (writes[i]) (id: id, name: id),
    ];
    if (found.isEmpty) {
      throw NotesWriterException('Ollama is running but has no model that writes text. Install one with "ollama pull <model>".');
    }
    return found;
  }

  /// False for a model that only makes embeddings. The list doesn't say, so ask about each.
  Future<bool> _writesText(String id) async {
    try {
      final info = await _send('POST', 'show', body: {'model': id}, timeout: listTimeout);
      final can = info['capabilities'];
      return can is! List || can.contains('completion');
    } on NotesWriterException {
      return true; // Offer it anyway; writing will say what is wrong.
    }
  }

  /// A context window with room for the request and a reply. Ollama's own default can be
  /// 4096 tokens, which a release with many commits outgrows.
  static int contextFor(String text) {
    const reply = 8192, step = 4096;
    // Three characters a token is on the safe side for English and code.
    return ((max(text.length ~/ 3, 1) + reply) / step).ceil() * step;
  }

  @override
  Future<String> write({required String system, required String prompt}) async {
    if (model.isEmpty) throw NotesWriterException('Choose an Ollama model in Settings.');
    final json = await _send(
      'POST',
      'chat',
      body: {
        'model': model,
        'stream': false,
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': prompt},
        ],
        'options': {'num_ctx': contextFor(system + prompt)},
      },
      // It may have to load the model first, and can be slow without a graphics card.
      timeout: const Duration(minutes: 15),
    );
    return requireText('Ollama', switch (json) {
      {'message': {'content': final String text}} => text,
      _ => '',
    });
  }
}
