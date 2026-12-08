import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sprig/git/models.dart';
import 'package:sprig/git/repository.dart';
import 'package:sprig/repo_controller.dart';

Commit _c(String h, String subject, String author, DateTime date) => Commit(
  hash: h,
  parents: const [],
  authorName: author,
  authorEmail: '${author.toLowerCase()}@x.com',
  authorDate: date,
  committerName: author,
  commitDate: date,
  subject: subject,
  body: '',
);

void main() {
  late RepoController c;
  setUp(() {
    c = RepoController(GitRepository(Directory.systemTemp.path));
    c.commits = [
      _c('aaa111', 'Fix UART overrun', 'Ada', DateTime(2026, 3, 10)),
      _c('bbb222', 'Add SPI driver', 'Grace', DateTime(2026, 2, 1)),
      _c('ccc333', 'uart: tidy', 'Linus', DateTime(2025, 12, 24)),
    ];
  });

  List<String> shown() => c.visible.map((v) => v.commit!.hash).toList();

  test('plain search is case-insensitive across fields', () {
    c.filter = 'uart';
    expect(shown(), ['aaa111', 'ccc333']);
    c.filter = 'grace';
    expect(shown(), ['bbb222']);
  });

  test('match case, regex and field selection', () {
    c.filter = 'UART';
    c.searchCase = true;
    expect(shown(), ['aaa111']);
    c.searchCase = false;
    c.searchRegex = true;
    c.filter = r'^(add|fix) ';
    expect(shown(), ['aaa111', 'bbb222']);
    c.searchRegex = false;
    c.filter = 'ada';
    c.searchFields = {SearchField.message};
    expect(shown(), isEmpty);
  });

  test('date range is inclusive and hides the graph', () {
    c.dateFrom = DateTime(2026, 2, 1);
    c.dateTo = DateTime(2026, 3, 9);
    expect(shown(), ['bbb222']);
    expect(c.showGraph, isFalse);
    c.dateTo = DateTime(2026, 3, 10);
    expect(shown(), ['aaa111', 'bbb222']);
  });
}
