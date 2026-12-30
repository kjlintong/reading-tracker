# Readnest Phase 2：Windows Desktop 基础版（实施记录）

> 分支：`phase2-windows`（基于 `main` @ `2539b97`）
> 实施环境：Linux，Flutter 3.24.5（锁定未升级）。**Windows 构建与运行未在本环境验证**，
> 下方清单需在真实 Windows 10/11 或 CI `windows-latest` 上逐项确认后，
> 才能把对应能力标记为「已支持」。

## 已完成（代码层面）

| 路线图任务 | 实施 |
|---|---|
| 品牌化 | `BINARY_NAME=Readnest`、窗口标题 `Readnest`、`Runner.rc` 元数据（CompanyName=Tong Lin、ProductName/FileDescription/InternalName=Readnest、OriginalFilename=Readnest.exe）；`app_icon.ico` 由 1024 母版重新生成（原为 Flutter 默认图标），含 16–256 共 7 个尺寸 |
| sqlite3.dll 打包 | 引入 `sqlite3_flutter_libs: ^0.5.42`（FFI 插件形式打包各平台 sqlite3 原生库，Windows 为 `sqlite3.dll`）。钉 0.5.x 的原因：0.6.0 起要求 Dart ≥3.10，与 Flutter 3.24.5 自带 Dart 3.5.4 不兼容；0.5.42 约束为 sdk ≥2.12 / flutter ≥3.7。升级 Flutter 后再评估 0.6+ |
| 平台路径适配器 | 新增 `lib/services/app_paths.dart`：桌面端活库放 `getApplicationSupportDirectory()`（避开 OneDrive 同步的 Documents），备份放 `Documents/Readnest/backups/`；移动端路径不变。桌面端旧位置（Documents 根目录）的库自动复制迁移到新位置（含 -wal/-shm，旧文件保留作兜底，新位置已有库时绝不覆盖），有单元测试覆盖 |
| 隔离 Android 专属入口 | 拍照导入入口仅移动端显示（image_picker 在 Windows 无相机实现）；分享图保存桌面端走另存为对话框（替代 gal 相册）；设置页通知体检面板仅移动端显示（flutter_local_notifications 无 Windows 实现，桌面通知规划中）；自动备份在非 Android 不再触碰 MediaStore 插件，直接写备份目录；桌面端设置页新增「数据目录」分区（打开备份/数据目录） |
| 桌面布局 | 宽屏（≥900）左侧 `NavigationRail` + 内容区，窄屏保持底部 `NavigationBar`（断点按宽度，拖窄窗口自动回移动布局）；书架网格列数上限 6→12，列表/详情/单栏页限宽居中；侧栏底部藏书概览走 Phase 1 `ReadApiFacade.get_reading_stats`，与未来 Local Bridge/MCP 同口径 |
| 附带修复 | CSV 导入兼容 CRLF 换行与 UTF-8 BOM（Excel/Windows 导出）；备份导出桌面端核对 saveFile 是否真的写了字节、没写则补写；备份路径拼接统一 `p.join` |

2026-12-30 续推进（同分支）：
- 键盘快捷键 Ctrl/Cmd+1..5 切栏；
- 拖放导入：.csv 书单拖到书架走确认+入库（desktop_drop 0.4.4，
  解析抽为 lib/import/csv_books.dart 与抽屉共用；备份 JSON 不拖放恢复）；
- 宽屏（≥1100）书籍详情双栏（左信息/状态/进度/评分，右简介/书评/笔记）；
- P1-09 部分迁移：书架/阅历/笔记/计划/添加抽屉/发现页改走
  Domain Services；统计/报告/备份/设置/档案/详情页仍直用仓库，待续；
- CI：.github/workflows/ci.yml（analyze+test 与 windows-latest
  Release 构建 + sqlite3.dll 校验，Flutter 3.24.5 锁定）；
- Phase 1 遗留清零：隐私门控专门测试、自动报告默认关闭单源判定、
  设置漏键补齐、SearchClient 只发厂商匹配认证头、ML Kit 死依赖移除、
  报告 minutes/streak 当期口径。

明确未做：桌面本地通知（插件无 Windows 实现）、宽屏表格视图、
UI 全量迁移到 Domain Services（P1-09 剩余 7 个文件）、
Flutter 版本升级（ADR-001）。Phase 3 设计稿见
phase3-local-api-design.md，待确认后启动。

## Windows 实机验证清单（待 Ryan 本地 / CI 执行）

1. `flutter build windows --release` 成功，6 个已登记插件
   （file_selector_windows、flutter_secure_storage_windows、gal、
   share_plus、sqlite3_flutter_libs、url_launcher_windows）全部编译链接通过。
2. Release 目录中存在 `sqlite3.dll`；在未装开发工具的干净目录/虚拟机
   运行 `Readnest.exe`，首次启动建库、增删改查、重启数据不丢。
3. 导入 Android 导出的备份 JSON（设置 → 数据 → 恢复）成功；
   导出备份后核对文件真实落盘且内容完整。
4. 活库实际路径为 `%APPDATA%` 下的 Support 目录；自动备份与
   恢复前快照落在 `Documents\Readnest\backups\`；设置页
   「打开备份/数据目录」能打开对应文件夹。
5. 中文用户名 / OneDrive 重定向 Documents 场景下路径与读写正常。
6. `flutter_secure_storage_windows` 写入 API Key 后重启仍可读出
   （微信读书 Key / 大模型 Key 各验一次）。
7. 选图导入（截图识别）走文件对话框正常；添加图书抽屉无拍照入口；
   设置页无通知体检面板、有数据目录分区。
8. 阅读画像分享图「保存」走另存为对话框，PNG 真实落盘。
9. 窗口标题、任务栏/Alt-Tab 图标、exe 属性（产品名/公司名）均为 Readnest。
10. 窗口拉宽/拉窄时 NavigationRail 与底部导航切换正常；
    书架网格列数随宽度变化。
11. Ctrl+1..5 切栏；拖 .csv 到书架出现提示并可确认导入；
    拖非 CSV 文件有不支持提示；宽屏详情双栏不错位。
12. GitHub Actions CI 两 job 全绿（analyze/test、Windows 构建）。
