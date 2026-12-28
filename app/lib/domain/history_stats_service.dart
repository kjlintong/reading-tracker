import '../data/database.dart';
import '../data/date_range.dart';
import '../data/stats_aggregate.dart';
import '../models/book.dart';
import '../models/enums.dart';
import 'common.dart';

/// 阅读历史服务：阅读日志的查询与写入。
class ReadingHistoryService {
  final BookRepository _repo;
  ReadingHistoryService(this._repo);

  Future<PagedResult<ReadingLog>> history({
    DateRange range = const DateRange(),
    String? bookId,
    PageRequest page = const PageRequest(),
  }) async {
    final r = range.validated();
    final logs = await _repo.allLogs(
      bookId: bookId,
      dateFrom: r.from,
      dateTo: r.to,
    );
    return page.paginate(logs);
  }

  Future<List<ReadingLog>> logsOf(String bookId) => _repo.logsOf(bookId);

  Future<void> addLog(ReadingLog log) async {
    if (log.durationMin < 0) {
      throw ServiceError.invalidArgument('durationMin must not be negative');
    }
    await _repo.addLog(log);
  }

  Future<Set<String>> loggedBookIds(StatsRange range) =>
      _repo.loggedBookIds(range);
}

/// 阅读统计服务：与统计页/报告同源的确定性计算。
///
/// 数字全部由本地代码算（架构红线 5），算不出的给 null 不塞 0。
/// 区间口径复用 [StatsRange.containsBook]，分布复用 stats_aggregate
/// 的纯 Dart 实现，与 SQL 版有交叉验证测试锁死一致性。
class ReadingStatsService {
  final BookRepository _repo;
  ReadingStatsService(this._repo);

  Future<Map<String, dynamic>> stats(StatsRange range) async {
    final all = await _repo.all();
    final books = all.where(range.containsBook).toList();
    final activity = await _repo.readingActivity(range);
    final status = statusCountsOf(books);
    return {
      'range': {
        'label': range.label,
        'from': range.from?.toIso8601String(),
        'to': range.to?.toIso8601String(),
        if (range.note != null) 'note': range.note,
      },
      'totalBooks': books.length,
      'statusCounts': {
        for (final s in BookStatus.values) s.storageValue: status[s] ?? 0,
      },
      'categoryDistribution': categoryDistributionOf(books),
      'sourceDistribution': sourceDistributionOf(books),
      'ratingBuckets': [
        for (final b in ratingBucketsOf(books))
          {'stars': b['stars'], 'count': b['count']},
      ],
      'progressBuckets': progressBucketsOf(books),
      'averageRating': averageRatingOf(books),
      'finishedCount': status[BookStatus.finished] ?? 0,
      'noteCount': await _repo.noteCount(),
      'readingMinutes': activity.minutes,
      // null = 该区间给不出活跃天数（见 ReadingActivity 说明），不塞 0
      'activeDays': activity.activeDays,
      if (activity.note != null) 'activityNote': activity.note,
      'streakDays': await _repo.readingStreakDays(),
      'totalReadingMinutes': await _repo.totalReadingMinutes(),
    };
  }
}
