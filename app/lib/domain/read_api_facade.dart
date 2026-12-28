import '../data/database.dart';
import '../data/date_range.dart';
import '../models/book.dart';
import '../models/enums.dart';
import 'book_service.dart';
import 'common.dart';
import 'history_stats_service.dart';
import 'permission_service.dart';
import 'plan_note_service.dart';
import 'search_backup_report_service.dart';

/// 第一阶段只读接口 Facade（P1-07）。
///
/// 这是未来 Local Bridge / MCP 的数据契约：6 个只读方法，
/// 参数与返回均为可序列化 JSON（Map），错误统一为
/// `{"error": {"code": ..., "message": ...}}` 信封。
/// 不含删除、任意 SQL、任意文件读取能力。
///
/// 权限：search_notes 与 get_book_details 的笔记正文受
/// notes_access 独立授权门控，默认拒绝。
class ReadApiFacade {
  final BookService books;
  final ReadingHistoryService history;
  final ReadingStatsService stats;
  final ReadingPlanService plans;
  final NoteService notes;
  final SearchService search;
  final PermissionService permissions;

  ReadApiFacade(BookRepository repo)
      : books = BookService(repo),
        history = ReadingHistoryService(repo),
        stats = ReadingStatsService(repo),
        plans = ReadingPlanService(repo),
        notes = NoteService(repo),
        search = SearchService(BookService(repo), NoteService(repo)),
        permissions = PermissionService(repo);

  /// 统一入口：按工具名分发，供 Local Bridge 直接映射。
  Future<Map<String, dynamic>> call(
      String tool, Map<String, dynamic> args) async {
    try {
      return switch (tool) {
        'search_books' => await searchBooks(args),
        'get_book_details' => await getBookDetails(args),
        'get_reading_history' => await getReadingHistory(args),
        'get_reading_stats' => await getReadingStats(args),
        'search_notes' => await searchNotes(args),
        'get_reading_plans' => await getReadingPlans(args),
        _ => throw ServiceError.invalidArgument('unknown tool: $tool'),
      };
    } on ServiceError catch (e) {
      return {'error': e.toJson()};
    }
  }

  Future<Map<String, dynamic>> searchBooks(Map<String, dynamic> args) async {
    final result = await search.searchBooks(
      BookQuery(
        keyword: _str(args, 'query'),
        status: _status(args),
        source: _source(args),
        category: _str(args, 'category'),
        tag: _str(args, 'tag'),
        finishedYear: _int(args, 'year'),
      ),
      page: _page(args),
    );
    return result.toJson(bookSummaryJson);
  }

  Future<Map<String, dynamic>> getBookDetails(
      Map<String, dynamic> args) async {
    final id = _str(args, 'book_id');
    if (id == null || id.isEmpty) {
      throw ServiceError.invalidArgument('book_id is required');
    }
    final book = await books.getById(id);
    final includeNotes = args['include_notes'] == true;
    if (includeNotes) await permissions.requireNotesAccess();
    return bookDetailJson(book, includeNotes: includeNotes);
  }

  Future<Map<String, dynamic>> getReadingHistory(
      Map<String, dynamic> args) async {
    final result = await history.history(
      range: DateRange(from: _str(args, 'date_from'), to: _str(args, 'date_to')),
      bookId: _str(args, 'book_id'),
      page: _page(args),
    );
    return result.toJson((log) => {
          'id': log.id,
          'bookId': log.bookId,
          'date': log.date,
          'durationMin': log.durationMin,
          'pagesFrom': log.pagesFrom,
          'pagesTo': log.pagesTo,
          'source': log.source.name,
          // log.note 是私人批注，与笔记同级，未授权不外发
        });
  }

  Future<Map<String, dynamic>> getReadingStats(
      Map<String, dynamic> args) async {
    return stats.stats(_statsRange(args));
  }

  Future<Map<String, dynamic>> searchNotes(Map<String, dynamic> args) async {
    await permissions.requireNotesAccess();
    final result = await search.searchNotes(
      keyword: _str(args, 'query'),
      bookId: _str(args, 'book_id'),
      page: _page(args),
    );
    return result.toJson((n) => {
          'id': n.note.id,
          'bookId': n.note.bookId,
          'bookTitle': n.book?.title,
          'type': n.note.type.name,
          'content': n.note.content,
          'chapter': n.note.chapter,
          'pageAt': n.note.pageAt,
          'source': n.note.source.name,
          'createdAt': n.note.createdAt,
        });
  }

  Future<Map<String, dynamic>> getReadingPlans(
      Map<String, dynamic> args) async {
    final includeDone = args['include_done'] == true;
    final list = await plans.plans(includeDone: includeDone);
    final progress = await plans.activeProgress();
    final byId = {for (final p in progress) p.plan.id: p};
    return {
      'items': [
        for (final p in list)
          {
            'id': p.id,
            'kind': p.kind.name,
            'title': p.title,
            'dailyMinutes': p.dailyMinutes,
            'bookId': p.bookId,
            'dueDate': p.dueDate,
            'done': p.done,
            'doneAt': p.doneAt,
            'createdAt': p.createdAt,
            if (byId[p.id] != null) 'progress': byId[p.id]!.toReportJson(),
          },
      ],
      'total': list.length,
    };
  }

  /* ------------------------- DTO ------------------------- */

  /// 书籍摘要：不含 review/summary/highlights（私人笔记正文）。
  static Map<String, dynamic> bookSummaryJson(Book b) => {
        'id': b.id,
        'title': b.title,
        'subtitle': b.subtitle,
        'authors': b.authors,
        'translators': b.translators,
        'publisher': b.publisher,
        'publishedAt': b.publishedAt,
        'isbn13': b.isbn13,
        'category': b.categoryPrimary,
        'tags': b.tags,
        'language': b.language,
        'pageCount': b.pageCount,
        'wordCount': b.wordCount,
        'format': b.format.name,
        'source': b.source.name,
        'status': b.status.storageValue,
        'progressPercent': b.progressPercent,
        'currentPage': b.currentPage,
        'rating': b.rating,
        'startedAt': b.startedAt,
        'finishedAt': b.finishedAt,
        'lastReadAt': b.lastReadAt,
        'isBorrowed': b.isBorrowed,
        'rereadCount': b.rereadCount,
        'createdAt': b.createdAt,
        'updatedAt': b.updatedAt,
      };

  static Map<String, dynamic> bookDetailJson(Book b,
      {bool includeNotes = false}) =>
      {
        ...bookSummaryJson(b),
        'description': b.description,
        'coverUrl': b.coverUrl,
        'sourceUrl': b.sourceUrl,
        if (includeNotes) ...{
          'review': b.review,
          'summary': b.summary,
          'highlights': b.highlights,
        },
      };

  /* ------------------------- 参数解析 ------------------------- */

  static String? _str(Map<String, dynamic> args, String key) {
    final v = args[key];
    if (v == null) return null;
    if (v is! String) {
      throw ServiceError.invalidArgument('$key must be a string');
    }
    return v.isEmpty ? null : v;
  }

  static int? _int(Map<String, dynamic> args, String key) {
    final v = args[key];
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    throw ServiceError.invalidArgument('$key must be an integer');
  }

  static PageRequest _page(Map<String, dynamic> args) => PageRequest(
        limit: _int(args, 'limit') ?? 50,
        offset: _int(args, 'offset') ?? 0,
      );

  static BookStatus? _status(Map<String, dynamic> args) {
    final v = _str(args, 'status');
    if (v == null) return null;
    for (final s in BookStatus.values) {
      if (s.storageValue == v) return s;
    }
    throw ServiceError.invalidArgument(
        'status must be one of: wish, reading, finished, shelved');
  }

  static BookSource? _source(Map<String, dynamic> args) {
    final v = _str(args, 'source');
    if (v == null) return null;
    for (final s in BookSource.values) {
      if (s.name == v) return s;
    }
    throw ServiceError.invalidArgument('unknown source: $v');
  }

  static StatsRange _statsRange(Map<String, dynamic> args) {
    final kind = _str(args, 'range') ?? 'all';
    switch (kind) {
      case 'all':
        return StatsRange.all;
      case 'year':
        final year = _int(args, 'year');
        if (year == null) {
          throw ServiceError.invalidArgument('year is required for range=year');
        }
        return StatsRange.year(year);
      case 'last_months':
        final n = _int(args, 'months') ?? 3;
        if (n <= 0) {
          throw ServiceError.invalidArgument('months must be positive');
        }
        return StatsRange.lastMonths(n);
      case 'custom':
        final from = _str(args, 'date_from');
        final to = _str(args, 'date_to');
        final a = from == null ? null : DateTime.tryParse(from);
        final b = to == null ? null : DateTime.tryParse(to);
        if (a == null || b == null) {
          throw ServiceError.invalidArgument(
              'date_from and date_to (YYYY-MM-DD) are required for range=custom');
        }
        return StatsRange.custom(a, b);
      default:
        throw ServiceError.invalidArgument(
            'range must be one of: all, year, last_months, custom');
    }
  }
}
