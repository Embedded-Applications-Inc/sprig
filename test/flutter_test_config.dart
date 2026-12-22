import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Runs before every test file. The default test font's letters are all one em wide, so rows that fit on a real
/// screen overflow in a test; Roboto, which comes with Flutter, is close to the fonts people see.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fonts = p.join(Platform.environment['FLUTTER_ROOT']!, 'bin', 'cache', 'artifacts', 'material_fonts');
  final loader = FontLoader('Roboto');
  for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']) {
    loader.addFont(Future.value(ByteData.sublistView(File(p.join(fonts, f)).readAsBytesSync())));
  }
  await loader.load();
  await testMain();
}
