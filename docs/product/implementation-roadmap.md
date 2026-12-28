# Readnest 2.0 实施路线图（Implementation Roadmap）

> 本路线图基于 Phase 0 审计结果制定，严格遵循 `PLAN-BRIEF.md` 的优先级顺序：
> **审计 → Windows 兼容审计 → 数据层与领域服务 → Windows 基础版 → Python Local API → MCP 只读 → 单一可靠 Reading Agent → 基础安全与评测 → 国际化与公开发布。**

---

## 一、Phase 1：Agent-Ready Data Layer（可执行任务拆分）

**目标**：在不破坏 Android 现有功能与旧备份兼容性的前提下，修复审计发现的关键数据/隐私缺陷，建立统一领域服务层与第一阶段只读接口契约。

**分支策略**：从 `main` 切出 `phase1-data-layer`，按子任务拆分为多个小 PR，禁止一次性大重写。

### 1.1 任务拆分与验收标准

| # | 任务 | 主要涉及路径 | 依赖 / 审批 | 验收标准（Definition of Done） |
|---|---|---|---|---|
| **P1-01** | **建立 CI 与统一 Flutter/Dart 基线** | `.github/workflows/ci.yml`、`app/l10n.yaml`、`README.md` | **需决策 ADR-001**（固定 Flutter 3.24.5 或升级） | PR 自动执行 `flutter pub get`、`flutter gen-l10n`、`flutter analyze`、`flutter test`；文档与 `l10n.yaml`、`codemagic.yaml` 版本说明一致。 |
| **P1-02** | **清理死依赖与修正隐私门控/文案** | `app/android/app/build.gradle:92`、`proguard-rules.pro`、`app/lib/main.dart:124-160`、`app/lib/l10n/app_*.arb`、`app/lib/ai/search_client.dart` | 移除 Android ML Kit 死依赖需回归 APK 构建；**改隐私/弹窗文案需 Ryan 确认** | ① 无 `com.google.mlkit` 残留依赖；② 首次启动隐私弹窗点「不同意」后**不**执行 `runAutoReportsIfDue` 与 `AutoBackup.runIfDue`；③ `imageUploadConsentBody` 5 语种如实表述持久化授权语义（或提供单次/记住选项）；④ `SearchClient` 不再同时双发无关厂商认证头。 |
| **P1-03** | **修复设置启动加载漏键 & 安全 ID** | `app/lib/providers.dart:400-411`、`app/lib/models/book.dart:132`、`app/lib/data/seed_import.dart:123` | 无（向后兼容存量 ID） | ① `search_key`/`search_endpoint`/`search_headers`/`auto_shelve_enabled`/`auto_backup_enabled`/`auto_backup_interval_days` 在冷启动正确装载；② 连续快速创建 100 本 `Book.create()` / `Note` 无 ID 碰撞（新增单测验证）；③ CSV 导入兼容 `\r\n` 与 UTF-8 BOM。 |
| **P1-04** | **修复备份范围与恢复语义（Backup v2）** | `app/lib/data/backup.dart`、`app/lib/data/database.dart:1144-1170`、`app/lib/ui/backup_page.dart` | **必须先经 Ryan 确认（ADR-002：涉及备份格式与覆盖恢复语义）** | ① `BackupCodec.tables` 纳入 `reading_plans`（评估 `import_batches`）；② 保留解析 `formatVersion: 1` 旧备份的能力；③ 明确并实现 `replace` 模式（事务内清空再写入）与恢复前自动快照；④ 增加真实数据导出→修改/删除→恢复的往返集成测试（覆盖全部表与旧版 v1 备份）；⑤ 恢复后提醒重排正确。 |
| **P1-05** | **定义统一 DTO、分页、时间与错误处理契约** | `app/lib/domain/common/`（新建） | 无 | 定义 `PageRequest`、`PagedResult<T>`、`ServiceError`/`ServiceResult<T>`、`BookQuery`、`DateRange` 规范；明确区分 UTC 时间戳与日历日期 `YYYY-MM-DD`。 |
| **P1-06** | **抽离核心领域服务层（9 个服务）** | `app/lib/domain/`（新建）、`app/lib/data/database.dart`、`app/lib/providers.dart` | P1-05 | 实现 `BookService`、`ReadingHistoryService`、`ReadingProgressService`、`ReadingStatsService`、`ReadingPlanService`、`NoteService`、`SearchService`、`BackupService`、`ReportService` 与 `PermissionService`；`BookService` 支持分页与 `findDuplicate` 指纹一致化；`ReadingStatsService` 按 `StatsRange` 严格口径计算（无数据返回 `null`）；`ReadingPlanService` 修正跨周期活跃计划过滤逻辑。 |
| **P1-07** | **实现第一阶段 6 个只读接口 Facade** | `app/lib/domain/read_api_facade.dart`（新建） | P1-06 | 实现并导出可序列化 JSON DTO：`search_books`、`get_book_details`、`get_reading_history`、`get_reading_stats`、`search_notes`（受 `notes_access` 独立开关门控，默认拒绝）、`get_reading_plans`；均不含删除/任意 SQL 能力。 |
| **P1-08** | **报告/AI 请求 `PayloadBuilder` 白名单化与隐私文档对齐** | `app/lib/data/report_pipeline.dart`、`docs/06`、`docs/07`、`store/web/privacy*.html`、`README.md` | **需 Ryan 确认对外隐私表述** | ① 核定并统一 `bookList` + `nextCandidates` 上限（≤40 或如实披露）；② `PayloadBuilder` 单元测试断言不含 `notes`/`review`/`summary`/`highlights`/封面/密钥；③ 补全 AI 推荐、画像标签、搜索、检查更新的隐私披露；④ 修复 `docs/06` §5 漏写自动备份段与 `app_info.dart:41` 过期注释；⑤ `report_pipeline` 修复 `minutes`/`streak` 周期口径。 |
| **P1-09** | **核心 UI 逐步迁移至 Domain Services（零行为退化）** | `app/lib/ui/` 相关 13 个文件 | P1-06 | UI 不再承载 CSV 解析、报告编排、备份校验等业务逻辑；保留原有交互与外观；Android 核心回归清单全部通过。 |
| **P1-10** | **Phase 1 单元测试与兼容性回归** | `app/test/domain/`（新建）、原有 53 个测试 | P1-03~P1-09 | 新增覆盖 9 个领域服务、6 个只读接口、授权门控、分页、ID 唯一性、统计口径、Report `PayloadBuilder` 白名单、Backup v1→v2 往返恢复的单元测试；全部通过且 `flutter analyze` 零新增告警；Android APK 可正常构建与覆盖安装升级（不丢旧数据）。 |

### 1.2 Phase 1 明确不做

- 不建设向量数据库 / RAG / 知识图谱。
- 不引入 Python 进程或 MCP Server。
- 不做账号系统、云后端或强制云同步。
- 不删除现有 Android 用户功能，不做大规模 UI 视觉重设计。

---

## 二、Phase 2–7 概要

### Phase 2：Windows Desktop 基础版
- **目标**：将现有 `app/windows/` 模板升级为可用、品牌完整的 Windows 桌面管理中心（非 Android UI 放大版）。
- **关键任务**：
  - 品牌化改造：`BINARY_NAME`、`main.cpp` 窗口标题、`Runner.rc` 版本元数据、`app_icon.ico`。
  - 补齐 `sqlite3.dll` 打包策略（`sqlite3_flutter_libs` 或 CMake 打包），完成干净 Windows 环境实机验证。
  - 实测报告 [`windows-compatibility-audit.md`](../architecture/windows-compatibility-audit.md) 第四节的全部 10 项验证清单。
  - 抽象平台适配器：Windows 活库放 `getApplicationSupportDirectory()`（避免 OneDrive 冲突），备份放可见 `Documents/Readnest/backups/`；隔离相机入口与 Android 专有系统设置项；桌面端另存图片替代/兜底 `gal`。
  - 桌面端导航与核心界面：`NavigationRail` 侧边栏、宽屏书籍表格/筛选/双栏详情、批量导入、统计分析、笔记检索、计划管理、备份恢复。
- **验收要点**：Windows Release 包可独立启动、导入 Android 导出的备份、增删改查无崩溃、重启不丢密钥与数据。

### Phase 3：Python Local API 与 Agent Infrastructure
- **目标**：在 Windows 端建立可测试、受认证、不直接碰 SQLite 的 Python 基础设施层。
- **关键任务**：
  - 初始化 Python 工程（FastAPI、Pydantic、pytest），版本化 API（`/v1/...`）。
  - 实现 `Local Bridge`（Flutter 唯一写入者；Python 仅调用 Flutter 只读 DTO 接口，绝不直接读写 `reading_tracker.db`）。
  - 安全基线：仅绑定 `127.0.0.1`/本机通道、每次启动随机高熵 Token 认证、`Origin`/Host 校验、请求超时与错误码标准化。
  - 基础日志与执行追踪（Request/Workflow ID、耗时、错误分类；严禁写入笔记正文、密钥与 Token）。
  - 提供服务启停、健康检查与状态指示（集成到 Windows 设置页）。
- **验收要点**：pytest 接口测试全绿；未携带 Token/非法来源请求被拒绝；关闭 Flutter 时明确返回不可用而不读 `.db`。

### Phase 4：MCP Server（只读优先）
- **目标**：让外部 AI Agent（如 Claude Desktop 等）在用户授权内安全查询本地阅读数据。
- **关键任务**：
  - 使用官方 MCP Python SDK 实现 MCP Server。
  - 暴露第一阶段 6 个只读 Tools + 只读 Resources（阅读画像/年度统计/计划摘要）+ Prompts（年度回顾/月度总结模板）。
  - 参数强校验、统一错误处理、调用审计日志；严格执行 `notes_access` 独立授权。
  - **禁止**：任意 SQL、任意文件读取、删除工具。
  - 至少完成 1 个真实 MCP 客户端连接与端到端调用验证（不把未验证客户端写成已支持）。
- **验收要点**：工具单元测试通过；未授权时 `search_notes` 明确拒绝；至少一个真实客户端截图/记录验证完成。

### Phase 5：内置 Reading Agent（单 Agent 先行）
- **目标**：提供少量完整、可靠、数字可核验的 AI 工作流（不做多 Agent，不堆聊天窗口）。
- **关键任务**：
  - 工作流 A — **Reading Planner**：基于书架/在读/计划生成可执行计划；不推荐已读完且不适合重读的书；严格区分「书库内」与「外部推荐」；**写入计划前必须经用户确认**。
  - 工作流 B — **Reading Analyst**：所有数字取自 `get_reading_stats`，明确区分事实与解释；延续占位符/校验层防止编造。
  - 工作流 C — **Knowledge Review**：检索与回顾笔记必须附来源书名/章节/页码；无证据时明说；未授权时禁止访问笔记正文。
- **验收要点**：三个工作流均有明确输入/输出 schema 与端到端可复现案例；写入确认流与未授权阻断实测通过。

### Phase 6：Evaluation / Security / 工程化
- **目标**：具备可量化的 AI 应用工程质量与安全保障。
- **关键任务**：
  - 建立固定评测集与自动评估脚本（任务成功率、工具选择/参数准确率、检索质量、Groundedness、数字准确度、权限合规、延迟、Token/成本）。
  - 安全与红队测试：书名/笔记/网页摘要中的提示词注入、越权读笔记、非本机请求伪造、超范围工具调用。
  - Observability：完善 Request/Workflow ID、模型、Prompt 版本、工具耗时、Token/成本记录（敏感内容脱敏）。
  - 补全 Windows/Python/Flutter CI 与发布打包流程。

### Phase 7：国际化与公开发布
- **目标**：以诚实、高质量的开源产品与 AI Agent 工程作品集面向海外发布。
- **关键任务**：
  - 更新英文优先的 README、ROADMAP、架构图、隐私政策与官网（未完成能力明确标注 `planned` / `in development`）。
  - 准备真实运行截图、端到端演示视频（含 Android→Windows 备份迁移 + MCP 只读调用 + Reading Agent 演示）。
  - 撰写英文 Case Study 与 GitHub Release。

---

## 三、暂缓事项（Scope Guard）

以下方向在 Phase 1–7 近期内明确不做：
- 强制云同步、账号系统、自建云后端
- 多 Agent 编排、复杂向量库 / 知识图谱
- 社交社区、付费订阅、大规模营销
- iOS / macOS / Linux 同步适配
- Agent 任意写入或删除权限、将本地库直接暴露给远程 Agent
