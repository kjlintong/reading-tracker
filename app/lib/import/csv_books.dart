import '../l10n/app_loc.dart';
import '../models/book.dart';
import '../models/enums.dart';
import 'csv_text.dart';

/// CSV 书单解析（纯函数，无 UI）。
///
/// 从添加图书抽屉里抽出来（P1-09）：文件选择导入与桌面拖放导入共用
/// 同一套列映射，避免两条路径口径漂移。
///
/// 自动识别两种形状：
/// - Goodreads 导出（含 `Exclusive Shelf` / `My Rating` 列）；
/// - 通用 / Notion 导出（标题列名接受当前语言显示名与 title/name）。
///
/// 找不到标题列时返回 null（调用方提示用户），其余情况返回书单
/// （可能为空列表）。
List<Book>? parseBooksCsv(String content) {
  final rows = parseCsvText(content);
  if (rows.isEmpty) return null;
  final headers = rows.first.map((e) => e.toString()).toList();
  final idx = <String, int>{};
  for (var i = 0; i < headers.length; i++) {
    idx[headers[i].trim().toLowerCase()] = i;
  }
  int? col(List<String> names) {
    for (final n in names) {
      final v = idx[n.toLowerCase()];
      if (v != null) return v;
    }
    return null;
  }

  final isGoodreads =
      idx.containsKey('exclusive shelf') || idx.containsKey('my rating');
  return isGoodreads ? _parseGoodreads(rows, col) : _parseGeneric(rows, col);
}

String _cell(List<dynamic> row, int? i) {
  if (i == null || i >= row.length) return '';
  return (row[i] ?? '').toString().trim();
}

double _parseRating(String s) {
  final stars = '★'.allMatches(s).length;
  if (stars > 0) return stars.toDouble();
  return double.tryParse(s) ?? 0;
}

double _parseProgress(String s) {
  final m = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(s);
  if (m != null) return double.parse(m.group(1)!);
  return 0;
}

BookStatus _parseStatus(String s) {
  final t = s.trim();
  bool hits(List<String> labels) => labels.contains(t);
  if (hits([appLoc.s_b9bf9b53, 'reading', 'currently-reading'])) {
    return BookStatus.reading;
  }
  if (hits([appLoc.s_300a32bd, 'finished', 'read'])) {
    return BookStatus.finished;
  }
  if (hits([
    appLoc.s_0f4d9c68,
    'abandoned',
    'dropped',
    appLoc.s_eba88d83,
    'shelved',
    'paused',
  ])) {
    return BookStatus.shelved;
  }
  if (hits([appLoc.s_fc39b00e, 'borrowed'])) return BookStatus.reading;
  return BookStatus.wish;
}

List<Book>? _parseGeneric(
    List<List<dynamic>> rows, int? Function(List<String>) col) {
  final cTitle = col([appLoc.s_04a1b347, 'title', 'name']);
  if (cTitle == null) return null;
  final cAuthor = col([appLoc.s_22760472, 'author', 'authors']);
  final cStatus = col([appLoc.s_759fb403, 'status']);
  final cRating = col([appLoc.s_8331377a, 'rating']);
  final cProgress = col([appLoc.s_3db59388, 'progress']);
  final cCategory = col([appLoc.s_b32f0afe, 'category']);
  final cPublisher = col([appLoc.s_9e160a69, 'publisher']);

  final books = <Book>[];
  for (final row in rows.skip(1)) {
    final title = _cell(row, cTitle);
    if (title.isEmpty) continue;
    books.add(
      Book.create(title: title, source: BookSource.notion).copyWith(
        authors: cAuthor != null ? [_cell(row, cAuthor)] : const [],
        publisher: cPublisher != null ? _cell(row, cPublisher) : null,
        categoryPrimary: cCategory != null ? _cell(row, cCategory) : null,
        status: _parseStatus(_cell(row, cStatus)),
        rating: _parseRating(_cell(row, cRating)),
        progressPercent: _parseProgress(_cell(row, cProgress)),
      ),
    );
  }
  return books;
}

List<Book>? _parseGoodreads(
    List<List<dynamic>> rows, int? Function(List<String>) col) {
  final cTitle = col(['title']);
  if (cTitle == null) return null;
  final cAuthor = col(['author', 'authors']);
  final cRating = col(['my rating']);
  final cShelf = col(['exclusive shelf']);
  final cIsbn = col(['isbn13', 'isbn']);
  final cPages = col(['number of pages']);
  final cPublisher = col(['publisher']);
  final cYear = col(['year published', 'original publication year']);
  final cShelves = col(['bookshelves']);

  BookStatus shelfToStatus(String s) => switch (s.trim().toLowerCase()) {
        'read' => BookStatus.finished,
        'currently-reading' => BookStatus.reading,
        'to-read' => BookStatus.wish,
        _ => BookStatus.wish,
      };

  final books = <Book>[];
  for (final row in rows.skip(1)) {
    final title = _cell(row, cTitle);
    if (title.isEmpty) continue;
    final isbn = cIsbn != null ? _cell(row, cIsbn) : '';
    books.add(
      Book.create(title: title, source: BookSource.goodreads).copyWith(
        authors: cAuthor != null
            ? _cell(row, cAuthor)
                .split(RegExp(r'\s+and\s+|;'))
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList()
            : const [],
        publisher: cPublisher != null ? _cell(row, cPublisher) : null,
        isbn13: isbn.isNotEmpty ? isbn : null,
        pageCount: cPages != null ? int.tryParse(_cell(row, cPages)) : null,
        publishedAt: cYear != null ? _cell(row, cYear) : null,
        rating: cRating != null ? _parseRating(_cell(row, cRating)) : 0,
        status:
            cShelf != null ? shelfToStatus(_cell(row, cShelf)) : BookStatus.wish,
        tags: cShelves != null
            ? _cell(row, cShelves)
                .split(',')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList()
            : const [],
      ),
    );
  }
  return books;
}
