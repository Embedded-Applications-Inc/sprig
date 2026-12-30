import 'dart:io';

import 'package:path/path.dart' as p;

/// Opens a file, a folder or a web address with the system's default application.
Future<void> launch(String target) async {
  if (Platform.isWindows) {
    await Process.start('explorer', [forExplorer(target)], mode: ProcessStartMode.detached);
  } else if (Platform.isMacOS) {
    await Process.start('open', [target], mode: ProcessStartMode.detached);
  } else {
    await Process.start('xdg-open', [target], mode: ProcessStartMode.detached);
  }
}

/// [target] as Explorer understands it. Git writes paths with forward slashes, for which Explorer opens the Documents
/// folder instead. A web address stays as it is.
String forExplorer(String target) => p.windows.isAbsolute(target) ? target.replaceAll('/', r'\') : target;
