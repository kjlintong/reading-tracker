import '../data/database.dart';
import '../models/book.dart';
import '../models/enums.dart';
import '../models/reading_plan.dart';
import 'common.dart';
import 'permission_service.dart';

/// 阅读计划服务：计划 CRUD 与完成度计算的统一入口。
/// 完成度判定复用 BookRepository.planProgress（唯一判定入口，见其注释）。
class ReadingPlanService {
  final BookRepository _repo;
  ReadingPlanService(this._repo);

  Future<List<ReadingPlan>> plans({bool includeDone = true}) async {
    final all = await _repo.plans();
    return includeDone ? all : all.where((p) => !p.done).toList();
  }

  Future<List<PlanProgress>> activeProgress() => _repo.activePlanProgress();

  Future<PlanProgress> progressOf(ReadingPlan plan) => _repo.planProgress(plan);

  Future<void> upsert(ReadingPlan plan) => _repo.upsertPlan(plan);

  Future<void> delete(String id) => _repo.deletePlan(id);
}

/// 笔记服务。笔记正文是高敏感内容：
/// - App 内部 UI 直接使用本服务（用户自己的数据，用户自己的界面）；
/// - 面向外部 Agent 的读取必须经 [PermissionService.requireNotesAccess]，
///   由 ReadApiFacade 强制，默认拒绝。
class NoteService {
  final BookRepository _repo;
  NoteService(this._repo);

  Future<List<Note>> notesOf(String bookId) => _repo.notesOf(bookId);

  Future<List<NoteWithBook>> allNotes({String? bookId}) =>
      _repo.allNotes(bookId: bookId);

  Future<List<Book>> booksWithNotes() => _repo.booksWithNotes();

  Future<int> noteCount() => _repo.noteCount();

  Future<void> add(Note note) => _repo.addNote(note);

  Future<void> update(Note note) => _repo.updateNote(note);

  Future<void> delete(String id) => _repo.deleteNote(id);

  /// 关键词检索笔记（正文/章节包含匹配，大小写不敏感）。
  /// Phase 1 不建 FTS5/向量库（路线图 P1 明确不做），
  /// 书架量级下内存过滤足够；接口形状为将来换索引预留。
  Future<PagedResult<NoteWithBook>> search({
    String? keyword,
    String? bookId,
    NoteType? type,
    PageRequest page = const PageRequest(),
  }) async {
    var notes = await _repo.allNotes(bookId: bookId);
    if (type != null) {
      notes = notes.where((n) => n.note.type == type).toList();
    }
    final kw = keyword?.trim().toLowerCase();
    if (kw != null && kw.isNotEmpty) {
      notes = notes
          .where((n) =>
              n.note.content.toLowerCase().contains(kw) ||
              (n.note.chapter?.toLowerCase().contains(kw) ?? false))
          .toList();
    }
    return page.paginate(notes);
  }
}
