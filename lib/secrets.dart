import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where Sprig keeps secrets such as API tokens on this computer.
abstract class SecretStore {
  /// Where secrets go, for the settings to say: "Windows Credential Manager".
  String get place;

  /// False when secrets are kept as plain text.
  bool get protected;

  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);

  /// The best store this computer has: Windows Credential Manager, the Linux
  /// keyring through `secret-tool`, else Sprig's settings file.
  static SecretStore forPlatform(SharedPreferences prefs) {
    if (Platform.isWindows) return WindowsCredentialStore();
    final plain = PrefsSecretStore(prefs);
    return Platform.isLinux ? SecretToolStore(fallback: plain) : plain;
  }
}

/// Keeps secrets in Sprig's settings file, unencrypted. The last resort.
class PrefsSecretStore implements SecretStore {
  final SharedPreferences prefs;
  PrefsSecretStore(this.prefs);

  @override
  String get place => "Sprig's settings file, unencrypted";

  @override
  bool get protected => false;

  @override
  Future<String?> read(String key) async => prefs.getString('secret:$key');

  @override
  Future<void> write(String key, String value) => prefs.setString('secret:$key', value);

  @override
  Future<void> delete(String key) => prefs.remove('secret:$key');
}

/// The desktop keyring (GNOME Keyring, KWallet) through libsecret's
/// `secret-tool`. Where that isn't installed or no keyring is running, secrets
/// go to [fallback].
class SecretToolStore implements SecretStore {
  final SecretStore fallback;
  SecretToolStore({required this.fallback});

  bool? _works;

  Future<bool> get _available async => _works ??= await _probe();

  static Future<bool> _probe() async {
    try {
      // Exit code 1 just means "not found"; a missing tool or keyring throws or exits otherwise.
      final r = await Process.run('secret-tool', ['lookup', 'service', 'sprig', 'account', 'probe']).timeout(const Duration(seconds: 5));
      return r.exitCode == 0 || (r.exitCode == 1 && '${r.stderr}'.trim().isEmpty);
    } catch (_) {
      return false;
    }
  }

  @override
  String get place => _works == false ? fallback.place : 'the system keyring';

  @override
  bool get protected => _works == false ? fallback.protected : true;

  @override
  Future<String?> read(String key) async {
    if (!await _available) return fallback.read(key);
    final r = await Process.run('secret-tool', ['lookup', 'service', 'sprig', 'account', key]);
    final v = '${r.stdout}';
    return r.exitCode == 0 && v.isNotEmpty ? v : null;
  }

  @override
  Future<void> write(String key, String value) async {
    if (!await _available) return fallback.write(key, value);
    // The secret goes in on stdin, never on the command line.
    final proc = await Process.start('secret-tool', ['store', '--label=Sprig: $key', 'service', 'sprig', 'account', key]);
    proc.stdin.add(utf8.encode(value));
    await proc.stdin.close();
    if (await proc.exitCode != 0) throw FileSystemException("Couldn't save to the system keyring");
  }

  @override
  Future<void> delete(String key) async {
    if (!await _available) return fallback.delete(key);
    await Process.run('secret-tool', ['clear', 'service', 'sprig', 'account', key]);
  }
}

/// Windows Credential Manager, where a secret is encrypted for the signed-in
/// user. Entries are listed there under "Windows Credentials" as "Sprig: …".
class WindowsCredentialStore implements SecretStore {
  /// Prefix of the entries' names; tests use their own.
  final String prefix;
  WindowsCredentialStore({this.prefix = 'Sprig: '});

  static const _typeGeneric = 1;
  static const _persistLocalMachine = 2;

  static final _advapi = DynamicLibrary.open('advapi32.dll');
  static final _credWrite = _advapi.lookupFunction<Int32 Function(Pointer<_Credential>, Uint32), int Function(Pointer<_Credential>, int)>(
    'CredWriteW',
  );
  static final _credRead = _advapi
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Pointer<_Credential>>),
        int Function(Pointer<Utf16>, int, int, Pointer<Pointer<_Credential>>)
      >('CredReadW');
  static final _credDelete = _advapi.lookupFunction<Int32 Function(Pointer<Utf16>, Uint32, Uint32), int Function(Pointer<Utf16>, int, int)>(
    'CredDeleteW',
  );
  static final _credFree = _advapi.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('CredFree');

  @override
  String get place => 'Windows Credential Manager';

  @override
  bool get protected => true;

  @override
  Future<String?> read(String key) async {
    final target = '$prefix$key'.toNativeUtf16();
    final out = calloc<Pointer<_Credential>>();
    try {
      if (_credRead(target, _typeGeneric, 0, out) == 0) return null;
      final cred = out.value.ref;
      final value = utf8.decode(cred.blob.asTypedList(cred.blobSize), allowMalformed: true);
      _credFree(out.value.cast());
      return value;
    } finally {
      calloc.free(target);
      calloc.free(out);
    }
  }

  @override
  Future<void> write(String key, String value) async {
    final bytes = utf8.encode(value);
    final target = '$prefix$key'.toNativeUtf16();
    final user = 'Sprig'.toNativeUtf16();
    final blob = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    final cred = calloc<_Credential>();
    try {
      blob.asTypedList(bytes.length).setAll(0, bytes);
      cred.ref
        ..type = _typeGeneric
        ..targetName = target
        ..blobSize = bytes.length
        ..blob = blob
        ..persist = _persistLocalMachine
        ..userName = user;
      if (_credWrite(cred, 0) == 0) throw FileSystemException("Couldn't save to Windows Credential Manager");
    } finally {
      calloc.free(cred);
      calloc.free(blob);
      calloc.free(user);
      calloc.free(target);
    }
  }

  @override
  Future<void> delete(String key) async {
    final target = '$prefix$key'.toNativeUtf16();
    try {
      // It fails when there is no such entry, which is fine; anything else leaves the entry behind.
      if (_credDelete(target, _typeGeneric, 0) == 0 && await read(key) != null) {
        throw FileSystemException("Couldn't remove it from Windows Credential Manager");
      }
    } finally {
      calloc.free(target);
    }
  }
}

/// CREDENTIALW from wincred.h.
final class _Credential extends Struct {
  @Uint32()
  external int flags;
  @Uint32()
  external int type;
  external Pointer<Utf16> targetName;
  external Pointer<Utf16> comment;
  @Uint32()
  external int lastWrittenLow;
  @Uint32()
  external int lastWrittenHigh;
  @Uint32()
  external int blobSize;
  external Pointer<Uint8> blob;
  @Uint32()
  external int persist;
  @Uint32()
  external int attributeCount;
  external Pointer<Void> attributes;
  external Pointer<Utf16> targetAlias;
  external Pointer<Utf16> userName;
}

/// The sign-ins for ticket trackers on this computer: the email in Sprig's
/// settings, the token in the [SecretStore].
class TicketAccounts {
  final SharedPreferences prefs;
  final SecretStore secrets;
  TicketAccounts(this.prefs, this.secrets);

  static String _host(String site) => Uri.tryParse(site)?.host ?? site;

  String jiraEmail(String site) => prefs.getString('jiraEmail:${_host(site)}') ?? '';

  /// The email and API token saved for [site], or null when there is none.
  Future<({String email, String token})?> jira(String site) async {
    final email = jiraEmail(site);
    final token = await secrets.read('jira:${_host(site)}');
    return email.isEmpty || token == null || token.isEmpty ? null : (email: email, token: token);
  }

  Future<void> setJira(String site, String email, String token) async {
    await prefs.setString('jiraEmail:${_host(site)}', email.trim());
    await secrets.write('jira:${_host(site)}', token.trim());
  }

  /// The GitHub token pasted into Sprig, or null when there is none (git's own sign-in is used then).
  Future<String?> gitHubToken() async {
    final token = await secrets.read(_gitHub);
    return token == null || token.isEmpty ? null : token;
  }

  Future<void> setGitHubToken(String token) => secrets.write(_gitHub, token.trim());

  Future<void> forgetGitHubToken() => secrets.delete(_gitHub);

  static const _gitHub = 'github:github.com';

  Future<void> forgetJira(String site) async {
    await prefs.remove('jiraEmail:${_host(site)}');
    await secrets.delete('jira:${_host(site)}');
  }
}
