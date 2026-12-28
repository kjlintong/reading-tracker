# Phase 1 领域服务层说明

> 状态：已实现（分支 `phase1-data-layer`），对应路线图 P1-05 / P1-06 / P1-07。
> P1-09（UI 逐步迁移）尚未开始，UI 仍走原有路径，零行为退化。

## 结构

`app/lib/domain/`（纯增量，底层仍是 `BookRepository`，不改数据库 schema）：

| 文件 | 内容 |
|---|---|
| `common.dart` | `PageRequest`（limit 默认 50、上限 200）、`PagedResult<T>`、`ServiceError`（稳定机器码）、`DateRange`（YYYY-MM-DD 闭区间） |
| `permission_service.dart` | `PermissionService`：`notes_access` 独立授权、默认拒绝；`image_upload` 沿用既有设置 |
| `book_service.dart` | `BookService`（查询/分页/去重/写入归一化）、`ReadingProgressService`（进度/状态流转唯一入口） |
| `history_stats_service.dart` | `ReadingHistoryService`、`ReadingStatsService`（与统计页/报告同源口径，算不出给 null） |
| `plan_note_service.dart` | `ReadingPlanService`、`NoteService`（关键词检索，Phase 1 不建 FTS/向量库） |
| `search_backup_report_service.dart` | `SearchService`、`BackupService`（导出/校验/恢复编排）、`ReportService`（报告切片/事实入口） |
| `read_api_facade.dart` | 第一阶段 6 个只读接口 + JSON DTO + 错误信封 |
| `domain.dart` | 统一出口 |

Riverpod 暴露：`readApiProvider`（`providers.dart`）。

## 只读接口契约

统一入口 `ReadApiFacade.call(tool, args)`，错误返回
`{"error": {"code": "invalid_argument|not_found|permission_denied", "message": ...}}`。

| 工具 | 参数 | 权限 |
|---|---|---|
| `search_books` | query/status/source/category/tag/year/limit/offset | — |
| `get_book_details` | book_id、include_notes | include_notes 需 notes_access |
| `get_reading_history` | date_from/date_to/book_id/limit/offset | 不含日志私人批注 |
| `get_reading_stats` | range=all\|year\|last_months\|custom、year/months/date_from/date_to | — |
| `search_notes` | query/book_id/limit/offset | **需 notes_access，默认拒绝** |
| `get_reading_plans` | include_done | — |

书籍 DTO 默认不含 `review`/`summary`/`highlights`（私人笔记正文）。

## 已知遗留

- `notes_access` 存 settings 表，会随备份迁移；Phase 3 接入外部 Agent 前应再确认。
- UI 尚未迁移到领域服务（P1-09），13 个 UI 文件仍直接用 `BookRepository`。
- 笔记检索为内存关键词匹配；量级或需求上来后再评估 FTS5（ADR-003）。
