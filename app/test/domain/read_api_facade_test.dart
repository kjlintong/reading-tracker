import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:reading_tracker/data/database.dart';
import 'package:reading_tracker/data/date_range.dart';
import 'package:reading_tracker/domain/domain.dart';
import 'package:reading_tracker/models/book.dart';
import 'package:reading_tracker/models/enums.dart';
import 'package:reading_tracker/models/reading_plan.dart';

/// Phase 1 领域服务层 + 只读 Facade 契约测试。
/// 重点锁死：分页、权限门控（默认拒绝）、DTO 不含私人笔记、
/// 统计口径、错误信封。
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;

  late Database raw;
  late BookRepository repo;
  late ReadApiFacade api;

  const now = '2026-12-01T10:00:00.000Z';

  Book book(String id, String title,
          {BookStatus status = BookStatus.wish,
          String? category,
          String? finishedAt,
          double rating = 0,
          String? review}) =>
      Book(
        id: id,
        title: title,
        authors: const ['作者甲'],
        status: status,
        categoryPrimary: category,
        finishedAt: finishedAt,
        rating: rating,
        review: review,
        createdAt: now,
        updatedAt: now,
      );

  setUp(() async {
    raw = await databaseFactory.openDatabase(inMemoryDatabasePath);
    final appDb = AppDatabase.forTest(raw);
    await appDb.createSchema(raw);
    repo = BookRepository(appDb);
    api = ReadApiFacade(repo);

    await repo.insert(book('b1', '置身事内',
        status: BookStatus.finished,
        category: '经济',
        finishedAt: '2026-03-01T00:00:00.000Z',
        rating: 4.5,
        review: '私人读后感'));
    await repo.insert(book('b2', '人类简史',
        status: BookStatus.reading, category: '历史'));
    await repo.insert(book('b3', '三体', category: '文学'));
    await repo.addNote(const Note(
      id: 'n1',
      bookId: 'b1',
      type: NoteType.thought,
      content: '政府与市场边界的思考',
      createdAt: now,
    ));
    await repo.addLog(const ReadingLog(
      id: 'l1',
      bookId: 'b2',
      date: '2026-12-01',
      durationMin: 45,
      note: '私人批注',
    ));
    await repo.upsertPlan(const ReadingPlan(
      id: 'p1',
      kind: PlanKind.dailyMinutes,
      dailyMinutes: 30,
      createdAt: now,
    ));
  });

  tearDown(() async => raw.close());

  group('search_books', () {
    test('关键词与状态过滤、分页 total 正确', () async {
      final r = await api.call('search_books', {'query': '简史'});
      expect(r['total'], 1);
      expect((r['items'] as List).single['title'], '人类简史');

      final page = await api.call('search_books', {'limit': 2, 'offset': 2});
      expect(page['total'], 3);
      expect((page['items'] as List).length, 1);
      expect(page['hasMore'], isFalse);
    });

    test('摘要 DTO 不含私人笔记字段', () async {
      final r = await api.call('search_books', {});
      for (final item in r['items'] as List) {
        expect(item.containsKey('review'), isFalse);
        expect(item.containsKey('summary'), isFalse);
        expect(item.containsKey('highlights'), isFalse);
      }
    });

    test('非法 status 返回错误信封', () async {
      final r = await api.call('search_books', {'status': 'bogus'});
      expect(r['error']['code'], 'invalid_argument');
    });

    test('limit 超上限被钳制、负数报错', () async {
      final r = await api.call('search_books', {'limit': 9999});
      expect(r['limit'], PageRequest.maxLimit);
      final bad = await api.call('search_books', {'limit': 0});
      expect(bad['error']['code'], 'invalid_argument');
    });
  });

  group('get_book_details 权限', () {
    test('默认不含笔记正文', () async {
      final r = await api.call('get_book_details', {'book_id': 'b1'});
      expect(r['title'], '置身事内');
      expect(r.containsKey('review'), isFalse);
    });

    test('include_notes 未授权被拒绝，授权后可读', () async {
      final denied = await api
          .call('get_book_details', {'book_id': 'b1', 'include_notes': true});
      expect(denied['error']['code'], 'permission_denied');

      await api.permissions.setGranted(PermissionScope.notesAccess, true);
      final ok = await api
          .call('get_book_details', {'book_id': 'b1', 'include_notes': true});
      expect(ok['review'], '私人读后感');
    });

    test('不存在的书返回 not_found', () async {
      final r = await api.call('get_book_details', {'book_id': 'nope'});
      expect(r['error']['code'], 'not_found');
    });
  });

  group('search_notes 权限', () {
    test('默认拒绝（不以空结果冒充无笔记）', () async {
      final r = await api.call('search_notes', {'query': '政府'});
      expect(r['error']['code'], 'permission_denied');
    });

    test('授权后可检索并带书名', () async {
      await api.permissions.setGranted(PermissionScope.notesAccess, true);
      final r = await api.call('search_notes', {'query': '政府'});
      expect(r['total'], 1);
      expect((r['items'] as List).single['bookTitle'], '置身事内');
    });
  });

  group('get_reading_history / stats / plans', () {
    test('历史按日期过滤且不含私人批注', () async {
      final r = await api.call('get_reading_history',
          {'date_from': '2026-12-01', 'date_to': '2026-12-01'});
      expect(r['total'], 1);
      expect((r['items'] as List).single.containsKey('note'), isFalse);

      final empty = await api.call('get_reading_history',
          {'date_from': '2026-01-01', 'date_to': '2026-01-31'});
      expect(empty['total'], 0);
    });

    test('统计口径：状态计数与完成数', () async {
      final r = await api.call('get_reading_stats', {'range': 'all'});
      expect(r['totalBooks'], 3);
      expect(r['finishedCount'], 1);
      expect(r['statusCounts']['reading'], 1);
      expect(r['noteCount'], 1);
    });

    test('统计 year 缺参数报错', () async {
      final r = await api.call('get_reading_stats', {'range': 'year'});
      expect(r['error']['code'], 'invalid_argument');
    });

    test('计划列表带进度', () async {
      final r = await api.call('get_reading_plans', {});
      expect(r['total'], 1);
      expect((r['items'] as List).single['progress'], isNotNull);
    });

    test('未知工具报错', () async {
      final r = await api.call('delete_everything', {});
      expect(r['error']['code'], 'invalid_argument');
    });
  });

  group('领域服务', () {
    test('ReadingProgressService 完成流转刷新信号', () async {
      final svc = ReadingProgressService(repo);
      final updated = await svc.updateProgress('b2',
          status: BookStatus.finished,
          now: DateTime.utc(2026, 12, 2));
      expect(updated.progressPercent, 100);
      expect(updated.finishedAt, isNotNull);
      expect(updated.lastProgressAt, isNotNull);
      // 进度信号与阅读行为信号分开：改进度不刷 lastReadAt
      expect(updated.lastReadAt, isNull);
    });

    test('进度越界报错', () async {
      final svc = ReadingProgressService(repo);
      expect(
        () => svc.updateProgress('b2', progressPercent: 120),
        throwsA(isA<ServiceError>()),
      );
    });

    test('BackupService 导出→校验→恢复往返', () async {
      final svc = BackupService(repo);
      final json = await svc.exportJson(now: DateTime.utc(2026, 12, 2));
      final info = svc.inspect(json);
      expect(info.counts['books'], 3);
      expect(info.counts['reading_plans'], 1);

      await repo.delete('b3');
      final counts = await svc.restoreJson(json);
      expect(counts['books'], 3);
      expect(await repo.byId('b3'), isNotNull);
    });

    test('BackupService 拒绝来路不明格式', () {
      final svc = BackupService(repo);
      expect(() => svc.inspect('{"hello":1}'),
          throwsA(isA<ServiceError>()));
    });

    test('ReadingStatsService 区间口径', () async {
      final svc = ReadingStatsService(repo);
      final r = await svc.stats(StatsRange.year(2026));
      expect(r['finishedCount'], 1);
    });
  });
}
