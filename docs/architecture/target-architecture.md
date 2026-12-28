# Readnest 2.0 目标架构（Target Architecture）

> 定位：**Local-First Personal Reading Intelligence Platform**（本地优先的个人阅读智能平台）
> 品牌表达：*"Your knowledge. Your data. Your agents."*
> 约束：严格遵循 `PLAN-BRIEF.md` 第 3 节架构红线，在现有 Flutter + SQLite 代码上做**最小、可演进改造**，不推倒重写 App。

---

## 一、架构红线（不可违反）

1. **Flutter 是核心业务数据的唯一写入者。**
2. **Python 不得绕过 Flutter 直接同时读写 App 正在使用的 SQLite 文件**（避免双进程锁冲突、迁移错位与业务规则分叉）。
3. **Android 与 Windows 各自拥有独立的本地 SQLite 数据库**，不直接共享同一 `.db` 文件；跨设备通过**经校验的备份/迁移数据包**交换。
4. **演进顺序纪律**：先审计、再设计；先数据层、再 Agent；先只读、再写入；先本地、再远程。
5. **统计纪律**：所有数量、完成率、日期、时长均由本地确定性代码计算；LLM 仅做解释与归纳，延续 `report_pipeline.dart` 五段式校验思路。
6. **最小权限与可信边界**：
   - MCP 第一阶段**只读**，不含任意 SQL、任意文件读取、删除工具。
   - 笔记/摘录/读后感（高敏感）**独立授权、默认拒绝**。
   - 导入内容、书名、网页摘要与笔记正文均视为**不可信输入**（防提示词注入）。
   - 私人笔记、API Key、认证 Token 严禁进入日志与可观测性追踪。

---

## 二、总体目标架构图

```mermaid
flowchart TB
  subgraph External["外部 AI Agents / 客户端"]
    ExtAgents["ChatGPT / Claude / Muse / Cursor"]
  end

  subgraph PythonLayer["Python Local Layer（Phase 3-6，Windows 桌面为主）"]
    MCP["MCP Server\n(官方 MCP Python SDK)\n只读 Tools + Resources + Prompts"]
    Agent["Built-in Reading Agent\n(Phase 5: 单 Agent 三工作流)"]
    FastAPI["FastAPI / Local API\n(Pydantic · 版本化 · 本机 Token 认证\n仅监听 127.0.0.1)"]
    Audit["Observability & Audit\n(Request/Workflow ID · 耗时 · Token\n无敏感正文/密钥)"]
  end

  subgraph Bridge["受控本机通信桥（Local Bridge）"]
    LB["IPC / Authenticated Loopback\n(权限 Scope 校验 + 写入人工确认)"]
  end

  subgraph FlutterApp["Flutter Core App（唯一数据写入者）"]
    UI_A["Android UI\n(轻量记录/采集)"]
    UI_W["Windows Desktop UI\n(管理中心 + Agent 控制台)"]
    Domain["统一 Domain Services 层（Phase 1）\nBookService · ReadingHistoryService\nReadingProgressService · ReadingStatsService\nReadingPlanService · NoteService\nSearchService · BackupService · ReportService\n+ PermissionGate / ReadApiFacade"]
    Repo["Repositories & Platform Adapters\nBackupStorageAdapter · ReminderAdapter\nSecretStore · ImageImportAdapter"]
    DB["SQLite (reading_tracker.db)\n各自设备独立本地库"]
  end

  ExtAgents -->|"MCP (stdio / local transport)"| MCP
  MCP --> FastAPI
  Agent --> FastAPI
  FastAPI --> Audit
  FastAPI -->|"请求携带 Scope & Token"| LB
  LB --> Domain
  UI_A --> Domain
  UI_W --> Domain
  Domain --> Repo
  Repo --> DB
```

---

## 三、现状 → 目标的关键差距与最小改造方案

| 维度 | 现状（Phase 0 审计事实） | 目标架构（最小改造） | 改造策略 |
|---|---|---|---|
| **领域服务层** | 13 个 UI 文件直接调 `BookRepository`；无 `Service` 层；业务规则散落在 UI（`add_book_sheet.dart`、`backup_page.dart`、`ai_report_page.dart`） | 9 个统一领域服务 + `ReadApiFacade`（供 UI 与后续 Local Bridge 复用同一套业务口径） | **增量抽离**：先在 `app/lib/domain/` 建服务并保留原 `BookRepository` 作为底层实现，逐页迁移调用，避免大爆炸重写 |
| **读取接口与分页** | `BookRepository.all()` 无分页；无统一查询 DTO / 错误类型 | 统一 `QueryPage<T>`、`ServiceError`、`TimeRange`；实现 6 个核心只读接口：`search_books`、`get_book_details`、`get_reading_history`、`get_reading_stats`、`search_notes`、`get_reading_plans` | 直接复用 `BookRepository`、`StatsAggregate`、`PlanProgress`，先用纯 Dart 单元测锁死输出契约 |
| **搜索能力** | `LIKE` 仅搜书名/作者/出版社；无法搜笔记正文与简介 | Phase 1 优先评估 SQLite FTS5 或轻量规范化索引；**暂不建向量库** | 若 Android/Windows `sqlite3` 编译支持 FTS5（需验证），建 `notes_fts`/`books_fts` 虚表；否则先走结构化过滤 + 大小写不敏感关键词检索并预留 `SearchService` 接口 |
| **平台隔离** | Android `MediaStore`、`SystemSettings`、`flutter_local_notifications` 直接与业务服务混合 | 抽象 `BackupStorageAdapter`、`ReminderAdapter`、`PlatformCapabilities`、`ImageImportAdapter` | Android 沿用现有实现；Windows 提供文件系统备份实现、隐藏通知/自启动专有项、隔离相机入口 |
| **数据库位置与稳定性** | Windows 暂走 `getApplicationDocumentsDirectory()`，易与 OneDrive 冲突；无 `sqlite3.dll` 打包策略 | Windows 活库放 `getApplicationSupportDirectory()`（应用私有目录），备份放用户可见 `Documents/Readnest/backups/`；明确 `sqlite3.dll` 打包 | Phase 2 执行，并加数据库迁移前自动快照 |
| **备份与迁移** | `BackupCodec.tables` 漏 `reading_plans`；恢复未清空旧表；无版本兼容性校验 | 补全全部业务表；显式支持 `replace`（真正清空重灌）/ 未来 `merge` 模式；加恢复前安全快照与 schema 版本字段 | **须 Ryan 确认**后实施（涉及备份格式 `formatVersion: 2`，保持读取 `v1` 向后兼容） |
| **隐私与授权** | `image_llm_consent` 单项授权；无笔记读取授权开关；`main.dart` 隐私拒绝门控漏洞；`nextCandidates` 超 40 本披露风险 | 统一 `PermissionScope` 与 `ConsentService`（含 `notes_access` 默认关闭、`image_upload` 明确持久化语义）；修复启动门控；抽离可测试 `PayloadBuilder` | Phase 1 建立模型与隐私修复，Phase 3/4 由 `Local Bridge` 强制校验 Scope |
| **报告与统计口径** | `report_pipeline.dart` 中 `minutes`/`streak` 取全时段；跨周期活跃计划被过滤 | `ReadingStatsService` 按 `StatsRange` 统一返回精确/部分/缺失（`null`），报告流水线与 UI 同源消费 | 复用现有五段式 `report_pipeline.dart`，只修数据切片口径并加单测 |
| **ID 生成与时间规范** | `Book.create` 用微秒时间戳；UTC/本地/日期字符串混用 | 新建实体统一用 UUIDv4 或安全单调 ID（保留旧 ID 兼容）；统一时间序列化工具（`DateTime` UTC 或带偏移 ISO8601 + 日历日期 `YYYY-MM-DD` 明确区分） | 仅影响新建记录，不改存量 ID |
| **全局单例解耦** | `categoryVocabulary`、`appLoc` 为顶层可变单例 | 领域服务通过构造函数接收依赖（`CategoryVocabulary`、locale/label 映射），让核心业务可脱离 Flutter UI 独立单测 | 渐进改造，兼容现有调用点 |

---

## 四、Flutter Domain Services 目标模块划分（Phase 1）

目录建议：`app/lib/domain/`（纯 Dart 业务逻辑为主，尽量不引入 `package:flutter/material.dart`）：

| 服务 | 核心职责 | 对应的 Phase 1 只读接口 |
|---|---|---|
| `BookService` | 书籍 CRUD、去重合并、归一化、分页筛选、标签/分类管理、安全 ID 生成 | `search_books`、`get_book_details` |
| `ReadingHistoryService` | 阅读日志 CRUD、按周期查询、有记录书籍集合 | `get_reading_history` |
| `ReadingProgressService` | 进度/页码/状态流转唯一入口（统一刷新 `lastReadAt` / `lastProgressAt`） | （内部复用） |
| `ReadingStatsService` | 状态/分类/来源/评分/进度分布、区间阅读活动、连续天数（与 UI/报告同源，严守 `null` 语义） | `get_reading_stats` |
| `ReadingPlanService` | 计划 CRUD、打卡、`PlanProgress` 计算、`reminderWillFire` 判定 | `get_reading_plans` |
| `NoteService` | `notes` 表及书内 `review`/`summary`/`highlights` 统一读取模型、**独立授权门控** | `search_notes`（受 `notes_access` 保护） |
| `SearchService` | 跨书籍/笔记统一检索（Phase 1：SQLite 结构化 + 关键词 / 评估 FTS5） | 支撑 `search_books` / `search_notes` |
| `BackupService` | 导出/校验/快照/恢复编排（委托 `BackupStorageAdapter`） | — |
| `ReportService` | 报告切片、事实计算、校验渲染、`PayloadBuilder` 白名单化 | — |
| `PermissionService` | 隐私同意、截图上传授权、笔记访问授权（供未来 Local Bridge/MCP 复用） | — |

---

## 五、Flutter ↔ Python Local Bridge 设计方向（Phase 3 预留，Phase 1 不实现）

为严守「Flutter 唯一写入者」红线，Phase 3 将采用以下通信契约：

- **进程边界**：Windows 桌面版运行 Flutter App，由用户启动/托管本地 Python 服务（FastAPI + MCP Server）。
- **通信方式**：本地回环 HTTP / Named Pipe（Windows）或 Unix Domain Socket（待 Phase 3 ADR 定稿）；**仅绑定 `127.0.0.1` / 本地句柄，绝不暴露公网**。
- **鉴权**：每次启动生成随机高熵本机会话 Token（存内存或受保护权限文件，不进日志/备份），拒绝无 Token 与非预期 `Origin` 请求（防 CSRF / DNS Rebinding）。
- **数据流**：
  - Python 端通过 `Local Bridge` 调 Flutter 暴露的只读 DTO 接口（JSON + Pydantic 强校验 + `api_version`）。
  - Phase 3/4 仅开放只读能力；**Phase 5+ 受控写入**（`create/update_reading_plan`、`update_reading_progress`）必须经过 Flutter UI **人工确认弹窗**后由 Flutter 域服务写入 SQLite，并记录审计日志。
- **离线容错**：Python 层不启动时，Flutter App 100% 正常可用；Flutter App 未启动时，外部 MCP 客户端收到明确的「Readnest 桌面应用未运行 / Local Bridge 不可用」错误，而非偷偷直连 SQLite。

---

## 六、MCP 工具边界（Phase 4 预留）

### 第一阶段（只读）
- `search_books(query, status?, category?, source?, year?, limit, offset)`
- `get_book_details(book_id)`（默认不含私人笔记正文，除非显式传授权且 `notes_access` 已开启）
- `get_reading_history(date_from?, date_to?, book_id?, limit, offset)`
- `get_reading_stats(range, year?, month?)`
- `get_reading_plans(include_done?)`
- `search_notes(query?, book_id?, type?, limit, offset)`（**必须检查独立 `notes_access` 授权**）

### 明确禁止
- 任意 SQL 查询工具
- 任意文件系统读写工具
- 任何删除工具（删书/删笔记/删计划/清空库）
- 绕过 Flutter 直接操作 `reading_tracker.db`

---

## 七、后续 ADR 建议清单

在推进对应阶段前，建议在 `docs/adr/` 沉淀简洁决策记录：
- `ADR-001`：Flutter SDK 统一基线版本（3.24.5 vs 升级至 >=3.29 / 3.32+，关联 `sqlite3_flutter_libs` 与 `l10n.yaml`）。
- `ADR-002`：Backup Format v2 与恢复语义（纳入 `reading_plans`、先清空覆盖 vs 合并、兼容 v1）。
- `ADR-003`：全文检索方案（FTS5 可用性验证 vs Dart/LIKE 规范化检索）。
- `ADR-004`：Windows 活库路径与 `sqlite3.dll` 分发方案。
- `ADR-005`：Flutter ↔ Python Local Bridge 协议、认证与生命周期管理。
