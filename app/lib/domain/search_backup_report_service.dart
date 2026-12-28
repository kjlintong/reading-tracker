import 'dart:convert';

import '../data/backup.dart';
import '../data/database.dart';
import '../data/date_range.dart';
import '../data/report_pipeline.dart';
import '../models/book.dart';
import 'book_service.dart';
import 'common.dart';
import 'plan_note_service.dart';

/// 跨书籍/笔记统一检索（Phase 1：结构化过滤 + 关键词，不建向量库）。
class SearchService {
  final BookService _books;
  final NoteService _notes;
  SearchService(this._books, this._notes);

  Future<PagedResult<Book>> searchBooks(
    BookQuery query, {
    PageRequest page = const PageRequest(),
  }) =>
      _books.search(query, page: page);

  /// 笔记检索不在这里做权限判断——门控由调用方（Facade）负责，
  /// 本服务只管检索本身，避免两处口径漂移。
  Future<PagedResult<NoteWithBook>> searchNotes({
    String? keyword,
    String? bookId,
    PageRequest page = const PageRequest(),
  }) =>
      _notes.search(keyword: keyword, bookId: bookId, page: page);
}

/// 备份编排服务：导出/校验/恢复的统一入口。
///
/// 文件落盘（Android MediaStore / Windows 文件系统）是平台适配层的事，
/// 本服务只处理数据本身：整库快照编解码与恢复语义
/// （清空再写回 + 兼容 v1，见 BookRepository.restoreTables）。
class BackupService {
  final BookRepository _repo;
  BackupService(this._repo);

  /// 导出整库备份 JSON 字符串（formatVersion 2）。
  Future<String> exportJson({DateTime? now}) async {
    final data = await _repo.dumpTables();
    return jsonEncode(BackupCodec.build(data: data, now: now ?? DateTime.now()));
  }

  /// 校验备份内容但不写入。返回各表行数与导出时间。
  ({Map<String, int> counts, String? exportedAt}) inspect(String raw) {
    final parsed = BackupCodec.parse(raw);
    if (parsed == null) {
      throw ServiceError.invalidArgument('unrecognized backup format');
    }
    return (
      counts: {for (final e in parsed.data.entries) e.key: e.value.length},
      exportedAt: parsed.exportedAt,
    );
  }

  /// 恢复备份。调用方应先导出当前库快照留退路（backup_page 已做）。
  Future<Map<String, int>> restoreJson(String raw) async {
    final parsed = BackupCodec.parse(raw);
    if (parsed == null) {
      throw ServiceError.invalidArgument('unrecognized backup format');
    }
    return _repo.restoreTables(parsed.data);
  }
}

/// 报告服务：报告数据切片/事实计算的统一入口。
/// 复用 report_pipeline 五段式（切片→事实→解释→校验→成稿）的前两段；
/// LLM 调用与渲染仍在 UI/自动报告服务，数字口径以本层为准。
class ReportService {
  final BookRepository _repo;
  ReportService(this._repo);

  Future<ReportBundle> buildBundle(StatsRange range) async {
    final books = await _repo.all();
    return buildReportBundle(repo: _repo, books: books, range: range);
  }

  Future<List<Map<String, dynamic>>> history({int limit = 20}) =>
      _repo.reports(limit: limit);

  Future<Map<String, dynamic>?> latestOf(String period) =>
      _repo.latestReportOf(period);
}
