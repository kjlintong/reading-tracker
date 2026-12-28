# Readnest 2.0 现状审计报告（Current State Audit）

> 审计阶段：Phase 0（只读审计 + 文档产出，未修改任何功能代码与依赖）
> 审计基准：分支 `phase0-audit`（HEAD `7aa39f6`，基于 `main`），应用版本 `1.4.0+5005`（`app/pubspec.yaml:4`）
> 审计环境：Linux（无法构建/运行 Windows 客户端，也未执行真机/模拟器测试；未运行 `flutter test` 或 `flutter analyze`）

> 状态标记说明：
> - **已实现并验证**：代码中存在，且本次审计中可见对应静态证据/测试文件（注：本次审计未重新运行测试，凡涉及运行结果均注明「未复跑验证」）。
> - **已实现未验证**：代码中存在，但缺乏对应测试或未在本环境实际运行/构建验证。
> - **不存在**：经代码检索确认当前仓库无此实现。
> - **无法确认**：超出仓库静态审计范围（如线上部署站点实时内容、Windows 实机行为）。

---

## 一、仓库结构与工程现状

### 1.1 顶层目录与职责

| 路径 | 职责 | 状态 / 备注 |
|---|---|---|
| `app/` | Flutter 客户端主体（本地优先，无自建后端） | 含 `lib/`、`test/`、`android/`、`ios/`、`windows/`、`assets/`、`tool/`；`lib/` 主要子目录合计约 **27,750 行 Dart** |
| `app/lib/models/` | 核心数据模型与枚举（`book.dart`、`enums.dart`、`reading_plan.dart`） | 3 个文件 |
| `app/lib/data/` | SQLite 数据库、仓库、统计聚合、备份编解码、报告流水线、推荐服务、画像、种子导入 | 17 个文件；`database.dart` 占 1,224 行，`report_pipeline.dart` 占 1,069 行 |
| `app/lib/ai/` | 微信读书网关、元数据补全客户端、LLM 客户端、通用搜索客户端 | 3 个文件（`ai_client.dart` 1,586 行，`llm_protocol.dart`，`search_client.dart`） |
| `app/lib/import/` | 导入管理、图片预处理、多模态书架解析、历史 OCR 解析残留 | 6 个文件 |
| `app/lib/services/` | 自动备份、自动报告、自动搁置、计划提醒、隐私同意、密钥存储、系统设置桥、更新检查 | 8 个文件 |
| `app/lib/ui/` | 页面、抽屉、对话框、图表、主题与分享卡片 | 32 个文件；**13 个文件直接依赖 `repoProvider` / `AppDatabase`**（见 4.4） |
| `app/lib/l10n/` | 国际化资源（`en` / `zh` / `de` / `fr` / `es`）及生成代码 | `l10n.yaml` + 5 份 `.arb` + 6 份生成 `.dart` |
| `app/test/` | 单元、Widget、Golden、商店截图测试 | 53 个 `*_test.dart` 文件（本次未执行） |
| `docs/` | 现有 12 份项目文档 + `images/` | `01`–`12` 编号文档，部分内容停留在 v0.1 / v1.3 时期 |
| `metadata/` | F-Droid 元数据、多语言商店描述与截图 | `metadata/io.github.ltong9463.readnest.yml`（锁 `flutter@3.24.5`，`v1.4.0`） |
| `store/` | 商店截图、皮肤预览、隐私政策与官网静态源码 | `store/web/privacy.html`、`privacy-en.html`、`readnest-site/index.html` |
| `tools/` | Node.js 数据处理/迁移/测试脚本 | `enrich.mjs`、`notion-import.mjs`、`weread-sync.mjs`、`lib/schema.mjs` 等 |
| `scripts/` | APK 构建、截图、WSL 环境脚本 | 11 个脚本（无 Windows 构建脚本） |
| `.github/ISSUE_TEMPLATE/` | GitHub Issue 模板 | 无 GitHub Actions CI 工作流（不存在 `.github/workflows/`） |
| `codemagic.yaml` | Codemagic 云构建配置（Android AAB / iOS IPA） | 使用 `flutter: stable`；无 Windows workflow；iOS 段残留 ML Kit 注释（`codemagic.yaml:60`） |

### 1.2 构建与 CI 现状

- **CI 缺失**：仓库无 `.github/workflows/`，仅存在 `codemagic.yaml`（`android-release` 与 `ios-release`）。
- **Android 正式配置**（`app/android/app/build.gradle:15-86`）：
  - `namespace` / `applicationId`：`io.github.ltong9463.readnest`
  - `compileSdk = 36`、`targetSdk = 36`、`minSdk = 24`、Java/Kotlin 17
  - `release` 显式关闭混淆：`minifyEnabled false`、`shrinkResources false`（注释记录 2026-10-10 R8 擦除 Gson `TypeToken` 泛型签名导致通知启动广播闪退事故，`build.gradle:55-80`）
  - **残留死依赖**：`implementation 'com.google.mlkit:text-recognition-chinese:16.0.1'`（`build.gradle:92`），但 `google_mlkit_text_recognition` 已在 commit `b5679f0`（v1.4.0）从 `pubspec.yaml` 与 `app/lib/` 移除。
- **F-Droid 构建配置**（`metadata/io.github.ltong9463.readnest.yml:55-76`）：构建时删除 `app/ios`、`app/linux`、`app/macos`、`app/web`、`app/windows`，锁定 `flutter@3.24.5`。
- **最近主干提交历史**（`git log -n 15 --oneline`）：
  - `7aa39f6` PR #3: docs outreach kit
  - `0f7b734` PR #2: website en-first-pass
  - `6327927` PR #1: website global-first-pass
  - `b5679f0` (tag `v1.4.0`): 移除 ML Kit 端侧 OCR，统一走多模态视觉通道（BYOK）

---

## 二、Flutter / Dart / 依赖版本核查

### 2.1 SDK 约束与版本不一致

| 位置 | 声明版本 | 风险 / 一致性说明 |
|---|---|---|
| `app/pubspec.yaml:4` | `version: 1.4.0+5005` | 与 `app/lib/app_info.dart:23-24`、`metadata/...yml:56-57` 一致 |
| `app/pubspec.yaml:7` | `sdk: '>=3.5.0 <4.0.0'` | 与 `pubspec.lock` 一致 |
| `app/pubspec.lock` (`sdks`) | `dart: '>=3.5.0 <4.0.0'`, `flutter: '>=3.24.0'` | 解析出的 `intl` 为 `0.19.0` |
| `app/pubspec.yaml:18-21` | `sqflite_common_ffi: '2.3.4+4'` | 注释说明 2.3.5+ 要求 Dart `>=3.7.0`，为兼容 Flutter 3.24.5 锁定 |
| `app/pubspec.yaml:45-49` | `intl: '>=0.19.0 <0.21.0'` | 兼顾本地 3.24.5（0.19.0）与 Codemagic `stable`（0.20.2） |
| `app/l10n.yaml:14-16` | `use-named-parameters: true` | **注释冲突**：注释仍写「需要 Flutter >= 3.29.0」，但 `docs/10-i18n双语与构建须知.md:59-65` 已实测更正 3.24.5 可用 |
| `codemagic.yaml:18,35` | `flutter: stable` | **未锁定版本**：与 F-Droid 锁 `3.24.5`、`README.md:82` 写 `3.24.x` 不一致，未来 stable 升级可能引入破坏性变化 |
| `README.md:82-83` | `Flutter 3.24.x / Dart 3.5.x`, `Android SDK 34` | **过期**：实际 `app/android/app/build.gradle:19,34` 已升至 `compileSdk/targetSdk = 36` |

### 2.2 直接依赖清单（`app/pubspec.yaml` vs `app/pubspec.lock`）

| 包名 | `pubspec.yaml` 约束 | `pubspec.lock` 锁定 | 用途 |
|---|---|---|---|
| `sqflite` | `^2.3.3` | `2.4.1` | 移动端 SQLite |
| `sqflite_common_ffi` | `'2.3.4+4'` | `2.3.4+4` | 桌面端 SQLite FFI（依赖 `sqlite3: 2.9.4`，**无 `sqlite3_flutter_libs`**） |
| `path` | `^1.9.0` | `1.9.0` | 路径拼接 |
| `path_provider` | `^2.1.4` | `2.1.5` | 应用目录解析 |
| `shared_preferences` | `^2.3.3` | `2.5.3` | 仅用于 `PrivacyConsent`（`privacy_consent.dart:2`） |
| `flutter_secure_storage` | `^9.2.0` | `9.2.4` | API Key 安全存储 |
| `image_picker` | `^1.1.2` | `1.1.2` | 相册/相机选图 |
| `image` | `^4.2.0` | `4.10.1` | 纯 Dart 图像预处理/JPEG 转码 |
| `csv` | `^6.0.0` | `6.0.0` | CSV 导入解析 |
| `file_picker` | `^9.0.0` | `9.2.3` | 文件选择/备份导出另存为 |
| `media_store_plus` | `^0.1.3` | `0.1.3` | Android Scoped Storage 自动备份写入 `Download/Readnest/backups/` |
| `dio` | `^5.7.0` | `5.11.1` | HTTP 客户端 |
| `flutter_riverpod` | `^2.6.1` | `2.6.1` | 状态管理与依赖注入 |
| `intl` | `'>=0.19.0 <0.21.0'` | `0.19.0` | 国际化 |
| `fl_chart` | `^0.69.2` | `0.69.2` | 统计图表 |
| `cached_network_image` | `^3.3.1` | `3.4.1` | 封面图加载与缓存 |
| `screenshot` | `^3.0.0` | `3.0.0` | 阅读画像分享图离屏渲染 |
| `share_plus` | `^10.1.2` | `10.1.4` | 系统分享 |
| `gal` | `^2.3.3` | `2.3.3` | 保存分享图到相册 |
| `url_launcher` | `^6.3.1` | `6.3.1` | 打开隐私政策/打赏外链 |
| `flutter_local_notifications` | `^17.2.3` | `17.2.4` | 本地定时通知 |
| `timezone` | `^0.9.4` | `0.9.4` | 本地通知时区数据 |
| `flutter_lints` (dev) | `^5.0.0` | `5.0.0` | 静态分析规则 |

Windows 逐插件兼容性分析见 [`docs/architecture/windows-compatibility-audit.md`](./windows-compatibility-audit.md)。

---

## 三、数据库结构与迁移机制（`app/lib/data/database.dart`）

### 3.1 基础配置

- 数据库文件：`reading_tracker.db`，位于 `getApplicationDocumentsDirectory()` 下（`database.dart:23,48-49`）。
- 桌面端初始化：检测到 `Platform.isWindows || Platform.isLinux || Platform.isMacOS` 时调用 `sqfliteFfiInit(); databaseFactory = databaseFactoryFfi;`（`database.dart:44-47`）。
- 当前 Schema 版本：`_version = 9`（`database.dart:31`）。
- 外键与全文索引：**不存在** `FOREIGN KEY` 约束、**不存在** `PRAGMA foreign_keys = ON`、**不存在** FTS5 虚表。

### 3.2 表结构汇总（`database.dart:61-178`）

| 表名 | 主键 | 索引 | 关键列与用途 | 现状备注 |
|---|---|---|---|---|
| `books` | `id TEXT` | `status`, `source`, `categoryPrimary`, `finishedAt` | 40 列：`title`, `subtitle`, `authors`(JSON), `translators`(JSON), `publisher`, `publishedAt`, `isbn13`, `coverUrl`, `coverLocalPath`, `categoryPrimary`, `categoryRaw`, `categoryPath`, `tags`(JSON), `description`, `language`, `pageCount`, `wordCount`, `format`, `source`, `sourceBookId`, `sourceUrl`, `status`, `progressPercent`, `currentPage`, `rating`, `review`, `summary`, `highlights`, `startedAt`, `finishedAt`, `isBorrowed`, `borrowedFrom`, `dueAt`, `rereadCount`, `extra`(JSON), `createdAt`, `updatedAt`, `lastReadAt`, `lastProgressAt` | `authors`/`translators`/`tags`/`extra` 以 JSON 文本存；`tags` 检索用 `LIKE '%"$tag"%'`（`database.dart:444`），无法处理特殊字符与索引加速 |
| `reading_logs` | `id TEXT` | `date`, `bookId` | `bookId`, `date`(YYYY-MM-DD), `durationMin`, `pagesFrom`, `pagesTo`, `note`, `source` | 纸质书手工阅读日志 |
| `notes` | `id TEXT` | `bookId` | `bookId`, `type`, `content`, `chapter`, `pageAt`, `source`, `createdAt` | 删书时**刻意不删笔记**（`database.dart:519-534`），可能产生孤儿笔记，UI 层用 `NoteWithBook(book: null)` 兜底 |
| `import_batches` | `id TEXT` | 无 | `source`, `method`, `itemCount`, `rawRef`, `status`, `createdAt` | **建表但未使用**：`database.dart` 内无任何读写方法；不在备份白名单中 |
| `llm_reports` | `id TEXT` | 无 | `period`, `model`, `content`, `metrics`(JSON), `generatedAt` | 存储报告 Markdown 与 `facts + raw + lang` |
| `reading_plans` | `id TEXT` | `done` | `kind`, `title`, `dailyMinutes`, `bookId`, `dueDate`, `reminderEnabled`, `done`, `doneAt`, `lastDoneOn`, `checkins`, `bookIds`(JSON), `readToday`(JSON), `createdAt` | **严重缺陷：未列入 `BackupCodec.tables`**（见第八节） |
| `settings` | `key TEXT` | 主键 | `key`, `value` | 存非敏感配置、词表、统计快照、节流标记；API Key 已迁至 `SecretStore` 但仍会向该表写空串 `''`（`providers.dart:467`） |

### 3.3 迁移机制与安全性（`database.dart:199-330`）

- v1→v2：幂等加 `categoryRaw` 列并执行 `renormalizeCategories`（迁移前先装载用户自定义分类词表 `_loadCategoryVocabulary`，防止自定义分类被判为「其他」）。
- v2→v3：加 `isBorrowed` 列，把旧状态 `'borrowed'` → `'reading' + isBorrowed=1`；`'paused'`/`'abandoned'` → `'shelved'`。
- v3→v4：建 `reading_plans` 表与索引。
- v4→v5：幂等加 `reading_plans.lastDoneOn`。
- v5→v6：幂等加 `reading_plans.checkins`。
- v6→v7：幂等加 `books.lastReadAt`，并用 `COALESCE(startedAt, createdAt)` 乐观回填（避免缺列时退化到 `createdAt`）。
- v7→v8：幂等加 `books.lastProgressAt`，同样乐观回填。
- v8→v9：幂等加 `reading_plans.bookIds` 与 `readToday`。
- **良好实践**：`_addColumn`（`database.dart:303-313`）先查 `PRAGMA table_info` 实现幂等加列，避免 2026-10-10 曾发生的重复 `ADD COLUMN` 导致升级回滚事故；暴露 `upgradeForTest` 供测试覆盖。
- **隐患**：
  1. 注释（`database.dart:24-30`）只写到 v6，未更新 v7/v8/v9 说明。
  2. 迁移过程中没有预先创建 `.db` 备份副本；`onDowngrade` 未配置。
  3. 没有 `PRAGMA user_version` 与备份文件格式的强关联校验。
  4. `renormalizeCategories` 使用了全局可变单例 `categoryVocabulary`（`models/enums.dart:238`），并发或测试隔离性差。

---

## 四、核心模型与领域服务分层审计

### 4.1 `Book` / `ReadingLog` / `Note` / `NoteWithBook`（`app/lib/models/book.dart`）

- **优点**：字段语义较清晰；`isBorrowed` 与 `status` 正交解耦（`book.dart:78`）；`lastReadAt` 与 `lastProgressAt` 独立于 `updatedAt`（`book.dart:51-70`）；`categoryRaw` 保留源值以支持重跑归一化（`book.dart:25`）；`extra` 兜底保留未映射字段。
- **问题与风险**：
  1. **ID 生成冲突风险**：`Book.create` 使用 `DateTime.now().microsecondsSinceEpoch.toString()`（`book.dart:132`），在 CSV 批量循环中（如 `add_book_sheet.dart:293,365`）极可能产生重复 ID，导致 `ConflictAlgorithm.replace` 静默覆盖前一本。`SeedImporter._importNotes`（`seed_import.dart:123`）有同类风险。
  2. **时间与时区不统一**：
     - `Book.createdAt`/`updatedAt`/`lastReadAt`/`lastProgressAt` 用本地无偏移 ISO8601（`DateTime.now().toIso8601String()`）。
     - `WereadGateway._epochToIso` 用 UTC ISO8601（末尾带 `Z`，`ai_client.dart:161-162`）。
     - `ReadingLog.date`、`ReadingPlan.dueDate`/`lastDoneOn`/`checkins` 用 `YYYY-MM-DD` 字符串。
     - `Book.daysUntilDue` 与 `ReadingPlan.daysUntilDue` 用本地日历差（夏令时边界风险）；`readingStreakDays` 改用 `DateTime.utc` 步进（`database.dart:813-815`），口径不统一。
  3. **`copyWith` 语义不一致**：`Book.copyWith` 对普通 nullable 字段无法显式清空为 `null`（只能用 `isBorrowed` 的三态或绕过 `toMap/fromMap`，见 `book.dart:159-165`），而 `ReadingPlan.copyWith` 专门提供了 `clearTitle` 等布尔开关（`reading_plan.dart:235-244`）。
  4. **笔记/摘录双轨存储**：`books` 表同时存在 `review`、`summary`、`highlights` 三个自由文本列（`book.dart:45-47`），又存在独立的 `notes` 表（支持 `highlight` / `thought` / `review` 三种类型，`enums.dart:145`）。缺少统一的读写抽象与关系说明。
  5. **`Book.fromMap` / `toMap` 的状态写回隐患**：`Book.toMap()` 使用 `status.name`（`book.dart:307`），`enums.dart:51-53` 注释明确要求用 `status.storageValue` 而非 `.name`（目前四值一致，但存在约定偏移）。
  6. **查重逻辑偏差**：`BookRepository.findDuplicate`（`database.dart:475-491`）在无 ISBN 时用 `title = ? AND authors = ?` 精确匹配字符串，且 `_encodeAuthors` 手拼 JSON（`database.dart:1007-1008`，作者含双引号或空格差异会失配）；而 `Book.fingerprint`（`book.dart:141-146`）做 `trim().toLowerCase()` 且只取首位作者——**模型指纹与数据库查重逻辑不一致**。
  7. **全局可变状态**：`categoryVocabulary`（`enums.dart:238`）和 `appLoc`（`app/lib/l10n/app_loc.dart`）均为顶层可变单例，无 `BuildContext` / 无 UI 的后台服务或未来独立领域层均依赖它们，不利于并发测试与解耦。
  8. **分类规范值为中文硬编码**：`defaultCategories`（`enums.dart:164-169`）与 `kUncategorized = '未分类'`（`enums.dart:175`）作为数据库规范值存储，显示层经 `categoryLabel` 映射。设计上是稳定的，但对外部 Agent API 需明确定义规范枚举与英文别名。

### 4.2 `ReadingPlan` / `PlanProgress`（`app/lib/models/reading_plan.dart`）

- 两种类型：`dailyMinutes` 与 `finishBook`。
- `checkins` 用逗号分隔字符串、`bookIds` 与 `readToday` 用 JSON 字符串（`reading_plan.dart:73-91`），无独立关联表。
- `readTodayIds`（`reading_plan.dart:172-186`）做 `cast<String, String>()`，若 JSON 值非字符串会被 `catch` 静默吞掉并返回空集。
- `PlanProgress` 计算集中在 `BookRepository.planProgress`（`database.dart:871-943`），设计原则良好（唯一判定入口）。但 `dailyMinutes` 的 `current` 是创建至今的日均，而 `achieved` 是「今日是否达成或打卡」，对外暴露给 Agent 时必须区分语义。
- **`report_pipeline.dart:617`** 过滤计划条件为 `if (created != null && !range.containsIso(pr.plan.createdAt)) continue;`，导致「去年创建、今年仍在进行中」的阅读计划不会进入今年的年报/本月月报。

### 4.3 `BookRepository` 缺失能力（对照 Phase 1 目标）

- **无分页**：`BookRepository.all()`（`database.dart:421-457`）无 `limit`/`offset` 参数，默认全表返回。
- **无统一领域服务层**：不存在 `BookService`、`ReadingHistoryService`、`ReadingProgressService`、`ReadingStatsService`、`ReadingPlanService`、`NoteService`、`SearchService`、`BackupService`、`ReportService`。
- **无全文检索（FTS）**：搜索仅限 `title LIKE ? OR authors LIKE ? OR publisher LIKE ?`（`database.dart:445-449`），无法检索 `notes.content`、`books.summary`/`review`/`highlights`/`description`。
- **无独立读/写接口边界与统一错误/结果模型**：部分方法吞异常，部分直接抛 `SqfliteException` 或 `DioException`。
- **无 `search_key` 等设置启动加载**：`app/lib/providers.dart:400-411` 的 `_settingKeys` 漏掉了 `search_key`、`search_endpoint`、`search_headers`、`auto_shelve_enabled`、`auto_backup_enabled`、`auto_backup_interval_days`。其中 `search_key`/`search_endpoint`/`search_headers` 在冷启动时完全不会被加载进 Provider；其余 3 项仅在用户进入 `SettingsPage` 时由 `initState` 补读（`settings_page.dart:89-99`），后台 runner（`AutoShelve`/`AutoBackup`）因直接读 DB 不受影响。

### 4.4 UI 层与数据层耦合

经检索（`app/lib/ui/` 内 grep `repoProvider|AppDatabase`），共 **13 个 UI 文件**直接持有并调用 `BookRepository`：
`add_book_sheet.dart`、`ai_report_page.dart`、`backup_page.dart`、`book_detail_page.dart`、`chronology_page.dart`、`discover_page.dart`、`notes_page.dart`、`plan_editor_sheet.dart`、`plan_section.dart`、`profile_sections.dart`、`settings_page.dart`、`shelf_page.dart`、`stats_page.dart`。
- 未发现 UI 层直接写原始 SQL（`rawQuery`/`rawUpdate`/`.db.`）。
- 但**大量业务编排留在 UI 层**：CSV 解析与状态映射（`add_book_sheet.dart:257-407`）、手动备份导出/导入/校验（`backup_page.dart:39-158`）、报告生成与保存编排（`ai_report_page.dart:218-269,750-780`）、AI 标签摘要构建（`profile_sections.dart:100-131`）、保存分享图（`profile_sections.dart:428-440`）。

---

## 五、Report Pipeline 审计（`app/lib/data/report_pipeline.dart`）

架构已落地为五段式流水线（**已实现，有对应测试文件 `app/test/report_pipeline_test.dart`，本次未复跑**）：

1. **切片 `sliceBooks`**（`report_pipeline.dart:158-235`）：区分「书架口径」（`shelf`）与「周期活动口径」（`activeReading`、`activeStalled`、`activeRated`、`activePool`）；剔除残缺导入标题（`_isJunkTitle`）；仅认 `startedAt`、`finishedAt`、`createdAt`、`loggedIds`（不认 `updatedAt`）。
2. **事实计算 `buildReportFacts` + `derivedInsights`**（`report_pipeline.dart:254-436`）：本地计算计数、平均分、Top 分类/来源、近期窗口（30 天 / 180 天）、衍生指标（`silenceDays`、`finishedMonths`、`backlogYears`、`topCategoryShare`、`readingAgeDays`、`ratingSpread`、`unratedFinished`、`highRated` / `highRatedPeriod`）。
3. **书单与候选池 `buildBookList` + `buildNextCandidates`**（`report_pipeline.dart:479-571`）：
   - `buildBookList` 上限 **40 本**（已读 12 / 在读 10 / 评分 8 / 想读 6 组内排序并总控 40）。
   - `buildNextCandidates` 从 `activePool` 取最多 6 + 12 + 12 + 8 = **38 条**候选（可能与 `bookList` 重叠或超出总 40 本去重上限——隐私影响见 [`docs/security/privacy-data-flow.md`](../security/privacy-data-flow.md)）。
4. **LLM 解读 `buildInsightsPrompt` + `LlmClient.generateReportInsights`**（`report_pipeline.dart:695-867`、`ai_client.dart:1111-1174`）：要求只输出 JSON，使用 `[[placeholder]]` 引用数字；默认 `disableThinking: true`，失败降温重试一次（0.6 → 0.3）。
5. **校验与渲染 `parseReportPayload` + `renderReport`**（`report_pipeline.dart:930-1068`）：对 `naming` 与 `nextReads` 做 `knownBookIds` 白名单校验，丢弃模型幻觉 ID；将 `[[placeholder]]` 替换为本地 `facts` 数值，保证数字与本地计算一致。

**发现的口径问题**：
- **时长/连续天数非周期口径**：`buildReportBundle`（`report_pipeline.dart:609-610`）调用 `repo.totalReadingMinutes()`（全时段）与 `repo.readingStreakDays()`（截至今天），即使用户生成的是某月/去年报告，仍把全时段分钟数放入 `facts['minutes']`！
- **跨周期计划被过滤**：如 4.2 所述，旧周期创建的活跃计划被跳过（`report_pipeline.dart:617`）。
- **无结构化数字验证（仅占位符）**：若模型违背提示词直接在自然语言里手写错误数字，`parseReportPayload` 无法拦截，只能靠 `[[placeholder]]` 机制降低风险。

---

## 六、Android 专用代码与平台隔离审计

| 位置 | 平台依赖内容 | 隔离情况 |
|---|---|---|
| `app/android/app/src/main/kotlin/io/github/ltong9463/readnest/MainActivity.kt` | MethodChannel `io.github.ltong9463.readnest/system`（6 个方法：`openNotificationSettings`、`openBatteryOptimizationSettings`、`openAutoStartSettings`、`isIgnoringBatteryOptimizations`、`romBrand`、`listDownloadFiles`） | Dart 侧调用端 `SystemSettings`（`services/system_settings.dart`）与 `AutoBackup._listDownloadFiles`（`services/auto_backup.dart:399-410`）均 `try/catch` 静默降级 |
| `app/lib/services/auto_backup.dart` | `media_store_plus` + `MethodChannel(.../system)` | 未显式判断 `Platform.isAndroid`，靠 `ensureReady()` `catch` 降级到私有文档目录（非 Android 上无法轮转清理旧目录以外文件，也无独立桌面目录策略） |
| `app/lib/services/plan_reminder.dart:196-240` | `Platform.isAndroid` / `Platform.isIOS` 分支 | 桌面端（含 Windows）静默返回 `false` / `ReminderOutcome.unavailable`，但 UI 诊断面板仍展示提醒相关入口 |
| `app/lib/data/database.dart:44-47` | `Platform.isWindows \|\| Platform.isLinux \|\| Platform.isMacOS` 初始化 FFI | 已做桌面分流，但未验证 Windows 打包 `sqlite3.dll` |
| `app/android/app/build.gradle:92` | `com.google.mlkit:text-recognition-chinese:16.0.1` | **残留死依赖**（应清理，详见重大风险） |
| `app/android/app/proguard-rules.pro:3-23` | ML Kit ProGuard keep/dontwarn 规则 | **残留死规则** |
| `app/android/app/src/main/AndroidManifest.xml:4-23` | `INTERNET`, `ACCESS_NETWORK_STATE`, `POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`, `CAMERA`, `READ_MEDIA_IMAGES`, `READ_EXTERNAL_STORAGE` (maxSdk 32), `WRITE_EXTERNAL_STORAGE` (maxSdk 29) + 2 个通知 `receiver` | 权限声明合理 |
| `app/lib/ui/settings_page.dart:1009-1017` | 通知设置/电池优化/自启动按钮直接调用 `SystemSettings` | 未按平台隐藏 Android 专有项（如电池优化、国产 ROM 自启动），桌面端点击无响应 |
| `app/lib/ui/profile_sections.dart:439` | `Gal.putImage(file.path, album: 'Readnest')` | 依赖插件平台实现，未做桌面端另存为分支 |
| `app/lib/import/` (`ocr_line.dart`, `shelf_layout.dart`, `shelf_ocr_parser.dart`) | v1.3 端侧 OCR 解析器残留 | 当前 `add_book_sheet.dart` 已不再调用端侧 OCR，仅保留工具类与部分噪声过滤/类型复用 |

---

## 七、备份与恢复审计

### 7.1 涉及文件

- 编解码与白名单：`app/lib/data/backup.dart`
- 数据库导出/导入：`app/lib/data/database.dart:1144-1170`
- 手动备份/恢复 UI：`app/lib/ui/backup_page.dart`
- 自动备份服务：`app/lib/services/auto_backup.dart`
- 测试：`app/test/backup_codec_test.dart`、`app/test/auto_backup_test.dart`（本次未复跑）

### 7.2 逐项结论

| 审计维度 | 实际实现 | 证据 | 结论 / 风险 |
|---|---|---|---|
| 备份格式 | JSON 快照：`format: 'reading-tracker-backup'`、`formatVersion: 1`、`exportedAt`、`counts`、`data` | `backup.dart:13-35` | 格式清晰，可读可迁移 |
| 覆盖表范围 | 仅 `books`、`reading_logs`、`notes`、`llm_reports`、`settings` | `backup.dart:18-24` | **严重缺失 `reading_plans` 与 `import_batches`**！与 `backup_page.dart:142` 注释「恢复的数据里包含阅读计划」及文档「整库备份」不符 |
| 版本兼容 | 仅拒收 `version > formatVersion`；**不检查 SQLite Schema `user_version` 与列存在性** | `backup.dart:50-51` | 旧备份缺列时插入靠默认 NULL（通常可过），若未来改列名/删列/改类型则直接报错或静默丢字段 |
| 导入校验 | 校验 JSON 可解析、`format` 匹配、`formatVersion <= 1`、`data` 为 Map、表名在白名单、行是 Map | `backup.dart:39-69` | 未校验必填字段（如 `books.id`/`books.title`）、数据类型、重复 ID 或关联完整性 |
| 重复书籍处理 | 无指纹/ISBN 合并，直接使用 `ConflictAlgorithm.replace` 按主键 `id` 覆盖 | `database.dart:1165` | 同书不同 `id` 会产生重复行；同 `id` 整行覆盖 |
| 覆盖 vs 合并语义 | **未先 `DELETE` 原表**，仅执行 `insert(..., replace)` | `database.dart:1157-1170` | **代码与注释/UI 文案矛盾**：注释声称「回到备份那一刻，避免删除的书复活」，实际行为是**并集覆盖**（备份里已删的记录会继续留在本地） |
| 事务一致性 | `restoreTables` 包在 `_db.transaction(...)` 内 | `database.dart:1160` | 写库中途报错可回滚事务；**但没有恢复前自动快照** |
| 失败回滚 | 事务失败回滚 SQLite；`resyncPlanReminders(resetFirst: true)` 在事务外执行 | `backup_page.dart:141-151` | 若提醒重排失败不会回滚已恢复数据（可接受）；但若因缺失 `reading_plans` 导致 `resetFirst: true` 反而清空了本地现有提醒！ |
| 自动备份路径与轮转 | Android 经 `media_store_plus` 写 `Download/Readnest/backups/`，4 个固定槽位 `readnest-backup-1..4.json` 轮转覆盖；非 Android 降级到 `getApplicationDocumentsDirectory()` | `auto_backup.dart:61-86,265-290` | 固定槽位防堆积设计合理；但非 Android 端无独立可见目录选择，且卸载重装语义与 Android 不同 |
| 敏感凭据隔离 | API Key 存在 `flutter_secure_storage`，不在 `settings` 表（仅留空串 `''`） | `providers.dart:457-468`、`secret_store.dart` | API Key 不会随备份泄漏；但 `settings` 中 `image_llm_consent`、`seedVersion`、`auto_backup_last_run`、`llm_base_url`、`llm_model` 等设备/环境状态会随备份跨机覆盖 |

---

## 八、README / ROADMAP / 现有文档 / 官网与代码一致性核查

| 文档 / 位置 | 宣称内容 | 代码事实 | 一致性 |
|---|---|---|---|
| `README.md:82-83` | `Flutter 3.24.x / Dart 3.5.x`, `Android SDK 34` | `build.gradle:19,34` 已为 `compileSdk/targetSdk = 36` | ❌ 过期 |
| `README.md:40,130` & `docs/06`/`07` | 截图识别仅用 BYOK 多模态模型，无端侧 OCR，拒绝后不可用 | 与 v1.4.0 `add_book_sheet.dart:183-220` 一致 | ✅ 一致 |
| `README.md:36` & `docs/07` & `store/web/privacy*.html` | 自动备份导出「整个数据库 / whole database」 | `BackupCodec.tables` **缺少 `reading_plans` 和 `import_batches`** | ❌ 不一致（严重） |
| `README.md:39,131` & `docs/06`/`07` & `store/web/readnest-site/index.html` | AI 报告发送「最多 40 条书籍记录」 | `buildBookList` 上限 40，但**同时发送独立的 `nextCandidates`（最多额外 38 条）** | ⚠️ 披露不完整 |
| `docs/06-隐私政策(中文).md` §五 | **未提及自动备份到 `Download/Readnest/backups/`** | `store/web/privacy.html:48` 与 `docs/07` §5 均有此段 | ❌ 文档内部漂移 |
| `docs/01-技术方案.md`、`05`、`08`、`09`（部分） | 仍描述「端侧 ML Kit OCR」「6 种状态」「P6 才做 Windows」「targetSdk 34」等旧方案 | 与 v1.4.0 源码不符（仅 `docs/09:139` 加了失效注） | ⚠️ 历史文档未归档标注 |
| `app/lib/app_info.dart:41,47` | 注释称介绍页 `readnest.html`「是纯中文单页，没有独立的英文版」 | 仓库内 `store/web/readnest-site/index.html` 已是 **EN 默认的中英双语单页** | ❌ 注释过期 |
| `ROADMAP.md:12-16` | 「Done」列出本地核心、多源导入、隐私授权、5 语言、F-Droid | 与代码基本一致 | ✅ 基本一致 |
| `ROADMAP.md:45` | 「Desktop support, only if there is a clear local-first use case.」 | 仓库已存在 `app/windows/` 模板与 FFI 分支，但未作为正式产品发布 | ⚠️ 待按 2.0 定位更新 |
| `metadata/io.github.ltong9463.readnest/en-US/full_description.txt` | 本地优先、多源导入、自动轮转备份、BYOK 可选 AI、5 语言 | 除 `reading_plans` 漏备缺陷外与代码一致 | ⚠️ 受备份缺陷影响 |
| `store/web/readnest-site/index.html` | 仓库内源码已为双语、说明无后端、截图上传需同意、AI 报告不含笔记 | 除 `nextCandidates` 数量表述与备份漏表外基本一致 | ⚠️ 同上 |
| 线上 `https://kjlintong.github.io/readnest.html` | 外部网页 | 本次审计为离线环境，未访问线上页面 | ❓ 无法确认线上部署是否与仓库 `store/web/` 完全同步 |
| `app/assets/seed/library.en.json` | 声明在 `pubspec.yaml:80` | `SeedImporter`（`seed_import.dart:19`）仅加载 `library.json`，`library.en.json` 仅在 `store_screenshots_test.dart` 使用 | ⚠️ 英文首启用户仍看到中文示例书库 |
| `docs/10-i18n双语与构建须知.md:59-65` vs `app/l10n.yaml:14-16` | `docs/10` 称 3.24.5 支持 `use-named-parameters: true`；`l10n.yaml` 注释称需 `>=3.29.0` | 注释矛盾，需统一验证并更新 | ⚠️ 文档冲突 |

---

## 九、重大风险汇总与建议（本次不自行修复）

| 优先级 | 风险 | 证据 | 建议 |
|---|---|---|---|
| **P0** | **备份遗漏 `reading_plans` 表 + 恢复未先清空旧行** | `backup.dart:18-24`、`database.dart:1157-1170`、`backup_page.dart:141-151` | 将 `reading_plans`（及视需要 `import_batches`）纳入备份白名单并升级 `formatVersion`（保持 v1 向后兼容）；明确「完全覆盖（先清空表）」还是「合并」，并补充恢复前自动快照与集成往返测试（涉及数据与备份格式变更，**须 Ryan 确认**）。 |
| **P0** | **AI 报告实际发送书籍数可能超过文档承诺的 40 条 + 多处 AI 调用未在隐私政策披露** | `report_pipeline.dart:479-571,600-687`、`recommendation_service.dart:335-382`、`profile_sections.dart:100-131`、`search_client.dart:70-80` | 详见 [`docs/security/privacy-data-flow.md`](../security/privacy-data-flow.md)。统一审计所有外发请求并更新政策与 UI 披露。 |
| **P1** | **Android `build.gradle` 残留死依赖 `com.google.mlkit:text-recognition-chinese:16.0.1`** | `app/android/app/build.gradle:92`、`proguard-rules.pro:3-23` | Phase 1 或清理 PR 中移除该依赖与无用 ProGuard 规则，减小 APK 体积并消除合规审查困惑（需回归测试 Android 打包）。 |
| **P1** | **`Book.create` 时间戳微秒 ID 碰撞风险** | `book.dart:132`、`add_book_sheet.dart:293,365` | 批量导入时改为单调递增/UUID 生成，避免主键覆盖丢书。 |
| **P1** | **`_settingKeys` 漏载 `search_key` / `search_endpoint` / `search_headers` 及部分开关** | `providers.dart:400-411` | 将缺失键补入启动加载或统一由配置服务加载。 |
| **P1** | **Windows 构建缺 `sqlite3.dll` 打包策略（未实测）** | `app/pubspec.lock`（无 `sqlite3_flutter_libs`）、`app/windows/` | 详见 [`docs/architecture/windows-compatibility-audit.md`](./windows-compatibility-audit.md)。 |
| **P2** | **报告时长/连续天数非周期口径 + 跨周期活跃计划被过滤** | `report_pipeline.dart:609-617` | Phase 1 抽取 `ReadingStatsService` 时按 `StatsRange` 严格限定口径（若无按日数据则显式返回 `null`）。 |
| **P2** | **`docs/06` 与 `store/web/privacy.html` / `docs/07` 漂移；`README.md` SDK 版本过期；无 GitHub Actions CI** | 见第八节 | 统一维护单一隐私政策源，建立基础 CI（`flutter analyze` + `flutter test`）。 |
