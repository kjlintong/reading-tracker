import 'package:flutter_test/flutter_test.dart';
import 'package:reading_tracker/import/csv_text.dart';

/// Windows / Excel 导出的 CSV：CRLF 换行 + UTF-8 BOM。
/// 桌面端导入的主力来源就是这类文件，解析错了会整表导不进来
/// 或最后一列拖着 `\r`。
void main() {
  test('CRLF 换行：最后一列不拖 \\r', () {
    final rows = parseCsvText('title,author\r\nDune,Herbert\r\n');
    expect(rows.length, 2);
    expect(rows[0], ['title', 'author']);
    expect(rows[1], ['Dune', 'Herbert']);
  });

  test('UTF-8 BOM：第一个表头干净', () {
    final rows = parseCsvText('\uFEFFtitle,author\nDune,Herbert\n');
    expect(rows[0].first, 'title');
  });

  test('BOM + CRLF 同时出现（Excel 典型导出）', () {
    final rows = parseCsvText('\uFEFFTitle,Author\r\nDune,Herbert\r\n');
    expect(rows[0], ['Title', 'Author']);
    expect(rows[1], ['Dune', 'Herbert']);
  });

  test('普通 LF 文件行为不变', () {
    final rows = parseCsvText('title,author\nDune,Herbert\n');
    expect(rows[1], ['Dune', 'Herbert']);
  });

  test('引号内逗号仍按 CSV 规则解析', () {
    final rows = parseCsvText('title,author\r\n"Dune, Part One",Herbert\r\n');
    expect(rows[1], ['Dune, Part One', 'Herbert']);
  });
}
