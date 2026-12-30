import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'l10n/app_localizations.dart';
import 'l10n/app_loc.dart';
import 'data/database.dart';
import 'perf.dart';
import 'providers.dart';
import 'services/auto_backup.dart';
import 'services/privacy_consent.dart';
import 'ui/privacy_consent_dialog.dart';
import 'ui/shelf_page.dart';
import 'ui/notes_page.dart';
import 'ui/stats_page.dart';
import 'ui/insights_page.dart';
import 'ui/settings_page.dart';
import 'ui/theme.dart';
import 'ui/app_background.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 必须在数据库初始化之前装好本地化。
  //
  // init() 会执行 v1→v2 迁移与首启灌库，两者都会走
  // normalizeCategory → categoryLabel → appLoc。若此时 appLoc 尚未装载，
  // 会直接抛 StateError——表现为「装上就崩 / 首次启动崩」，且崩在 runApp 之前，
  // 用户看不到任何界面。
  //
  // 这里先用平台语言装一份。首帧的 MaterialApp.builder 会用解析后的 locale
  // 覆盖它，所以最终语言仍以系统设置为准；这一步只保证「启动期也能取到文案」。
  setAppLoc(await S.delegate.load(
    WidgetsBinding.instance.platformDispatcher.locale,
  ));

  await AppDatabase.instance.init();

  runApp(const ProviderScope(child: ReadingTrackerApp()));
}

class ReadingTrackerApp extends StatelessWidget {
  const ReadingTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 用 Consumer 而不是把整个 App 变成 ConsumerWidget：
    // 只有主题/语言这几项需要重建，其余部分（HomeShell 及其页面栈）
    // 不该因为换肤而丢失状态——换肤时保持在原页面、滚动位置不跳。
    return Consumer(
      builder: (context, ref, _) {
        final theme = AppTheme.byId(ref.watch(appThemeProvider));
        final brightness = ref.watch(appBrightnessProvider);
        final locale = ref.watch(appLocaleProvider);
        return MaterialApp(
          // 任务切换器 / 系统最近任务里显示的名称。用 onGenerateTitle 而不是
          // title:，是为了走 S（随 locale 变化）——title: 只能吃一个常量字符串。
          onGenerateTitle: (context) => S.of(context).appTitle,
          debugShowCheckedModeBanner: false,
          // 语言：用户显式选过就用选的，否则 null → 由系统语言决定
          locale: locale,
          builder: (context, child) {
            // 缓存当前 locale 的 S 实例，供无 BuildContext 的代码通过 appLoc 取用
            setAppLoc(S.of(context));

            // 皮肤背景挂在这里，而不是 HomeShell 里。
            //
            // builder 包住的是**整个 Navigator**，所以 push 出来的页面
            // （阅历 ChronologyPage、书籍详情 BookDetailPage……）也一并有背景——
            // 这是在 HomeShell 里包做不到的：那些页面是独立的
            // MaterialPageRoute，各有自己的 Scaffold，在 HomeShell 那层之外。
            // 用户反馈「阅历和记录栏没用到皮肤」就是这个。
            //
            // 每个路由自己的 Scaffold 必须在贴图模式下透明，
            // 否则不透明底色会先盖住这层背景——
            // 由 buildTheme 的 scaffoldBackgroundColor / appBarTheme统一处理。
            return AppBackground(
              theme: theme,
              brightness: Theme.of(context).brightness,
              child: child!,
            );
          },
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: S.supportedLocales,
          // 每套皮肤按当前明暗态各构造一次；具体规则见 ui/theme.dart
          theme: buildTheme(theme, Brightness.light),
          darkTheme: buildTheme(theme, Brightness.dark),
          themeMode: brightness.themeMode,
          home: const HomeShell(),
        );
      },
    );
  }
}

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with WidgetsBindingObserver {
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    // 回到前台时补排提醒：用户在 App 里待着的时候，系统可能把闹钟清了
    // （国产 ROM 的后台清理），回来时补一次最省事。
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 首次启动的隐私同意。
      //
      // 这里**必须 await**——弹窗出来之前不能读用户数据、不能联网、
      // 不能写备份。审核规范要求「同意前不得处理个人信息」，
      // 而 App 本身在启动阶段本来就不联网，所以卡住首屏不影响体验。
      final privacyAgreed = await _ensurePrivacyConsent();
      if (!mounted) return;

      await loadSettings(ref);
      if (mounted) setState(() => _loaded = true);

      // 自动补生成过期周期的报告（去年年报 / 上月月报）。
      //
      // 放在 loadSettings 之后、**不 await**：
      // 它要读设置，也要在首帧之后才发起（否则用户看到的是启动期白屏）。
      // 生成走大模型请求，通常几秒起步；挂在 await 后面会拖住整个界面。
      // 失败一律自己吞掉——报告没生成出来绝不该影响 App 可用。
      // 隐私门控：用户点「不同意」后，自动报告与自动备份都不运行
      // （审计发现的合规漏洞：此前无论同意与否都会照常执行）。
      // 自动报告与自动备份统一走隐私门控（见 runPrivacyGatedStartupTasks）：
      // 拒绝隐私政策时两者都不运行。备份在下方一并触发，这里只登记报告。
      unawaited(runPrivacyGatedStartupTasks(
        privacyAgreed: privacyAgreed,
        autoReports: () => runAutoReportsIfDue(ref),
        autoBackup: () async {},
      ).catchError((_) {}));

      // 闲置「在读」书自动挪到「搁置」：同样放 loadSettings 之后、不 await。
      // 它读「是否启用 / 上次跑到哪」两项设置，也必须在首帧之后才跑。
      // 失败自己吞掉——挪书不该拖住启动，更不该让 App 打不开。
      unawaited(runAutoShelveIfDue(ref).catchError((_) {}));

      // 补排计划提醒。AlarmManager 里的闹钟会被国产 ROM 的后台清理、
      // 用户的「强制停止」、覆盖安装弄丢，而且**丢了不会自己回来**——
      // 从前只有用户手动改计划才重排，于是「提醒只在打开 App 时才有」。
      // 同样不 await、失败自己吞掉。
      unawaited(resyncPlanReminders(ref).catchError((_) {}));

      // 启动后静默跑一次自动备份（若开启且到点）。
      //
      // 放在最后：备份要把整库写到 Download 目录，属于对用户数据的
      // 实质性处理，必须等用户已经同意隐私政策之后才做。
      // 失败只记日志，绝不阻断启动。
      unawaited(runPrivacyGatedStartupTasks(
        privacyAgreed: privacyAgreed,
        autoReports: () async {},
        autoBackup: () async {
          await AutoBackup.runIfDue(BookRepository(AppDatabase.instance))
              .catchError((Object _) => AutoBackupResult(
                    status: AutoBackupStatus.failed,
                    error: 'startup backup failed',
                  ));
        },
      ).catchError((_) {}));
    });
  }

  /// 首次启动时弹出隐私政策知情同意。返回用户是否同意。
  ///
  /// 已同意过则直接返回 true（卸载重装才会重新问）。用户拒绝时
  /// **不阻断使用**：App 本地功能完全可用，但自动报告、自动备份
  /// 这类主动联网/写盘的自动任务一律不运行（调用方按返回值门控）。
  Future<bool> _ensurePrivacyConsent() async {
    if (await PrivacyConsent.isAccepted()) return true;
    if (!mounted) return false;
    final agreed = await PrivacyConsentDialog.show(
      context,
      onAgreed: () async {
        await PrivacyConsent.accept();
      },
    );
    if (!mounted) return agreed;
    if (!agreed) {
      // 用户明确不同意：如实告知，不静默、不重复骚扰。
      // 用 SnackBar 是合适的——这不是「确认反馈」，只是一次告知。
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(S.of(context).privacyDeclinedNotice),
          duration: const Duration(seconds: 5),
        ),
      );
    }
    return agreed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(resyncPlanReminders(ref).catchError((_) {}));
  }

  /// 顺序：书架 → 记录 → 统计 → 阅读档案 → 设置。
  ///
  /// 「记录」放在第二位：它是「我亲手写下的东西」——笔记 + 阅读计划，
  /// 与书架的「我有什么书」是一对连贯动作。以前这一格只有笔记，
  /// 功能偏薄，且阅读计划被塞在「阅读档案」里语义不合（档案是回顾性的，
  /// 计划是前瞻性的），现已合并。
  ///
  /// 「统计」居第三，承接「输入—沉淀—回顾」的叙事。
  ///
  /// 第四位原本是「导入」，现在让给「阅读档案」：
  /// 导入的所有方式都收进了书架右上角「+」的抽屉里（见 add_book_sheet.dart），
  /// 一个入口就够，不必再占一格导航；而阅读档案是「回看自己」的独立主题，
  /// 从统计页里的一张入口卡升格为一级栏目。
  static const _pages = [
    ShelfPage(),
    NotesPage(),
    StatsPage(),
    InsightsPage(),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    perfMark('HomeShell.build');
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final l10n = S.of(context);

    // 选中栏位放在 provider 里，别的页面（比如「发现」页的「去设置」按钮）
    // 才能把用户直接切到设置栏。
    final index = ref.watch(homeTabProvider);

    // ⚠️ 贴图背景**不在这里**包，而是挂在 MaterialApp.builder 上。
    //
    // 在HomeShell 里包只能盖住这一个 Scaffold，而 push 出来的页面
    // （阅历 ChronologyPage、书籍详情 BookDetailPage……）是独立的
    // MaterialPageRoute，有自己的 Navigator 和 Scaffold，
    // **完全在那层之外**—— 用户反馈「阅历和记录栏没用到皮肤」就是这个。
    // 挂在 builder 上则覆盖**整个 Navigator**，所有路由一劳永逸。
    //
    // 各路由自己的 Scaffold 会在贴图模式下自动透明
    // （theme.dart 的 scaffoldBackgroundColor，已覆盖所有页面）。
    final destinations = <(IconData, String)>[
      (Icons.menu_book_outlined, l10n.navShelf),
      (Icons.edit_note_outlined, l10n.navNotes),
      (Icons.insights_outlined, l10n.navStats),
      (Icons.auto_stories_outlined, l10n.insights),
      (Icons.settings_outlined, l10n.navSettings),
    ];
    void select(int i) => ref.read(homeTabProvider.notifier).state = i;

    // 键盘快捷键（桌面为主，移动端无键盘时不影响）：
    // Ctrl/Cmd + 1..5 切换五栏。CallbackShortcuts 需要焦点在子树内，
    // 用 autofocus 的 Focus 兜底；输入框聚焦时快捷键仍生效（带修饰键，
    // 不与打字冲突）。
    final shortcuts = CallbackShortcuts(
      bindings: {
        for (var i = 0; i < destinations.length; i++) ...{
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            control: true,
          ): () => select(i),
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            meta: true,
          ): () => select(i),
        },
      },
      child: Focus(
        autofocus: true,
        child: _shellBody(context, index, destinations, select, l10n.appTitle),
      ),
    );
    return shortcuts;
  }

  Widget _shellBody(
    BuildContext context,
    int index,
    List<(IconData, String)> destinations,
    void Function(int) select,
    String appTitle,
  ) {
    // 桌面宽屏：左侧 NavigationRail + 内容区，而不是把手机的底部导航
    // 放大。断点按宽度不按平台——窗口拖窄了就该回到移动布局，
    // 平板横屏同理受益。900 以下与 Phase 2 之前完全一致。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 900) {
          return Scaffold(
            body: _pages[index],
            bottomNavigationBar: NavigationBar(
              selectedIndex: index,
              onDestinationSelected: select,
              destinations: [
                for (final d in destinations)
                  NavigationDestination(icon: Icon(d.$1), label: d.$2),
              ],
            ),
          );
        }
        return Scaffold(
          body: Row(
            children: [
              NavigationRail(
                selectedIndex: index,
                onDestinationSelected: select,
                labelType: NavigationRailLabelType.all,
                leading: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    appTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                trailing: const Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: _RailStats(),
                    ),
                  ),
                ),
                destinations: [
                  for (final d in destinations)
                    NavigationRailDestination(
                      icon: Icon(d.$1),
                      label: Text(d.$2),
                    ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(
                // 书架网格吃满宽度（列数随宽度涨）；其余页面是单栏
                // 列表/表单，拉满 1920 只会让行长失控，限宽居中。
                child: index == 0
                    ? _pages[index]
                    : Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1280),
                          child: _pages[index],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 桌面侧栏底部的藏书概览（已读完 / 总藏书）。
///
/// 数据走 Phase 1 的 ReadApiFacade（`get_reading_stats`），
/// 与未来 Local Bridge / MCP 同一口径——桌面端先把这条只读契约
/// 用在自己界面上，口径漂移时这里先暴露。查不到就什么都不显示，
/// 不占位、不报错。
class _RailStats extends ConsumerWidget {
  const _RailStats();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 切栏时重查：加完书切回书架，数字要跟上。
    ref.watch(homeTabProvider);
    final cs = Theme.of(context).colorScheme;
    return FutureBuilder<Map<String, dynamic>>(
      future: ref.read(readApiProvider).call('get_reading_stats', {
        'range': 'all',
      }),
      builder: (context, snap) {
        final data = snap.data;
        if (data == null || data.containsKey('error')) {
          return const SizedBox.shrink();
        }
        final total = data['totalBooks'];
        final finished = data['finishedCount'];
        if (total is! int || finished is! int) {
          return const SizedBox.shrink();
        }
        return Text(
          '$finished / $total',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        );
      },
    );
  }
}
