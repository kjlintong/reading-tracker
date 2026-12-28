/// Phase 1 领域服务层统一出口。
///
/// UI 与未来 Local Bridge / MCP 共用同一套业务口径；
/// 底层仍是 BookRepository，增量抽离、零行为退化。
library;

export 'book_service.dart';
export 'common.dart';
export 'history_stats_service.dart';
export 'permission_service.dart';
export 'plan_note_service.dart';
export 'read_api_facade.dart';
export 'search_backup_report_service.dart';
