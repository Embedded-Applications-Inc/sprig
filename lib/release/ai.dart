import 'package:shared_preferences/shared_preferences.dart';

import 'writers/claude_writer.dart';
import 'writers/gemini_writer.dart';
import 'writers/notes_writer.dart';
import 'writers/ollama_writer.dart';
import 'writers/openai_writer.dart';

export 'writers/notes_writer.dart' show AiModel, NoCredentialException, NotesWriter, NotesWriterException;

/// An AI service or server that can write release notes, and what Settings asks for to use it.
class AiProvider {
  final String name;

  /// Used until a model is chosen; empty when it depends on what is installed.
  final String defaultModel;

  /// Whether [AiSettings.access] is an API key, rather than a server address.
  final bool usesKey;

  /// Says what leaving [AiSettings.access] empty does, and anything to know before using it.
  final String accessHelp;

  final NotesWriter Function(String model, String access) writer;

  const AiProvider({required this.name, this.defaultModel = '', this.usesKey = true, required this.accessHelp, required this.writer});
}

/// Which AI writes release notes drafts, kept in Sprig's settings on this machine.
/// Each provider keeps its own model and [access].
class AiSettings {
  /// An id from [providers], or "none".
  final String provider;
  final String model;

  /// An API key, or the address of an Ollama server. Empty means the provider's
  /// default (see its writer). Stored unencrypted in Sprig's settings file.
  final String access;

  const AiSettings({this.provider = none, this.model = '', this.access = ''});

  static const none = 'none';

  /// Providers Sprig can use, by id.
  static final providers = <String, AiProvider>{
    'claude': AiProvider(
      name: 'Claude (Anthropic)',
      defaultModel: ClaudeNotesWriter.defaultModel,
      accessHelp: 'Empty uses an "ant auth login" sign-in or ANTHROPIC_API_KEY.',
      writer: (model, key) => ClaudeNotesWriter(model: model, apiKey: key),
    ),
    'openai': AiProvider(
      name: 'ChatGPT (OpenAI)',
      defaultModel: OpenAiNotesWriter.defaultModel,
      accessHelp: 'Empty uses OPENAI_API_KEY.',
      writer: (model, key) => OpenAiNotesWriter(model: model, apiKey: key),
    ),
    'gemini': AiProvider(
      name: 'Gemini (Google)',
      defaultModel: GeminiNotesWriter.defaultModel,
      accessHelp:
          'Empty uses GEMINI_API_KEY or GOOGLE_API_KEY.\n'
          'On the free tier, Google may use the commit messages to improve its products.',
      writer: (model, key) => GeminiNotesWriter(model: model, apiKey: key),
    ),
    'ollama': AiProvider(
      name: 'Ollama (your own server)',
      usesKey: false,
      accessHelp: 'Empty uses Ollama on this computer, ${OllamaNotesWriter.defaultServer}.',
      writer: (model, server) => OllamaNotesWriter(model: model, server: server),
    ),
  };

  bool get enabled => providers.containsKey(provider);
  String get effectiveModel => model.trim().isNotEmpty ? model.trim() : (providers[provider]?.defaultModel ?? '');

  // Claude was the only provider at first, so its settings have no suffix.
  static String _modelPref(String provider) => provider == 'claude' ? 'aiModel' : 'aiModel.$provider';
  static String _accessPref(String provider) => provider == 'claude' ? 'aiApiKey' : 'aiAccess.$provider';

  /// The settings of [provider], or of the one in use.
  static AiSettings load(SharedPreferences prefs, {String? provider}) {
    final id = provider ?? prefs.getString('aiProvider') ?? none;
    return AiSettings(provider: id, model: prefs.getString(_modelPref(id)) ?? '', access: prefs.getString(_accessPref(id)) ?? '');
  }

  /// Saves these and makes [provider] the one in use. The other providers keep their settings.
  Future<void> save(SharedPreferences prefs) async {
    await prefs.setString('aiProvider', provider);
    if (!enabled) return;
    await prefs.setString(_modelPref(provider), model.trim());
    if (access.trim().isEmpty) {
      await prefs.remove(_accessPref(provider));
    } else {
      await prefs.setString(_accessPref(provider), access.trim());
    }
  }

  /// The writer for the chosen provider, or null when AI drafting is off.
  NotesWriter? writer() => providers[provider]?.writer(effectiveModel, access.trim());
}
