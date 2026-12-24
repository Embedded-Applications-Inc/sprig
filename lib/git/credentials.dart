import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A sign-in that git keeps for a host.
class GitCredential {
  final String username;

  /// The password, which for hosts such as GitHub is an access token.
  final String password;
  const GitCredential(this.username, this.password);
}

/// Asks git for the sign-ins it keeps, through whichever credential helper the
/// user has set up (Git Credential Manager, GitHub CLI, a keyring…).
class GitCredentials {
  /// A folder in the repository, so that its own git configuration applies.
  final String workingDirectory;
  const GitCredentials(this.workingDirectory);

  /// The sign-in for `https://[host]/[path]`, or null when git has none.
  ///
  /// Nothing is shown to the user unless [interactive] is true, which lets a
  /// helper that can open a sign-in window or the browser do so.
  Future<GitCredential?> find(String host, {String path = '', bool interactive = false}) async {
    final out = await _credential('fill', _describe(host, path), interactive: interactive);
    if (out == null) return null;
    final fields = _parse(out);
    final password = fields['password'] ?? '';
    return password.isEmpty ? null : GitCredential(fields['username'] ?? '', password);
  }

  /// Has git remember [credential], which it does only once told that it works.
  Future<void> remember(String host, GitCredential credential, {String path = ''}) =>
      _credential('approve', '${_describe(host, path)}username=${credential.username}\npassword=${credential.password}\n');

  static String _describe(String host, String path) => 'protocol=https\nhost=$host\n${path.isEmpty ? '' : 'path=$path\n'}';

  static Map<String, String> _parse(String out) => {
    for (final line in const LineSplitter().convert(out))
      if (line.contains('=')) line.substring(0, line.indexOf('=')): line.substring(line.indexOf('=') + 1),
  };

  /// Runs `git credential [action]`; null when it fails, which for "fill" means there is no sign-in.
  Future<String?> _credential(String action, String input, {bool interactive = false}) async {
    try {
      final proc = await Process.start(
        'git',
        // Without an askpass program git doesn't ask for a password itself; GitHub takes none.
        ['-c', 'core.askPass=', 'credential', action],
        workingDirectory: workingDirectory,
        environment: {'GIT_TERMINAL_PROMPT': '0', 'GIT_ASKPASS': '', if (!interactive) 'GCM_INTERACTIVE': 'never'},
      );
      // The sign-in goes in on stdin and comes back on stdout, never on a command line.
      final out = proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
      unawaited(proc.stderr.drain<void>());
      proc.stdin.add(utf8.encode('$input\n'));
      await proc.stdin.close();
      final code = await proc.exitCode.timeout(
        interactive ? const Duration(minutes: 5) : const Duration(seconds: 15),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
      return code == 0 ? await out : null;
    } on IOException {
      return null;
    }
  }
}
