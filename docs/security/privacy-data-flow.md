# Readnest 2.0 隐私与数据流审计报告（Privacy & Data Flow）

> 审计阶段：Phase 0（只读审计，未修改任何代码、文案或隐私政策）
> 审计基准：分支 `phase0-audit`（HEAD `7aa39f6`，v1.4.0+5005）
> 核心原则：只采信实际代码与请求组装逻辑；严格对照 `docs/06`、`docs/07`、`store/web/privacy*.html`、`README.md` 及 5 语种 ARB 资源核查一致性。

---

## 一、数据流总览图

```mermaid
flowchart LR
  subgraph Device["用户设备（本地优先）"]
    DB["SQLite: reading_tracker.db\nbooks / reading_logs / notes /\nreading_plans / llm_reports /\nsettings / import_batches"]
    KS["系统密钥库\nflutter_secure_storage\n(weread_key / llm_key / search_key)"]
    SP["SharedPreferences\n(privacy_consent_v1)"]
    BK["本地备份 JSON\nAndroid: Download/Readnest/backups/\n其他: AppDocuments"]
    IMG["相册/相机图片\n(预处理→JPEG bytes)"]
  end

  subgraph External["外部服务（均为可选 / BYOK / 公开查询）"]
    LLM["用户配置 LLM 端点\n(默认 URL: token.sensenova.cn/v1\n协议: OpenAI / Anthropic)"]
    WR["微信读书官方网关\ni.weread.qq.com"]
    GB["Google Books API\nwww.googleapis.com"]
    OL["Open Library\nopenlibrary.org\ncovers.openlibrary.org"]
    SC["通用搜索服务\n(默认: api.bing.microsoft.com)"]
    GH["GitHub Releases API\napi.github.com"]
  end

  DB -->|"报告/自动报告: facts + bookList(≤40) + nextCandidates(≤38)"| LLM
  DB -->|"元数据兜底: 书名/作者/分类词表"| LLM
  DB -->|"AI 画像标签: 周期/总数/状态·分类·来源分布"| LLM
  DB -->|"AI 推荐: 藏书数/分类·高频作者·状态分布"| LLM
  IMG -->|"截图/拍照识别: JPEG base64\n(需 image_llm_consent=true)"| LLM
  KS -.->|"鉴权头 (Bearer / x-api-key)"| LLM
  KS -.->|"鉴权头 (Bearer)"| WR
  KS -.->|"鉴权头 (Ocp-Apim + X-Goog)"| SC
  DB -->|"书名/作者/bookId"| WR
  DB -->|"书名/作者关键词"| GB
  DB -->|"书名/作者关键词"| OL
  DB -->|"主题关键词"| SC
  DB -->|"备份快照 (缺 reading_plans!)"| BK
  GH -.->|"手动检查更新 (无用户数据)"| Device
```

> **重要观察**：`llmBaseUrlProvider` 默认值为 `https://token.sensenova.cn/v1`、默认模型为 `sensenova-6.8-flash-lite`（`app/lib/providers.dart:48-50`、`ai_client.dart:593-594`）。由于默认无 API Key，未配置 Key 时**不会**发起任何 LLM 请求；但一旦用户填写 Key 未改 Base URL，数据会发往商汤 SenseNova（中国境内端点）。

---

## 二、全部出站请求逐项清单

| # | 功能 | 触发条件 / 默认值 | 目标地址 | 实际发送字段（代码证据） | 不发送字段 | 授权 / 撤销 |
|---|---|---|---|---|---|---|
| 1 | **AI 阅读报告（手动）** | 用户点击生成（需 `llm.available`） | 用户配置 `llm_base_url` | 见第三节逐字段明细（`report_pipeline.dart:254-687`） | `notes` 表正文、`books.review`/`summary`/`highlights`、`isbn13`、`description`、`publisher`、`borrowedFrom`、`dueAt`、`extra`、封面 | 无独立同意弹窗（依赖首次启动隐私弹窗 + 用户主动点击） |
| 2 | **AI 阅读报告（启动自动补生成）** | **默认开启**（`enabled == '0'` 才关，`providers.dart:262`）；首次隐私同意且 `llm.available` 时启动自动触发 | 用户配置 `llm_base_url` | 与 #1 完全相同（`auto_report_service.dart:164-179`） | 同 #1 | **高注意**：配了 LLM Key 的用户，下次启动会**静默后台发请求**并消耗 Token；可在报告设置关闭（`auto_report_enabled`） |
| 3 | **截图 / 拍照书名识别** | 用户选图；**授权默认 `false`**（`providers.dart:135`） | 用户配置 `llm_base_url` | 选定图片（经 `ImagePreprocessor.toJpegBytes` 压成 JPEG，长边 ≤1280，质量 85，若 `ocr_enhance=true` 则先灰度放大）的 Base64 + 识别提示词（`llm_shelf_parser.dart:47-52`、`ai_client.dart:686-749`） | 任何 SQLite 书库/笔记数据 | 首次上传前弹窗（`add_book_sheet.dart:228-256`）；可在 **设置 → 截图识别 → 允许上传图片给 AI** 撤销（`settings_page.dart:854-856`） |
| 4 | **导入时 LLM 元数据兜底** | `ImportManager.llmFallback` 默认 **`false`**（`import_manager.dart:54,60`），开启且公开源失败时触发 | 用户配置 `llm_base_url` | `title`、可选 `author`、当前生效分类词表显示名（`ai_client.dart:1036-1057`） | 笔记、进度、评分、ID、其他书籍 | 默认关闭 |
| 5 | **AI 阅读画像性格标签** | 用户点击生成（`profile_sections.dart:120-131`） | 用户配置 `llm_base_url` | 统计区间标签、区间书籍总数、状态分布计数、分类分布计数、来源分布计数（`profile_sections.dart:101-118`） | 书名、作者、笔记、单书记录 | **未在 `docs/06`/`07` 隐私政策中披露** |
| 6 | **发现页 AI 推荐（档②）** | 用户在发现页触发联网推荐且配置了 LLM Key | 用户配置 `llm_base_url` | 藏书总数、Top 6 分类分布、**Top 5 高频作者名与本数**、状态分布、可选用户主题关键词（`recommendation_service.dart:335-415`） | 书名、笔记、评分、日期 | **未在 `docs/06`/`07` 隐私政策中披露**（含高频作者名！） |
| 7 | **发现页搜索+AI 整理（档④）** | 同时配置 `search_key` + `llm_key` | 用户配置 `search_endpoint`（默认 Bing）→ 再发 `llm_base_url` | 先发 `{'query': '<主题> 好书 推荐'}` 至搜索服务（**同时附带 `Ocp-Apim-Subscription-Key` 与 `X-Goog-Api-Key` 两个头！** `search_client.dart:70-80`）；再将搜索结果的 `title`/`snippet` 发给 LLM | 书名、笔记 | **未在 `docs/06`/`07` 隐私政策中披露**；双头携带 Key 有凭据外泄给无关头/代理风险 |
| 8 | **微信读书同步** | 用户填写 `weread_key` 并主动触发 | `https://i.weread.qq.com/api/agent/gateway` | `Authorization: Bearer <weread_key>`、`api_name`、`/book/getprogress` 等带 `bookId`、`/store/search` 带 `keyword`（`ai_client.dart:18-75`） | 本地笔记、其他平台书目 | 主动填写 Key 与触发；已披露 |
| 9 | **公开书目元数据与封面** | 导入或书目搜索时触发 | `googleapis.com/books/v1/volumes`、`openlibrary.org/search.json`、`covers.openlibrary.org` | 仅查询关键词（书名/作者）或封面 URL（`ai_client.dart:410-476`） | 笔记、进度、评分、ID | 已披露 |
| 10 | **检查更新** | 用户在设置页手动点击检查更新 | `api.github.com/repos/kjlintong/reading-tracker/releases/latest` | 仅 `User-Agent: Readnest <version>`（`update_checker.dart:111-120`） | 无任何用户/设备识别数据 | **未在 `docs/06`/`07` 隐私政策中提及**（低风险，建议补一句） |
| 11 | **本地/自动备份** | 用户手动导出，或首次隐私同意后默认每周自动执行（`auto_backup.dart:48-51`） | **仅本地文件系统**（`Download/Readnest/backups/` 或降级私有目录） | `books`、`reading_logs`、`notes`、`llm_reports`、`settings`（**缺失 `reading_plans`、`import_batches`**） | `flutter_secure_storage` 中的 API Key 不在备份内 | 不上传网络；**`docs/06` §5 漏写自动备份段**（与 `docs/07`、`store/web/privacy.html` 漂移） |

---

## 三、AI 阅读报告实际发送字段逐项核查

证据文件：`app/lib/data/report_pipeline.dart`、`app/lib/models/reading_plan.dart:329-342`、`app/lib/ai/ai_client.dart:1111-1174`。

### 3.1 `facts`（统计与衍生事实表）

| 字段 | 是否发送 | 来源 / 说明 |
|---|---|---|
| `total`, `shelfTotal` | ✅ 发送 | 书架总本数（全量，含未清理残条） |
| `wish`, `wishAdded` | ✅ 发送 | 想读总数 / 周期内新入库想读数 |
| `finished` | ✅ 发送 | 周期内 `finishedAt` 命中数 |
| `reading`, `stalled` | ✅ 发送 | 周期内活跃在读 / 进度 <15% 的活跃在读 |
| `ratedCount`, `avgRating` | ✅ 发送 | 评分数量与平均分 |
| `periodEnd` | ✅ 发送 | 窗口锚点日期（`YYYY-MM-DD`） |
| `recentDays`, `finishedRecent`, `wishAddedRecent` | 条件发送 | 周期跨度 ≥60 天时发送 |
| `halfYearDays`, `finishedHalfYear`, `wishAddedHalfYear` | 条件发送 | 周期跨度 ≥240 天时发送 |
| `categoryTop` | ✅ 发送 | Top 6 分类 `{name(本地化显示名), count}` |
| `sourceTop` | ✅ 发送 | Top 4 来源 `{name(本地化显示名), count}` |
| `hasLogs` | ✅ 发送 | 布尔值 |
| `minutes`, `streak` | 条件发送 | `hasLogs == true` 时发送（**注意：当前为全时段口径，非周期内口径**，`report_pipeline.dart:609-610`） |
| `plans` | 条件发送 | 活跃且 `createdAt` 落在周期内的阅读计划数组：`kind`, `title`(可选), `target`, `current`, `achieved`, `ratio`, `targetMinutesPerDay`(可选), `dueDate`(可选), `daysUntilDue`(可选), `doneAt`(可选) |
| 衍生指标 | 条件发送 | `silenceDays`, `finishedMonths`, `backlogYears`, `topCategoryShare`, `readingAgeDays`, `ratingSpread`, `unratedFinished`, `highRated`, `highRatedPeriod` |

### 3.2 `bookList` 与 `nextCandidates`（书籍明细）

两者均调用 `_bookEntry(Book b, {DateTime? recentSince})`（`report_pipeline.dart:447-470`）：

| 字段 | 是否发送 | 备注 |
|---|---|---|
| `id` | ✅ 发送 | 内部书籍 ID（供模型引用并做白名单校验） |
| `title` | ✅ 发送 | 书名 |
| `author` | 条件发送 | 仅 `authors.first`（首位作者） |
| `category` | 条件发送 | `categoryLabel(categoryPrimary)` |
| `status` | ✅ 发送 | `wish` / `reading` / `finished` / `shelved` |
| `rating` | 条件发送 | 仅 `rating > 0` |
| `progress` | 条件发送 | 仅 `progressPercent > 0`（四舍五入整数） |
| `finishedAt`, `startedAt` | 条件发送 | 仅日期 `YYYY-MM-DD` |
| `addedAt` | ✅ 发送 | `createdAt` 的日期 `YYYY-MM-DD` |
| `recent` | 条件发送 | 仅在近期窗口内时为 `true` |
| `subtitle`, `translators`, `publisher`, `publishedAt`, `isbn13` | ❌ 不发送 | — |
| `coverUrl`, `coverLocalPath` | ❌ 不发送 | — |
| `tags`, `description`, `language`, `pageCount`, `wordCount` | ❌ 不发送 | — |
| `format`, `source`, `sourceBookId`, `sourceUrl` | ❌ 不发送 | — |
| `isBorrowed`, `borrowedFrom`, `dueAt`, `rereadCount`, `extra` | ❌ 不发送 | — |
| **`review`, `summary`, `highlights`** | ❌ **不发送** | 明确默认不进入报告 |
| **`notes` 表全部记录** | ❌ **不发送** | 明确默认不进入报告 |
| **`reading_logs.note`** | ❌ **不发送** | 仅汇总分钟数 |

> **关键发现 — 数量上限披露不准确**：
> - `buildBookList`（`report_pipeline.dart:479-510`）确实硬性截断为 **40 本**。
> - 但同一提示词还同时发送 `nextCandidates`（`report_pipeline.dart:517-571`）：6（在读）+ 12（最近想读）+ 12（同分类未读）+ 8（同作者未读）= **最多 38 条**。
> - 两者虽有重叠，但去重后的总书籍记录数**完全可能超过 40 条（理论上最高可达 78 条，取决于 `activePool` 规模）**。
> - 对外文档（`README.md:39,131`、`docs/06:45`、`docs/07:45`、`store/web/readnest-site/index.html`）均只写「最多 40 条 / up to 40 book records」，未准确说明 `nextCandidates` 集合。

### 3.3 其他进入提示词的内容

- 风格预设 `persona` / `instruction`（`report_style.dart`）或**用户自定义提示词 `customPrompt`**（`ai_client.dart:1121-1135`）。
- 界面语言代码与自称（`languageName(languageCode)`）。

---

## 四、截图 AI 识别授权链路核查

| 审计问题 | 代码事实 | 证据 | 结论 |
|---|---|---|---|
| 默认值是否关闭？ | `imageLlmConsentProvider` 初始值为 `false` | `app/lib/providers.dart:135` | ✅ 默认关闭 |
| 首次是否明确告知？ | 调用 `_recognize()` 前先 `_ensureImageConsent()`；未同意则弹 `AlertDialog`（`imageUploadConsentTitle` / `imageUploadConsentBody`） | `app/lib/ui/add_book_sheet.dart:183-256` | ⚠️ **弹窗已存在，但文案有误导**：见下方「文案一致性」 |
| 拒绝后是否只用本地 OCR？ | **不存在本地 OCR**。拒绝后直接返回 `candidates: []` 并提示 `s_b85e4cbc` | `app/lib/ui/add_book_sheet.dart:184-191` | ✅ 与 v1.4.0 隐私政策一致（不上传、无离线兜底） |
| 是否有随时撤销入口？ | 存在：`Settings → 截图识别 → 允许上传图片给 AI`（`SwitchListTile`） | `app/lib/ui/settings_page.dart:854-856` | ✅ 入口真实存在 |
| 撤销后是否真生效？ | 切换开关调 `saveSetting(ref, 'image_llm_consent', '$v')`，同步写 SQLite `settings` 表并更新 `imageLlmConsentProvider`；下次 `_ensureImageConsent()` 立即重新弹窗阻断 | `providers.dart:457-472,502-503`、`add_book_sheet.dart:229` | ✅ 真生效 |
| 5 语种文案是否一致？ | 已检查 `app_en/zh/de/fr/es.arb` | 见下表 | ❌ **严重措辞偏差**：「本次上传」vs 实际「永久记住」 |

### 4.1 授权弹窗与设置页文案核查（5 语种）

- `imageUploadConsentBody`（所有 5 种语言）：
  - `zh`：「是否允许**本次上传**？」（`app_zh.arb:71`）
  - `en`：「Allow **this upload**?」（`app_en.arb:71`）
  - `de`：「**Diesen Upload** zulassen?」（`app_de.arb`）
  - `fr`：「Autoriser **cet envoi** ?」（`app_fr.arb`）
  - `es`：「¿Permitir el envío?」（`app_es.arb`）
  - **与代码不符**：`add_book_sheet.dart:250-251` 在用户点击「允许」后执行了 `saveSetting(ref, 'image_llm_consent', 'true')`，即**持久化为长期授权**，后续上传**不再询问**，直到用户手动去设置关闭。弹窗文本未告知「将会记住此选择，后续上传不再弹窗，可在设置中随时关闭」。
- `s_8de14f3e`（设置开关副标题，5 语种均一致）：「默认关闭。关闭后，下次截图识别会再次征求你的同意。」— ✅ 与代码一致。
- `s_b85e4cbc`（未授权拒绝提示，5 语种均一致）：「截图或拍照导入需要先授权上传图片才能识别，请在「设置 → 截图识别」中开启。」— ✅ 与代码一致。
- **额外细节**：
  - `add_book_sheet.dart:138-146` 在 `_ensureImageConsent()` 之前就先执行了 `ImagePreprocessor.enhanceToFile` 生成临时增强 PNG 文件（虽然在 `finally` 中清理且未上传，但建议把授权检查前置到预处理之前，避免无谓写临时文件）。
  - `image_preprocess.dart:13` 的注释仍提及「端侧 ML Kit」，但实际代码被用于多模态大模型上传前的预处理（且默认开启 `ocr_enhance = true` 会把截图转灰度放大，可能降低多模态模型对彩色封面的识别准确度）。

---

## 五、文档 / 隐私政策 / UI 文案一致性问题清单

| # | 不一致项 | 位置证据 | 建议修复方向 |
|---|---|---|---|
| 1 | 授权弹窗写「允许本次上传 / Allow this upload」，实际代码持久化为长期授权 | `app_*.arb:71` vs `add_book_sheet.dart:250-251` | 要么改文案明确告知「将记住此选择，直至你在设置中关闭」，要么改为每次确认（或拆为「仅本次」/「记住选择」）。 |
| 2 | 对外承诺报告只发送「最多 40 条书籍记录」，实际还发独立的 `nextCandidates`（最多额外 38 条） | `README.md:39,131`、`docs/06:45`、`docs/07:45`、`store/web/readnest-site/index.html` vs `report_pipeline.dart:479-571` | 代码侧对 `bookList ∪ nextCandidates` 统一做总量 ≤40 限制，或同步如实更新全部政策与 README 文案。 |
| 3 | `docs/06-隐私政策(中文).md` §五缺失自动备份说明，与 `docs/07` §5 和 `store/web/privacy.html:48` 不一致 | `docs/06-隐私政策(中文).md:75-81` | 同步补全 `docs/06` 第五节自动备份条目，并统一从同一源生成 HTML。 |
| 4 | 未在隐私政策中披露 **AI 推荐（含高频作者名）**、**AI 画像标签**、**通用搜索服务**、**检查更新（GitHub API）** | `docs/06`、`docs/07` vs `recommendation_service.dart:335-415`、`profile_sections.dart:101-131`、`search_client.dart:70-80`、`update_checker.dart:111-120` | 补充隐私政策对应条目，明确各自发送字段与接收方。 |
| 5 | `docs/06`、`07` 宣称「完整导出 / 恢复」，但 `reading_plans` 未被备份 | `backup.dart:18-24` | Phase 1 修复备份范围（须 Ryan 确认版本变更）。 |
| 6 | 首次启动隐私弹窗（`privacy_consent_dialog.dart`）拒绝后仍允许离线使用，但 `HomeShell` 只是跳过自动备份？**核查发现 `HomeShell._initState`（`main.dart:124-160`）在用户点「不同意」后仍继续执行了 `runAutoReportsIfDue` 与 `AutoBackup.runIfDue`！** | `app/lib/main.dart:124-160`、`privacy_consent_dialog.dart:37-58` | **重要合规漏洞**：`_ensurePrivacyConsent()` 返回后无论 `agreed` 真假，后续 `runAutoReportsIfDue` 与 `AutoBackup.runIfDue` 都会照常执行（注释虽说「拒绝时不写备份」，代码并未用 `if (agreed)` 拦截）！虽首装通常无 LLM Key 不触发联网，但用户拒绝隐私政策后依然触发了自动备份写盘。建议立即在后续 PR 门控（本次只读审计不修改）。 |
| 7 | `SearchClient.search` 同时把用户 `search_key` 塞进 `Ocp-Apim-Subscription-Key` 和 `X-Goog-Api-Key` 两个厂商专属头 | `app/lib/ai/search_client.dart:72-77` | 按用户所选服务商或配置项仅发送所需头，避免无谓发送 Key。 |
| 8 | 默认 LLM Base URL 指向商汤 SenseNova，未配 Key 不发送，但缺乏在政策/说明中的提示 | `providers.dart:48-50`、`ai_client.dart:593-594` | 对海外用户明确提示需自行选择服务商（如 OpenAI / Anthropic / Ollama 本地模型），并标注默认预设为第三方服务商。 |
| 9 | 外部输入防提示词注入机制缺失 | `report_pipeline.dart`、`llm_shelf_parser.dart`、`recommendation_service.dart:520-557` | 当前将书名、用户自定义提示词、搜索摘要直接拼入 Prompt，无边界隔离或清洗；为 Phase 3–6 引入 Agent / MCP 前必须补防注入策略。 |
| 10 | 旧文档（`docs/01`、`05`、`08`、`09`）仍描述 ML Kit 端侧 OCR | 如 `docs/01:16`、`docs/05:21`、`docs/08:95` | 归档或顶部加「历史文档 / 已由 v1.4.0 变更」提示，防止外部审查误判。 |
| 11 | **笔记/API Key 日志风险核查** | `app/lib/` 中未发现上传日志或远程上报；仅存在 `debugPrint` 输出预处理异常 | 未来接入 Python Local API / Agent / MCP 时必须严格禁止将 `notes.content`、`review`、`highlights`、API Key 写入日志与追踪事件。 |

---

## 六、面向 Readnest 2.0 的隐私与权限红线建议

1. **分级授权模型**（Phase 1 设计数据层时预留）：
   - `library_metadata`（书目、状态、进度、评分、日期）：读取默认可授权。
   - `reading_stats`（统计汇总）：读取默认可授权。
   - `reading_plans`（阅读计划）：读取默认可授权；**写入需显式确认 + 审计记录**。
   - `notes_and_highlights`（`notes` 表、`books.review`/`summary`/`highlights`）：**高敏感数据，独立开关、默认拒绝**，未授权时 MCP/Agent 工具一律返回权限拒绝而非空列表。
   - `image_upload`（截图/封面发多模态模型）：保持默认关闭 + 明确区分「本次允许」与「长期记住」。
2. **修复 `main.dart:124-160` 隐私拒绝后的执行门控**：仅在 `PrivacyConsent.isAccepted() == true` 时运行 `runAutoReportsIfDue` 与 `AutoBackup.runIfDue`。
3. **建立可测试的 `PayloadBuilder`**：把 AI 报告、推荐、标签、元数据推断的出站 JSON 构造器全部抽成纯函数并加字段白名单单元测试，确保「隐私政策承诺 === 实际发送字段」。
