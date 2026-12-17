import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/ui/ansi_text.dart';

/// Colour codes in build output.
void main() {
  test('splits a line into runs by its colour codes', () {
    final (spans, end) = parseAnsi('ok \x1B[1;31merror\x1B[0m done');
    expect(spans.map((s) => s.text), ['ok ', 'error', ' done']);
    expect(spans[1].style.fg, 1);
    expect(spans[1].style.bold, isTrue);
    expect(spans[2].style.fg, isNull);
    expect(end.fg, isNull);
  });

  test('a colour left on carries into the next line', () {
    final (_, end) = parseAnsi('\x1B[33mwarning:');
    final (spans, _) = parseAnsi('still yellow', end);
    expect(spans.single.style.fg, 3);
  });

  test('reads bright, 256-colour and 24-bit colours, and resets each part', () {
    expect(parseAnsi('\x1B[92mx').$1.single.style.fg, 10);
    expect(parseAnsi('\x1B[38;5;208mx').$1.single.style.fg, 208);
    expect(parseAnsi('\x1B[38;2;255;128;0mx').$1.single.style.fg, 0xFFFF8000);
    expect(parseAnsi('\x1B[44mx').$1.single.style.bg, 4);
    final (spans, _) = parseAnsi('\x1B[1;4;32mx\x1B[22;39my');
    expect((spans[1].style.bold, spans[1].style.underline, spans[1].style.fg), (false, true, null));
    expect(parseAnsi('\x1B[mx', const AnsiStyle(fg: 1)).$1.single.style.fg, isNull, reason: 'an empty code resets');
  });

  test('maps colours for the background', () {
    expect(ansiColor(0xFF102030, dark: true), const Color(0xFF102030));
    expect(ansiColor(1, dark: true), isNot(ansiColor(1, dark: false)));
    expect(ansiColor(16, dark: true), const Color(0xFF000000));
    expect(ansiColor(231, dark: true), const Color(0xFFFFFFFF));
    expect(ansiColor(255, dark: true), const Color.fromARGB(255, 238, 238, 238));
  });
}
