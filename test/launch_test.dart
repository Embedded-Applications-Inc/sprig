import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/ui/launch.dart';

void main() {
  test('Explorer gets paths with backslashes, and web addresses as they are', () {
    expect(forExplorer(r'C:/code/my repo\docs/logo, new.png'), r'C:\code\my repo\docs\logo, new.png');
    expect(forExplorer('C:/code/repo'), r'C:\code\repo');
    expect(forExplorer('//server/share/a.pdf'), r'\\server\share\a.pdf');
    for (final link in ['https://example.org/a/b?c=d//e#f', 'mailto:a@example.org']) {
      expect(forExplorer(link), link);
    }
  });
}
