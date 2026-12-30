import 'dart:io';

/// Opens a file, a folder or a web address with the system's default application.
Future<void> launch(String path) async {
  if (Platform.isWindows) {
    await Process.start('explorer', [path], mode: ProcessStartMode.detached);
  } else if (Platform.isMacOS) {
    await Process.start('open', [path], mode: ProcessStartMode.detached);
  } else {
    await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
  }
}
