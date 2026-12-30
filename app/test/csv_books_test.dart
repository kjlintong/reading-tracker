import 'package:flutter_test/flutter_test.dart';
import 'package:reading_tracker/import/csv_books.dart';
import 'package:reading_tracker/l10n/app_loc.dart';
import 'package:reading_tracker/l10n/app_localizations.dart';
import 'package:reading_tracker/models/enums.dart';
import 'package:flutter/widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    setAppLoc(await S.delegate.load(const Locale('zh')));
  });

  test('通用 CSV：中文列名与状态/评分/进度解析', () {
    final books = parseBooksCsv('书名,作者,状态,评分,进度\n'
        '三体,刘慈欣,finished,★★★★★,100%\n'
        '活着,余华,reading,4,35%\n');
    expect(books, hasLength(2));
    expect(books![0].title, '三体');
    expect(books[0].status, BookStatus.finished);
    expect(books[0].rating, 5);
    expect(books[1].progressPercent, 35);
  });

  test('Goodreads CSV 自动识别', () {
    final books = parseBooksCsv(
        'Title,Author,My Rating,Exclusive Shelf,ISBN13,Number of Pages\n'
        'Dune,Frank Herbert,5,read,9780441172719,688\n'
        'Emma,Jane Austen,0,to-read,,474\n');
    expect(books, hasLength(2));
    expect(books![0].source, BookSource.goodreads);
    expect(books[0].status, BookStatus.finished);
    expect(books[0].isbn13, '9780441172719');
    expect(books[1].status, BookStatus.wish);
  });

  test('无标题列返回 null，空内容返回 null', () {
    expect(parseBooksCsv('foo,bar\n1,2\n'), isNull);
    expect(parseBooksCsv(''), isNull);
  });

  test('CRLF + BOM 兼容', () {
    final books = parseBooksCsv('﻿title,author\r\n三体,刘慈欣\r\n');
    expect(books!.single.title, '三体');
  });
}
