# Readnest 2.0 Windows 兼容性审计报告

> 审计阶段：Phase 0（只读静态审计，未改动 `pubspec.yaml`、`app/windows/` 或任何业务代码）
> 审计环境：**Linux**。本环境**无法执行 Windows 构建、CMake 配置或运行期实测**。
> 证据纪律：每项结论严格区分「**代码/配置/lock 证据**」与「**推测/未实测**」，不把未经 Windows 真机构建验证的能力写成「已支持」。

---

## 一、`app/windows/` 目录现状核查

经核查，仓库内**已存在完整结构的 Flutter Windows 平台工程**（并非空目录，也已记录在 `app/.metadata:21-24`），但仍处于**模板默认状态，尚未产品化与实测**：

### 1.1 已有文件与证据

- `app/windows/CMakeLists.txt`：标准 Flutter Windows CMake 模板（C++17，`/W4 /WX`，`include(flutter/generated_plugins.cmake)`）。
- `app/windows/flutter/generated_plugins.cmake` 与 `generated_plugin_registrant.cc`：已登记 5 个原生插件：
  - `file_selector_windows`
  - `flutter_secure_storage_windows`
  - `gal`
  - `share_plus`
  - `url_launcher_windows`
  - `FLUTTER_FFI_PLUGIN_LIST` 为空。
- `app/windows/runner/`：`main.cpp`、`flutter_window.cpp/.h`、`win32_window.cpp/.h`、`utils.cpp/.h`、`Runner.rc`、`runner.exe.manifest`、`resources/app_icon.ico`（33,772 字节）。

### 1.2 仍为模板残留/待改造之处

| 项 | 现状证据 | 影响 |
|---|---|---|
| 可执行文件名与窗口标题 | `set(BINARY_NAME "reading_tracker")`（`CMakeLists.txt:7`）；`window.Create(L"reading_tracker", origin, size)`（`main.cpp:30`） | 用户看到的是 `reading_tracker.exe` 和旧标题，而非 `Readnest` |
| 版本与公司元数据 | `CompanyName: "cn.reading"`, `ProductName: "reading_tracker"`, `OriginalFilename: "reading_tracker.exe"`（`Runner.rc:85-91`） | 需改为 Readnest / Tong Lin，并与 `pubspec.yaml` 版本同步 |
| 应用图标 | `resources/app_icon.ico`（未校验是否已替换为 Readnest 品牌图标） | **未实测/待目测**（可能仍是 Flutter 默认图标） |
| `sqlite3.dll` 打包 | `app/windows/` 下**无任何 `.dll` 文件**，且 `pubspec.yaml` / `pubspec.lock` **无 `sqlite3_flutter_libs`** | **高风险（未实测）**：桌面发行包若无 `sqlite3.dll`，运行期打开数据库可能失败 |
| Windows 构建脚本 / CI | `scripts/` 与 `codemagic.yaml` 均无 Windows 构建配置 | 缺乏自动化构建验证 |
| F-Droid 配置 | `metadata/io.github.ltong9463.readnest.yml:65` 在 Android 构建时 `rm -rf app/windows` | 不影响 Android 构建，仅作说明 |

---

## 二、逐插件 Windows 兼容性审计

> 版本来源：`app/pubspec.yaml` 与 `app/pubspec.lock`。
> 「支持判定」仅反映**仓库 lock 中的 Windows 实现包存在性与代码结构证据**；所有插件在当前 Linux 环境下均为 **Windows 未实测**。

### 2.1 任务书重点指定插件

| 插件 | 当前版本（`pubspec.yaml` / `lock`） | Windows 证据（lock / registrant / 源码） | 实测状态 | 风险与适配/替代方案 |
|---|---|---|---|---|
| `sqflite` / `sqflite_common_ffi` | `sqflite: ^2.3.3` (`2.4.1`)<br>`sqflite_common_ffi: '2.3.4+4'` (`2.3.4+4`)<br>传递：`sqlite3: 2.9.4` | `sqflite` 仅含 `sqflite_android`/`sqflite_darwin`，无 Windows 实现；`sqflite_common_ffi` 通过 FFI 支持 Windows/Linux/macOS。`app/lib/data/database.dart:44-47` 已写 `if (Platform.isWindows \|\| ...) { sqfliteFfiInit(); databaseFactory = databaseFactoryFfi; }`。<br>**缺口**：无 `sqlite3_flutter_libs`，仓库 `app/windows/` 无 `sqlite3.dll`。 | **未实测** | **高风险**：Release 打包到干净 Windows 机器时可能找不到 `sqlite3.dll`（推测）。<br>**方案**：① Phase 2 引入 `sqlite3_flutter_libs`（注意先核实其与 Flutter 3.24.5 / Dart 3.5 的兼容版本，或升级 Flutter 后接入）或在 CMake 安装步骤打包官方 `sqlite3.dll`；② 在 Windows 实机测试打开/建表/v1→v9 迁移/并发读写/中文路径。③ 若升级 Dart >=3.7，评估放宽 `sqflite_common_ffi` 锁版本。 |
| `flutter_secure_storage` | `^9.2.0` (`9.2.4`) | lock 含 `flutter_secure_storage_windows: 3.1.2`；已登记在 `generated_plugins.cmake:7` 与 `generated_plugin_registrant.cc:18`。`app/lib/services/secret_store.dart:11-20` 仅显式传了 `aOptions`/`iOptions`，未显式传 `wOptions`（走插件默认 Windows 实现，据插件机制通常为 DPAPI / Credential Manager 加密文件，**本次未在 Windows 验证，属文档/常识推测**）。 | **未实测** | **中风险**：需在 Windows 实机验证：① C++ 编译是否依赖特定 Visual Studio / ATL 组件；② 写入/重启后读取 API Key；③ 避免在 `SecretStore` 失败时静默退回内存副本（`secret_store.dart:32-44`）导致重启丢 Key 而不自知（建议桌面端至少记录状态或提示用户）。 |
| `image_picker` | `^1.1.2` (`1.1.2`) | lock 含 `image_picker_windows: 0.2.1+1`（其底层依赖 `file_selector_windows: 0.9.3+4`，已登记在 `generated_plugins.cmake:6`）。`add_book_sheet.dart:55,122,665,671` 调用 `gallery` 与 `camera`；`book_form_page.dart:90` 调用 `gallery`。 | **未实测** | **中风险**：`gallery` 在 Windows 走文件选择对话框（预期可用，未实测）；**`camera` 在 Windows 无内置默认实现**（通常需要配置 `cameraDelegate` 或抛不支持异常，属插件公开限制/推测）。<br>**方案**：Windows 端隐藏/禁用「拍照导入」入口，仅保留「选择本地图片/截图文件」或拖拽导入。 |
| `file_picker` | `^9.0.0` (`9.2.3`) | `file_picker` 9.x 为 federated/FFI 方式直接调 Win32 对话框（lock 含 `win32: 5.10.1`，故不出现在 `generated_plugins.cmake`）。`backup_page.dart:56-68` 已对 `saveFile` 写 `catch` 回退到 `getApplicationDocumentsDirectory()`；`add_book_sheet.dart:259,327` 使用 `pickFiles` 选 CSV。 | **未实测** | **低-中风险**：`pickFiles` / `saveFile` 在 Windows 上需验证：① `withData: true` 读取大 JSON 备份的性能；② 含中文/空格路径读写；③ `saveFile` 返回路径与写入字节语义（桌面端 `saveFile` 历史版本有时仅返回路径而不写字节，需实测 `backup_page.dart:56-60` 是否真正落盘！）。<br>**方案**：Windows 实测若 `saveFile` 未代写文件，则显式 `File(saved).writeAsBytes(bytes)`。 |
| `flutter_local_notifications` | `^17.2.3` (`17.2.4`) | lock **无任何 Windows 实现包**（仅 `flutter_local_notifications_linux: 4.0.1` 与平台接口）；`generated_plugins.cmake` **未登记**。`plan_reminder.dart:196-240` 仅处理 `Platform.isAndroid` / `Platform.isIOS`，桌面端返回 `false` / `ReminderOutcome.unavailable`。 | **明确不支持（基于 lock 证据）** | **中风险（功能缺口）**：在 Windows 上无法使用现有插件做本地定时通知。<br>**方案**：Phase 2 明确将桌面通知标为「规划中/暂不支持」，在 Windows UI 隐藏 Android 专属的电池优化、自启动、通知体检面板（`settings_page.dart:1009-1017`）；后续如需桌面通知，评估 `local_notifier` 或插件新版 Windows 支持（或暂不做后台常驻提醒）。 |
| `media_store_plus` | `^0.1.3` (`0.1.3`) | **纯 Android Scoped Storage 插件**；`generated_plugins.cmake` **未登记**。`auto_backup.dart:110` 调用 `MediaStore.ensureInitialized()` 并 `catch` 降级到 `getApplicationDocumentsDirectory()`（`auto_backup.dart:284-290`）。 | **明确不支持（Android 专有）** | **中风险（架构缺口）**：Windows 无 MediaStore 概念；当前降级会写入用户文档目录根目录而非子目录 `Readnest/backups/`，且 `AutoBackup._listDownloadFiles`（`auto_backup.dart:400`）调 Android MethodChannel 失败返回空列表，但会回落到 `getApplicationDocumentsDirectory()` 全量列出文件（`auto_backup.dart:422-432`）。<br>**方案**：抽离 `BackupStorageAdapter`：Android 用 `MediaStoreBackupStorage`，Windows 用标准文件系统（用户可配置目录或 `Documents/Readnest/backups/`，与数据库隔离且支持轮转）。 |
| `path_provider` | `^2.1.4` (`2.1.5`) | lock 含 `path_provider_windows: 2.3.0`（Dart FFI + `win32: 5.10.1`）。`database.dart:48` 调用 `getApplicationDocumentsDirectory()`。 | **未实测** | **低-中风险**：**路径语义问题**——Windows 上 `getApplicationDocumentsDirectory()` 通常指向用户可见的 `C:\Users\<user>\Documents\`，直接把 `reading_tracker.db` 放在根目录容易被用户误删/被 OneDrive 同步（**高风险：OneDrive 同步正在打开的 SQLite 易损坏！**）。<br>**方案**：Windows 端数据库建议改用 `getApplicationSupportDirectory()`（通常为 `%APPDATA%\...` 或按品牌目录隔离），或至少放在专属子目录 `Readnest\data\`，并明确与备份目录分离。 |
| `dio` | `^5.7.0` (`5.11.1`) | 纯 Dart（依赖 `dart:io` HttpClient），无原生插件依赖。 | **未实测** | **低风险**：标准 HTTP 客户端通常可直接运行于 Windows。需实测系统代理环境、TLS 证书与连接超时表现，以及未来对接本地 Python API（`127.0.0.1`）时的超时/回环访问。 |
| `flutter_riverpod` / `riverpod` | `^2.6.1` (`2.6.1`) | 纯 Dart/Flutter 状态管理，无原生依赖。 | **未实测** | **极低风险**：完全跨平台。 |

### 2.2 `pubspec.yaml` 中其余所有依赖

| 插件/包 | 当前版本（`lock`） | Windows 证据 | 实测状态 | 适配/替代建议 |
|---|---|---|---|---|
| `shared_preferences` | `2.5.3` | lock 含 `shared_preferences_windows: 2.4.1`（Dart/JSON 文件，无 C++ 插件项） | **未实测** | 低风险；仅存 `privacy_consent_v1`，需验证 Windows 下与 `path_provider` 目录配合。 |
| `cached_network_image` | `3.4.1` | 传递依赖 `flutter_cache_manager: 3.4.1` → `sqflite` / `path_provider` | **未实测** | **中风险（需重点验证）**：确认 `main.dart` 先初始化 `databaseFactory = databaseFactoryFfi` 后，`flutter_cache_manager` 的缓存库能否在 Windows 正常读写；若异常可改用纯内存/文件缓存实现或 `Image.network` 兜底。 |
| `gal` | `2.3.3` | 已登记在 `generated_plugins.cmake:8` 与 `generated_plugin_registrant.cc:20`（`GalPluginCApi`） | **未实测** | **中风险**：仅在 `profile_sections.dart:439` 保存分享图时调用。需在 Windows 实机确认编译通过与保存目标目录；也可在桌面端直接走 `FilePicker.saveFile` 另存 PNG，减少原生依赖风险。 |
| `share_plus` | `10.1.4` | 已登记在 `generated_plugins.cmake:9` 与 `generated_plugin_registrant.cc:22` | **未实测** | 低-中风险：Windows 共享面板行为与移动端不同，分享图建议在桌面端优先提供「保存图片 / 复制到剪贴板」。 |
| `url_launcher` | `6.3.1` | lock 含 `url_launcher_windows: 3.1.4`；已登记在 `generated_plugins.cmake:10` | **未实测** | 低风险：用于打开外部浏览器（隐私政策、打赏链接）。 |
| `fl_chart` | `0.69.2` | 纯 Flutter 绘制，无原生依赖 | **未实测** | 低风险；桌面宽屏下需优化图表尺寸与交互（hover tooltip）。 |
| `screenshot` | `3.0.0` | 纯 Flutter `RenderRepaintBoundary` 离屏截图 | **未实测** | 低风险；需实测 Windows DPI 缩放下的清晰度。 |
| `image` | `4.10.1` | 纯 Dart 图像解码/编码 | **未实测** | 低风险（注意大图 CPU 占用，`compute` isolate 可用）。 |
| `csv` | `6.0.0` | 纯 Dart | **未实测** | 低风险（Windows CSV 常见 `\r\n` 换行符！当前 `add_book_sheet.dart:267,335` 硬编码 `CsvToListConverter(eol: '\n')`，**在 Windows 导出的 CRLF CSV 上易留尾部 `\r` 或解析异常**，建议 Phase 1/2 改为自动识别换行符）。 |
| `path` | `1.9.0` | 纯 Dart（自动适配 `\` 与 `/`） | **未实测** | 低风险；排查 `backup_page.dart:65` 等手写 `'/'` 拼接处改为 `p.join`。 |
| `intl` | `0.19.0` | 纯 Dart（版本区间兼容 `>=0.19.0 <0.21.0`） | **未实测** | 低风险。 |
| `timezone` | `0.9.4` | 纯 Dart 时区数据 | **未实测** | 低风险。 |

---

## 三、UI / 平台交互适配缺口清单（非插件层面）

| 位置 | 现状 | Windows 适配需求 |
|---|---|---|
| `app/lib/main.dart:245-265` | 固定底部 `NavigationBar`（5 Tab 手机导航） | 桌面端改为 `NavigationRail` / 左侧边栏 + 多栏工作区布局（简报第 1 节：不是 Android UI 放大版） |
| `app/lib/ui/add_book_sheet.dart:610` | `showModalBottomSheet`（固定 `0.92 * height`）+ 含「拍照导入」 | 桌面端改为对话框/侧滑面板；隐藏拍照入口；支持拖放文件导入（CSV/JSON/图片） |
| `app/lib/ui/settings_page.dart:1009-1017` | 无条件显示通知设置、电池优化、国产 ROM 自启动按钮 | Windows 端隐藏 Android 专有项，增加「数据目录打开」「本地 Agent / MCP 服务管理（Phase 3/4 预留）」分区 |
| `app/lib/ui/backup_page.dart:65` | 手动拼接 `'${dir.path}/$name'` | 统一改用 `p.join`，避免混合斜杠 |
| `app/lib/ui/book_detail_page.dart`、`shelf_page.dart` | 移动端单栏布局、触控优先 | 桌面端增加键盘快捷键、表格/列表高密度视图、多条件筛选面板、主从双栏详情 |
| `app/lib/services/auto_backup.dart` | 仅按 Android `MediaStore` 设计 | 抽离平台存储适配器；Windows 默认写 `Documents/Readnest/backups/`（与 `%APPDATA%` 下的活库分离） |
| `app/lib/ui/add_book_sheet.dart:267,335` | `CsvToListConverter(eol: '\n')` | 兼容 Windows `\r\n` 与 UTF-8 BOM |

---

## 四、Windows 实机验证清单（留给 Phase 2 执行）

由于本审计在 Linux 执行，以下项目**必须在真实 Windows 10/11 环境验证后**才能将对应能力标记为「已支持」：

1. 在 Windows + Visual Studio C++ Build Tools 下执行 `flutter build windows --debug` 与 `--release`，确认 5 个已登记插件全部编译链接通过（重点关注 `flutter_secure_storage_windows` 与 `gal`）。
2. 在未安装开发工具的干净 Windows 目录/虚拟机运行 Release 包，确认 `sqlite3.dll` 可正常加载、数据库建表与读写无报错。
3. 验证 `path_provider_windows` 实际返回路径（含中文用户名场景与 OneDrive 重定向场景）。
4. 验证 `flutter_secure_storage_windows` 读写/删除 API Key 在应用重启后持久化。
5. 验证 `file_picker` 的 `pickFiles` 与 `saveFile`（含中文文件名、取消操作、是否真正写入字节）。
6. 验证 `cached_network_image` + `flutter_cache_manager` 在 Windows 下不会因 `sqflite` factory 报错。
7. 验证 `gal` 与 `share_plus` 在 Windows 的实际行为；如不稳定则切换为 `FilePicker.saveFile` 另存 PNG。
8. 验证 `image_picker` 选图（确认相机入口已隔离）。
9. 验证 `flutter gen-l10n` 与 `app/l10n.yaml` 在选定 Flutter 版本下编译通过（统一 Flutter 版本基线）。
10. 验证 `BINARY_NAME`、`Runner.rc`、`main.cpp` 窗口标题与 `app_icon.ico` 均已更新为 `Readnest`。
