import '../data/database.dart';
import '../models/book.dart';
import '../models/enums.dart';
import 'common.dart';

/// 书籍查询条件（search_books 的参数契约）。
class BookQuery {
  final String? keyword;
  final BookStatus? status;
  final BookSource? source;
  final String? category;
  final String? tag;

  /// 只看某年读完的书（按 finishedAt 年份）。
  final int? finishedYear;

  /// SQL orderBy（书架排序用）；null 用仓库默认序。
  final String? orderBy;

  const BookQuery({
    this.keyword,
    this.status,
    this.source,
    this.category,
    this.tag,
    this.finishedYear,
    this.orderBy,
  });
}

/// 书籍领域服务：查询/分页/去重与写入的统一入口。
///
/// 底层仍是 [BookRepository]（增量抽离，不推倒重写）；
/// 本层负责参数契约、分页与「落库前归一化分类」这类业务规则，
/// UI 与未来 Local Bridge 共用同一口径。
class BookService {
  final BookRepository _repo;
  BookService(this._repo);

  Future<PagedResult<Book>> search(
    BookQuery query, {
    PageRequest page = const PageRequest(),
  }) async {
    var books = await _repo.all(
      status: query.status,
      source: query.source,
      category: query.category,
      tag: query.tag,
      keyword: query.keyword,
      orderBy: query.orderBy ?? 'updatedAt DESC',
    );
    final year = query.finishedYear;
    if (year != null) {
      books = books
          .where((b) =>
              b.status == BookStatus.finished &&
              (b.finishedAt?.startsWith('$year-') ?? false))
          .toList();
    }
    return page.paginate(books);
  }

  /// 内部 UI 全量列表（书架/阅历）：不分页。外部 Agent 走 [search]
  /// 的分页契约（上限 200），内部界面截断到 200 本是行为退化。
  Future<List<Book>> listAll(BookQuery query) async {
    final result = await _repo.all(
      status: query.status,
      source: query.source,
      category: query.category,
      tag: query.tag,
      keyword: query.keyword,
      orderBy: query.orderBy ?? 'updatedAt DESC',
    );
    final year = query.finishedYear;
    if (year == null) return result;
    return result
        .where((b) =>
            b.status == BookStatus.finished &&
            (b.finishedAt?.startsWith('$year-') ?? false))
        .toList();
  }

  Future<Book> getById(String id) async {
    final book = await _repo.byId(id);
    if (book == null) {
      throw ServiceError.notFound('book not found: $id');
    }
    return book;
  }

  Future<Book?> findDuplicate(Book book) => _repo.findDuplicate(book);

  /// 写入前统一归一化分类（Book.withNormalizedCategory 的约定：
  /// 所有落库路径必须先过这一步）。
  Future<void> insert(Book book) => _repo.insert(book.withNormalizedCategory());

  Future<int> insertMany(List<Book> books, {bool skipDuplicates = true}) =>
      _repo.insertMany(
        books.map((b) => b.withNormalizedCategory()).toList(),
        skipDuplicates: skipDuplicates,
      );

  Future<void> update(Book book) => _repo.update(book.withNormalizedCategory());

  Future<void> delete(String id) => _repo.delete(id);
}

/// 阅读进度/状态流转的唯一入口。
///
/// 统一刷新 lastProgressAt（进度信号），与 lastReadAt（阅读行为信号）
/// 分开维护，理由见 Book 模型注释。
class ReadingProgressService {
  final BookRepository _repo;
  ReadingProgressService(this._repo);

  Future<Book> updateProgress(
    String bookId, {
    double? progressPercent,
    int? currentPage,
    BookStatus? status,
    DateTime? now,
  }) async {
    final book = await _repo.byId(bookId);
    if (book == null) {
      throw ServiceError.notFound('book not found: $bookId');
    }
    final at = now ?? DateTime.now();
    var percent = progressPercent ?? book.progressPercent;
    if (percent < 0 || percent > 100) {
      throw ServiceError.invalidArgument(
          'progressPercent must be within 0..100');
    }
    final nextStatus = status ?? book.status;
    if (nextStatus == BookStatus.finished) percent = 100;

    var updated = book.copyWith(
      progressPercent: percent,
      currentPage: currentPage,
      status: nextStatus,
      startedAt: (nextStatus == BookStatus.reading && book.startedAt == null)
          ? at.toIso8601String()
          : book.startedAt,
      finishedAt: (nextStatus == BookStatus.finished && book.finishedAt == null)
          ? at.toIso8601String()
          : book.finishedAt,
    );
    updated = updated.withProgressNow(at);
    await _repo.update(updated);
    return updated;
  }
}
