import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/release/ai.dart';
import 'package:sprig/release/writers/gemini_writer.dart';
import 'package:sprig/release/writers/ollama_writer.dart';
import 'package:sprig/release/writers/openai_writer.dart';

/// The ChatGPT, Gemini and Ollama writers against a local server that answers as theirs do.
/// Claude's is tested in release_test.dart.
void main() {
  late HttpServer server;

  /// Replies by "METHOD /path", each a status and a JSON body.
  late Map<String, (int, Object)> replies;
  late List<({String call, HttpHeaders headers, Map<String, dynamic> body})> requests;

  HttpOverrides? testOverrides;
  setUp(() async {
    // flutter_test answers every HTTP request with a 400; let these reach the local server.
    testOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    replies = {};
    requests = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final sent = await utf8.decoder.bind(req).join();
      final body = sent.isEmpty ? <String, dynamic>{} : jsonDecode(sent) as Map<String, dynamic>;
      final call = '${req.method} ${req.uri}';
      requests.add((call: call, headers: req.headers, body: body));
      final (status, reply) = replies['$call ${body['model']}'] ?? replies[call] ?? (404, {'error': 'no reply for $call'});
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply));
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    HttpOverrides.global = testOverrides;
  });

  Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');
  Matcher says(String text) => throwsA(isA<NotesWriterException>().having((e) => e.message, 'message', contains(text)));
  final needsKey = throwsA(isA<NoCredentialException>());

  group('ChatGPT', () {
    OpenAiNotesWriter writer({String key = 'sk', Map<String, String> env = const {}}) =>
        OpenAiNotesWriter(apiKey: key, base: at('/v1/'), environment: env);

    test('lists only the models that write text', () async {
      replies['GET /v1/models'] = (
        200,
        {
          'data': [
            for (final id in [
              'gpt-6.2-sol',
              'gpt-image-2.6-flare',
              'gpt-realtime-2.1',
              'gpt-transcribe',
              'o5',
              'whisper-1',
              'omni-moderation-latest',
            ])
              {'id': id, 'object': 'model'},
          ],
        },
      );
      expect([for (final m in await writer().models()) m.id], ['gpt-6.2-sol', 'o5']);
      expect(requests.single.headers.value('authorization'), 'Bearer sk');
      await writer(key: '', env: {'OPENAI_API_KEY': 'sk-env'}).models();
      expect(requests.last.headers.value('authorization'), 'Bearer sk-env');
      await expectLater(writer(key: '').models(), needsKey);
    });

    test('writes notes that OpenAI is told not to keep', () async {
      replies['POST /v1/responses'] = (
        200,
        {
          'status': 'completed',
          'output': [
            {'type': 'reasoning', 'summary': <Object>[]},
            {
              'type': 'message',
              'content': [
                {'type': 'output_text', 'text': '# Demo\n\n- Pin a tab\n'},
              ],
            },
          ],
        },
      );
      expect(await writer().write(system: 'sys', prompt: 'commits'), '# Demo\n\n- Pin a tab');
      expect(requests.single.body, {'model': 'gpt-6.2-sol', 'instructions': 'sys', 'input': 'commits', 'store': false});
    });

    test('reports refusals and API errors', () async {
      replies['POST /v1/responses'] = (
        200,
        {
          'output': [
            {
              'type': 'message',
              'content': [
                {'type': 'refusal', 'refusal': 'No.'},
              ],
            },
          ],
        },
      );
      await expectLater(writer().write(system: '', prompt: ''), says('ChatGPT declined'));
      replies['GET /v1/models'] = (
        401,
        {
          'error': {'message': 'Incorrect API key provided: sk.', 'type': 'invalid_request_error', 'param': null, 'code': 'invalid_api_key'},
        },
      );
      await expectLater(writer().models(), says('OpenAI returned 401: Incorrect API key provided'));
    });
  });

  group('Gemini', () {
    GeminiNotesWriter writer({String key = 'g', Map<String, String> env = const {}}) =>
        GeminiNotesWriter(apiKey: key, base: at('/v1beta/'), environment: env);
    const generate = 'POST /v1beta/models/gemini-helium:generateContent';

    test('lists only the models that write text, telling apart those with one name', () async {
      Map<String, Object> model(String id, String name, [String method = 'generateContent']) => {
        'name': 'models/$id',
        'displayName': name,
        'supportedGenerationMethods': [method, 'countTokens'],
      };
      replies['GET /v1beta/models?pageSize=1000'] = (
        200,
        {
          'models': [
            model('gemini-helium', 'Gemini Helium'),
            model('gemini-flash-latest', 'Gemini Flash'),
            model('gemini-3.8-flash', 'Gemini Flash'),
            model('gemini-3.1-flash-image', 'Image'),
            model('gemini-3.8-flash-tts', 'Speech'),
            model('gemini-embedding-2', 'Embedding', 'embedContent'),
          ],
        },
      );
      expect(await writer().models(), [
        (id: 'gemini-helium', name: 'Gemini Helium'),
        (id: 'gemini-flash-latest', name: 'Gemini Flash (gemini-flash-latest)'),
        (id: 'gemini-3.8-flash', name: 'Gemini Flash (gemini-3.8-flash)'),
      ]);
      expect(requests.single.headers.value('x-goog-api-key'), 'g');
      await writer(key: '', env: {'GOOGLE_API_KEY': 'env'}).models();
      expect(requests.last.headers.value('x-goog-api-key'), 'env');
      await expectLater(writer(key: '').models(), needsKey);
    });

    test('writes notes without the model\'s thoughts', () async {
      replies[generate] = (
        200,
        {
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'Hmm.', 'thought': true},
                  {'text': '# Demo'},
                  {'text': '\n\n- Pin a tab'},
                ],
              },
              'finishReason': 'STOP',
            },
          ],
        },
      );
      expect(await writer().write(system: 'sys', prompt: 'commits'), '# Demo\n\n- Pin a tab');
      expect(jsonEncode(requests.single.body), allOf(contains('"systemInstruction":{"parts":[{"text":"sys"}]}'), contains('"text":"commits"')));
    });

    test('reports blocked prompts, empty replies and API errors', () async {
      Future<String> write() => writer().write(system: '', prompt: '');
      replies[generate] = (
        200,
        {
          'promptFeedback': {'blockReason': 'SAFETY'},
        },
      );
      await expectLater(write(), says('Gemini declined to write these notes (SAFETY)'));
      replies[generate] = (
        200,
        {
          'candidates': [
            {'finishReason': 'MAX_TOKENS'},
          ],
        },
      );
      await expectLater(write(), says('Gemini sent back no text'));
      replies[generate] = (
        400,
        {
          'error': {'code': 400, 'message': 'API key not valid. Please pass a valid API key.', 'status': 'INVALID_ARGUMENT'},
        },
      );
      await expectLater(write(), says('Gemini returned 400: API key not valid'));
    });
  });

  group('Ollama', () {
    OllamaNotesWriter writer({String model = 'llama4'}) => OllamaNotesWriter(model: model, server: '127.0.0.1:${server.port}');

    test('lists the installed models that write text', () async {
      replies['GET /api/tags'] = (
        200,
        {
          'models': [
            for (final name in ['llama4', 'nomic-embed-text', 'old']) {'name': name},
          ],
        },
      );
      replies['POST /api/show llama4'] = (
        200,
        {
          'capabilities': ['completion', 'thinking'],
        },
      );
      replies['POST /api/show nomic-embed-text'] = (
        200,
        {
          'capabilities': ['embedding'],
        },
      );
      expect([for (final m in await writer().models()) m.id], ['llama4', 'old'], reason: 'one that says nothing is offered');

      replies['GET /api/tags'] = (200, {'models': <Object>[]});
      await expectLater(writer().models(), says('ollama pull'));
    });

    test('writes notes with a context window that fits the commits', () async {
      replies['POST /api/chat'] = (
        200,
        {
          'message': {'role': 'assistant', 'thinking': 'Hmm.', 'content': '# Demo'},
          'done_reason': 'stop',
        },
      );
      expect(await writer().write(system: 'sys', prompt: 'c' * 60000), '# Demo');
      final body = requests.single.body;
      expect((body['model'], body['stream']), ('llama4', false));
      expect([for (final m in body['messages'] as List) (m as Map)['role']], ['system', 'user']);
      expect((body['options'] as Map)['num_ctx'], 28672);
      expect(OllamaNotesWriter.contextFor(''), 12288);
    });

    test('reports a missing model, no model and an unreachable server', () async {
      replies['POST /api/chat'] = (404, {'error': 'model "llama4" not found'});
      await expectLater(writer().write(system: '', prompt: ''), says('returned 404: model "llama4" not found'));
      await expectLater(writer(model: '').write(system: '', prompt: ''), says('Choose an Ollama model'));
      final gone = writer();
      final address = at('').origin;
      await server.close(force: true);
      await expectLater(gone.models(), says("Couldn't reach Ollama at $address"));
    });

    test('reads the address as people type it', () {
      String base(String typed) => '${OllamaNotesWriter(server: typed).base}';
      expect(base(''), 'http://127.0.0.1:11434/api/');
      expect(base('box'), 'http://box:11434/api/');
      expect(base('192.168.1.5:8080'), 'http://192.168.1.5:8080/api/');
      expect(base('http://box:11434/api'), 'http://box:11434/api/');
      expect(base('https://ollama.example.com/'), 'https://ollama.example.com/api/');
      expect(() => base('ftp://box'), says("isn't a server address"));
      expect(() => base('my box'), says("isn't a server address"));
    });
  });
}
